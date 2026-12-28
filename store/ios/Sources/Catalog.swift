import CryptoKit
import Foundation
import Network
import UserNotifications

struct Source: Codable, Identifiable, Equatable, Hashable {
    let repo: String
    var id: String { repo.lowercased() }
    var isPulse: Bool { self == .pulse }
    var isStore: Bool { self == .store }
    var title: String { isPulse ? "Pulse" : isStore ? "Pulse Store" : repo.split(separator: "/").last.map(String.init) ?? repo }
    /// Messenger releases stay here: installed Pulse versions look for updates at this address
    static let pulse = Source(repo: "zajnudinovabdulmazid-code/pulse-bt-messenger")
    /// The store itself: releases tagged store-v1.2.3
    static let store = Source(repo: "zajnudinovabdulmazid-code/pulse")

    static func parse(_ text: String) -> Source? {
        var path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for start in ["https://", "http://", "www.", "github.com/"] where path.lowercased().hasPrefix(start) {
            path = String(path.dropFirst(start.count))
        }
        let parts = path.split(separator: "/").prefix(2).map(String.init)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        guard parts.count == 2, !parts.contains(where: { $0 == "." || $0 == ".." || $0.rangeOfCharacter(from: allowed.inverted) != nil }) else { return nil }
        return Source(repo: parts[0] + "/" + parts[1])
    }
}

struct Release: Equatable, Identifiable {
    let version: String
    let notes: String
    let file: URL
    let size: Int
    let sha256: String?
    var id: String { version }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }

    static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    static func parse(_ data: Data, tag start: String = "v") -> [Release] {
        struct Item: Decodable {
            struct Asset: Decodable { let name: String; let size: Int; let digest: String?; let browser_download_url: URL }
            let tag_name: String, body: String?, draft: Bool, prerelease: Bool, assets: [Asset]
        }
        let items = (try? JSONDecoder().decode([Item].self, from: data)) ?? []
        return items.compactMap { item in
            guard !item.draft, !item.prerelease, let ipa = item.assets.first(where: { $0.name.lowercased().hasSuffix(".ipa") }),
                  ipa.browser_download_url.scheme == "https" else { return nil }
            let tag = item.tag_name
            guard start == "v" || tag.hasPrefix(start) else { return nil }
            let digest = ipa.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
            return Release(version: tag.hasPrefix(start) ? String(tag.dropFirst(start.count)) : tag, notes: item.body ?? "",
                           file: ipa.browser_download_url, size: ipa.size, sha256: digest)
        }.sorted { isNewer($0.version, than: $1.version) }
    }
}

enum Folder {
    static let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    static let downloads = caches.appendingPathComponent("Downloads")
    static let signed = caches.appendingPathComponent("Signed")
    static func size() -> Int {
        [downloads, signed].flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.fileSizeKey])) ?? [] }
            .reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    }
    static func clear() { [downloads, signed].forEach { try? FileManager.default.removeItem(at: $0) } }
}

@MainActor
final class Catalog: ObservableObject {
    @Published private(set) var sources: [Source]
    @Published private(set) var releases: [String: [Release]] = [:]
    @Published private(set) var failed: Set<String> = []
    private var downloads: [String: Task<URL, Error>] = [:]

    init() {
        let saved = UserDefaults.standard.data(forKey: "sources").flatMap { try? JSONDecoder().decode([Source].self, from: $0) } ?? []
        sources = [.pulse] + saved.filter { !$0.isStore }
        for source in sources + [.store] {
            if let data = UserDefaults.standard.data(forKey: "releases." + source.id) { releases[source.id] = Self.parse(data, source) }
        }
    }

    private static func parse(_ data: Data, _ source: Source) -> [Release] { Release.parse(data, tag: source.isStore ? "store-v" : "v") }
    func latest(_ source: Source) -> Release? { releases[source.id]?.first }

    func refresh() async {
        for source in sources + [.store] { try? await load(source) }
    }

