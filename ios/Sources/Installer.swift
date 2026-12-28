import Foundation
import Network
import UIKit

/// Hands one signed file to iOS over 127.0.0.1. Nothing outside this iPhone can reach it.
final class LocalServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "store.server")
    private var listener: NWListener?
    private let file: URL
    private let size: Int
    let token = UUID().uuidString.lowercased()
    /// 0...1 while iOS is reading, 1 = everything handed over
    var onProgress: (@Sendable (Double) -> Void)?

    init(file: URL) throws {
        self.file = file
        size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    }

    func start() async throws -> UInt16 {
        let setup = NWParameters.tcp
        setup.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: setup)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: self.queue)
            self.readRequest(connection, Data())
        }
        return try await withCheckedThrowingContinuation { done in
            var waiting = true
            listener.stateUpdateHandler = { state in
                guard waiting else { return }
                switch state {
                case .ready:
                    waiting = false
                    done.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error), .waiting(let error):
                    waiting = false
                    done.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener?.cancel(); listener = nil }

    private func readRequest(_ connection: NWConnection, _ sofar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, ended, error in
            guard let self, error == nil else { return connection.cancel() }
            let all = sofar + (data ?? Data())
            if let end = all.range(of: Data("\r\n\r\n".utf8)) {
                self.answer(connection, String(decoding: all[..<end.lowerBound], as: UTF8.self))
            } else if ended || all.count > 32768 {
                connection.cancel()
            } else {
                self.readRequest(connection, all)
            }
        }
    }

    private func answer(_ connection: NWConnection, _ request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2, ["GET", "HEAD"].contains(String(first[0])), first[1] == "/\(token)/app.ipa",
              let handle = try? FileHandle(forReadingFrom: file) else {
            return send(connection, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        }
        var from = 0, to = size - 1, partial = false
        if let range = lines.first(where: { $0.lowercased().hasPrefix("range: bytes=") }) {
            let ends = range.dropFirst(13).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map { Int($0.trimmingCharacters(in: .whitespaces)) }
            if ends.count == 2, let start = ends[0], start < size {
                from = start; to = min(ends[1] ?? size - 1, size - 1); partial = to >= from
            }
            if !partial { from = 0; to = size - 1 }
        }
        let head = "HTTP/1.1 \(partial ? "206 Partial Content" : "200 OK")\r\nContent-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\nContent-Length: \(to - from + 1)\r\n"
            + (partial ? "Content-Range: bytes \(from)-\(to)/\(size)\r\n" : "") + "Connection: close\r\n\r\n"
        if first[0] == "HEAD" {
            try? handle.close()
            return send(connection, head)
        }
        try? handle.seek(toOffset: UInt64(from))
        connection.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in
            guard error == nil else { try? handle.close(); return connection.cancel() }
            self?.pump(connection, handle, at: from, end: to + 1)
        })
    }

    private func pump(_ connection: NWConnection, _ handle: FileHandle, at: Int, end: Int) {
        guard at < end, let chunk = try? handle.read(upToCount: min(262_144, end - at)), !chunk.isEmpty else {
            try? handle.close()
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
            if at >= size { onProgress?(1) }
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { try? handle.close(); return connection.cancel() }
            self.onProgress?(min(0.99, Double(at + chunk.count) / Double(max(self.size, 1))))
            self.pump(connection, handle, at: at + chunk.count, end: end)
        })
    }

    private func send(_ connection: NWConnection, _ text: String) {
        connection.send(content: Data(text.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
    }
}

@MainActor
final class Installer: ObservableObject {
    enum Phase: Equatable {
        case working(String, Double)
        /// iOS shows its own question
        case asking
        /// iOS has the whole file and is installing it
        case finishing
    }

    @Published private(set) var phase: Phase?
    @Published private(set) var target: String?
    @Published private(set) var installingBeta = false
    @Published var problem: String?
    @Published private(set) var pulseInstalled = false

    /// Returns only the short manifest that iOS insists on getting over HTTPS. It never sees the app or the certificate.
    static let manifestHost = "https://pulsebt-chat.duckdns.org/store/install.plist"

    private var server: LocalServer?
    private var background = UIBackgroundTaskIdentifier.invalid
    private var link: URL?
    private var onDone: (() -> Void)?
    private var attempt = 0
    private let settings = UserDefaults.standard

    init() {
        // What was installed is remembered per repository, and Pulse has moved
        for key in ["installed.", "team.", "bundle."] where settings.object(forKey: key + Source.pulse.id) == nil {
            if let old = settings.object(forKey: key + Source.oldPulse.id) { settings.set(old, forKey: key + Source.pulse.id) }
        }
        look()
    }

    /// Sees Pulse only when this store installed it
    func look() {
        pulseInstalled = UIApplication.shared.canOpenURL(URL(string: Signer.pulseScheme + "://")!)
        if pulseInstalled, target == Source.pulse.id, phase == .finishing { finish() }
    }
    func installedVersion(_ source: Source) -> String? {
        if source.isStore { return Catalog.storeVersion }
        if source.isPulse && !pulseInstalled { return nil }
        return settings.string(forKey: "installed." + source.id)
    }
    /// iOS updates in place only within one developer team
    func teamChanged(_ source: Source, _ certificate: Certificate) -> Bool {
        guard installedVersion(source) != nil, let team = settings.string(forKey: "team." + source.id) else { return false }
        return team != certificate.team
    }

    func install(_ source: Source, _ release: Release, catalog: Catalog, vault: Vault) {
        guard phase == nil else { return }
        installingBeta = release.beta
        var signedID: String?
        run(source.id, vault: vault) { certificate in
            if source.isPulse { self.keepOldID(certificate) }
            let wanted = source.isPulse ? self.settings.string(forKey: "pulseID") : nil
            let kept = Self.keptFile(source, release, certificate, wanted)
            if let app = Self.kept(kept) { signedID = app.bundleID; return app }
            self.phase = .working("Скачиваем…", 0)
            let me = self.attempt
            let ipa = try await catalog.download(source, release) { value in
                Task { @MainActor in
                    if me == self.attempt, case .working("Скачиваем…", _) = self.phase { self.phase = .working("Скачиваем…", value * 0.8) }
                }
            }
            let app = try await self.sign(ipa, certificate, wanted, to: kept, replacingStore: source.isStore)
            signedID = app.bundleID
            if self.settings.bool(forKey: "keepSigned") {
                try? JSONEncoder().encode([app.bundleID, app.version, app.title]).write(to: kept.appendingPathExtension("json"))
            }
            return app
        } done: {
            self.settings.set(release.version, forKey: "installed." + source.id)
            self.settings.set(vault.active?.team, forKey: "team." + source.id)
            self.settings.set(signedID, forKey: "bundle." + source.id)
        }
    }

    /// Up to 1.0.1 Pulse took the ID from a one-ID certificate. It has to stay, or iOS would add a second Pulse without the chats
    private func keepOldID(_ certificate: Certificate) {
        guard certificate.oneID, installedVersion(.pulse) != nil, settings.string(forKey: "bundle." + Source.pulse.id) == nil else { return }
        settings.set(certificate.appID, forKey: "pulseID")
    }

    func installFile(_ url: URL, vault: Vault) {
        run("file", vault: vault) { certificate in
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ipa")
            let open = url.startAccessingSecurityScopedResource()
            defer { if open { url.stopAccessingSecurityScopedResource() } }
            try FileManager.default.copyItem(at: url, to: copy)
            defer { try? FileManager.default.removeItem(at: copy) }
            return try await self.sign(copy, certificate, nil, to: Folder.signed.appendingPathComponent("own.ipa"))
        } done: {}
    }

    private func sign(_ ipa: URL, _ certificate: Certificate, _ wanted: String?, to output: URL, replacingStore: Bool = false) async throws -> SignedApp {
        phase = .working("Подписываем…", 0.85)
        return try await Task.detached(priority: .userInitiated) {
            try Signer.sign(ipa: ipa, certificate: certificate, wantedID: wanted, output: output, replacingStore: replacingStore)
        }.value
    }

    private static func keptFile(_ source: Source, _ release: Release, _ certificate: Certificate, _ wanted: String?) -> URL {
        let name = Catalog.file(source, release).deletingPathExtension().lastPathComponent
        return Folder.signed.appendingPathComponent("\(name)-\(certificate.id.uuidString)-\(wanted ?? "own").ipa")
    }
    private static func kept(_ file: URL) -> SignedApp? {
        guard UserDefaults.standard.bool(forKey: "keepSigned"), FileManager.default.fileExists(atPath: file.path),
              let data = try? Data(contentsOf: file.appendingPathExtension("json")),
              let parts = try? JSONDecoder().decode([String].self, from: data), parts.count == 3 else { return nil }
        return SignedApp(file: file, bundleID: parts[0], version: parts[1], title: parts[2])
    }

    private func run(_ name: String, vault: Vault, make: @escaping (Certificate) async throws -> SignedApp, done: @escaping () -> Void) {
        guard phase == nil else { return }
        attempt += 1
        let me = attempt
        target = name
        problem = nil
        if !settings.bool(forKey: "keepSigned") { try? FileManager.default.removeItem(at: Folder.signed) }
        phase = .working("Готовимся…", 0)
        background = UIApplication.shared.beginBackgroundTask { [weak self] in Task { @MainActor in self?.cancel() } }
        Task {
            do {
                guard let certificate = vault.active, certificate.usable else { throw Problem("Нужен рабочий сертификат") }
                try await vault.unlock()
                let app = try await make(certificate)
                guard me == attempt else { return }
                onDone = done
                try await offer(app, me)
            } catch {
                guard me == attempt else { return }
                cancel()
                problem = error.localizedDescription
            }
        }
    }

    static func manifestURL(_ app: SignedApp, port: UInt16, token: String) -> URL {
        var parts = URLComponents(string: manifestHost)!
        parts.queryItems = [
            URLQueryItem(name: "port", value: String(port)), URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "id", value: app.bundleID), URLQueryItem(name: "version", value: app.version),
            URLQueryItem(name: "title", value: app.title),
        ]
        return parts.url!
    }

    private func offer(_ app: SignedApp, _ me: Int) async throws {
        phase = .working("Готовим установку…", 0.95)
        let server = try LocalServer(file: app.file)
        self.server = server
        server.onProgress = { value in
            Task { @MainActor in
                guard me == self.attempt else { return }
                if value < 1 { self.phase = .working("Устанавливаем…", value) } else { self.handedOver(me) }
            }
        }
        let port = try await server.start()
        let manifest = Self.manifestURL(app, port: port, token: server.token)
        let answer = try? await URLSession.shared.data(for: URLRequest(url: manifest, timeoutInterval: 12))
        guard me == attempt else { return }
        guard let answer, (answer.1 as? HTTPURLResponse)?.statusCode == 200,
              (try? PropertyListSerialization.propertyList(from: answer.0, format: nil)) != nil else {
            throw Problem("Сервер установки не отвечает. Попробуй позже")
        }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let packed = manifest.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed)!
        link = URL(string: "itms-services://?action=download-manifest&url=" + packed)
        askAgain()
    }

    func askAgain() {
        guard let link else { return }
        phase = .asking
        UIApplication.shared.open(link)
    }

    private func handedOver(_ me: Int) {
        phase = .finishing
        onDone?()
        onDone = nil
        Task {
            // iOS does not report the result; Pulse itself becomes visible once it is in place
            for _ in 0..<45 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard me == attempt, phase == .finishing else { return }
                if target != Source.pulse.id { break }
                look()
            }
            guard me == attempt else { return }
            let missing = target == Source.pulse.id && !pulseInstalled
            finish()
            if missing { problem = "Pulse не появился на телефоне. Скорее всего, сертификат не подходит этому iPhone" }
        }
    }

    private func finish() { cancel() }

    func cancel() {
        attempt += 1
        server?.stop()
        server = nil
        link = nil
        onDone = nil
        phase = nil
        target = nil
        installingBeta = false
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
    }
}