    func load(_ source: Source) async throws {
        var call = URLRequest(url: URL(string: "https://api.github.com/repos/\(source.repo)/releases?per_page=20")!, timeoutInterval: 15)
        call.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        call.setValue("Pulse-Store", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: call)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { throw Problem(code == 404 ? "Такого репозитория нет" : "GitHub не ответил, попробуй позже") }
            releases[source.id] = Self.parse(data, source)
            failed.remove(source.id)
            UserDefaults.standard.set(data, forKey: "releases." + source.id)
        } catch {
            failed.insert(source.id)
            throw error
        }
    }

    func add(_ text: String) async throws {
        guard let source = Source.parse(text) else { throw Problem("Нужна ссылка вида github.com/автор/приложение") }
        guard !(sources + [.store]).contains(where: { $0.id == source.id }) else { throw Problem("Этот источник уже добавлен") }
        try await load(source)
        guard latest(source) != nil else {
            forget(source)
            throw Problem("В релизах этого репозитория нет файлов .ipa")
        }
        sources.append(source)
        saveSources()
    }

    func remove(_ source: Source) {
        guard !source.isPulse else { return }
        sources.removeAll { $0 == source }
        forget(source)
        saveSources()
    }

    private func forget(_ source: Source) {
        releases[source.id] = nil
        failed.remove(source.id)
        UserDefaults.standard.removeObject(forKey: "releases." + source.id)
    }
    private func saveSources() {
        UserDefaults.standard.set(try? JSONEncoder().encode(sources.filter { !$0.isPulse }), forKey: "sources")
    }

    // MARK: files

    static func file(_ source: Source, _ release: Release) -> URL {
        let safe = (source.id + "-" + release.version).map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" }
        return Folder.downloads.appendingPathComponent(String(safe) + ".ipa")
    }

    func download(_ source: Source, _ release: Release, wifiOnly: Bool = false, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let target = Self.file(source, release)
        if FileManager.default.fileExists(atPath: target.path) { return target }
        if let running = downloads[target.path] { return try await running.value }
        let task = Task.detached { try await Self.fetch(release, to: target, wifiOnly: wifiOnly, progress: progress) }
        downloads[target.path] = task
        defer { downloads[target.path] = nil }
        return try await task.value
    }

    private nonisolated static func fetch(_ release: Release, to target: URL, wifiOnly: Bool, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let setup = URLSessionConfiguration.default
        setup.allowsExpensiveNetworkAccess = !wifiOnly
        setup.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: setup)
        defer { session.finishTasksAndInvalidate() }
        let watcher = Progress(progress)
        let (temp, response) = try await session.download(from: release.file, delegate: watcher)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Problem("Файл не скачался, попробуй ещё раз") }
        if let expected = release.sha256 {
            let real = SHA256.hash(data: try Data(contentsOf: temp, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
            guard real == expected.lowercased() else { throw Problem("Файл повреждён при скачивании, попробуй ещё раз") }
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: temp, to: target)
        return target
    }

    private final class Progress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let report: @Sendable (Double) -> Void
        var observation: NSKeyValueObservation?
        init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            observation = task.progress.observe(\.fractionCompleted) { [report] p, _ in report(p.fractionCompleted) }
        }
    }

    // MARK: new versions

    /// Runs on launch and when iOS wakes the store up
    func lookForUpdates(notify: Bool) async {
        await refresh()
        let settings = UserDefaults.standard
        let pulse = settings.string(forKey: "installed." + Source.pulse.id)
        for (source, have) in [(Source.pulse, pulse), (.store, Self.storeVersion)] {
            guard let have, let release = latest(source), Release.isNewer(release.version, than: have) else { continue }
            if settings.object(forKey: "autoDownload") as? Bool ?? true {
                _ = try? await download(source, release, wifiOnly: settings.object(forKey: "wifiOnly") as? Bool ?? true)
            }
            let key = source.isStore ? "notified.store" : "notified"
            guard notify, settings.object(forKey: "notify") as? Bool ?? false, settings.string(forKey: key) != release.version else { continue }
            settings.set(release.version, forKey: key)
            let note = UNMutableNotificationContent()
            note.title = "Вышел \(source.title) \(release.version)"
            note.body = "Открой Pulse Store, чтобы обновить"
            note.sound = .default
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: note, trigger: nil))
        }
    }

    static var storeVersion: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }
}
