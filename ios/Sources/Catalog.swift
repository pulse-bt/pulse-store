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
    static let pulse = Source(repo: "pulse-bt/pulse")
    static let store = Source(repo: "pulse-bt/pulse-store")
    /// Where Pulse lived for stores up to 1.0.1; GitHub forwards from there
    static let oldPulse = Source(repo: "zajnudinovabdulmazid-code/pulse-bt-messenger")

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
    var beta = false
    var id: String { version }
    /// "7.0.0-beta.2" is shown as "7.0.0, бета 2"
    var title: String { Self.title(version) }
    static func title(_ version: String) -> String {
        let parts = split(version)
        guard let mark = parts.mark else { return version }
        let number = mark.filter(\.isNumber)
        return parts.core + ", бета" + (number.isEmpty ? "" : " " + number)
    }
    private static func split(_ version: String) -> (core: String, mark: String?) {
        let parts = version.split(separator: "-", maxSplits: 1).map(String.init)
        return (parts.first ?? version, parts.count > 1 ? parts[1] : nil)
    }
    static func core(_ version: String) -> String { split(version).core }

    /// What the author wrote under "Ещё не проверено" in the notes, apart from the rest
    var parts: (news: [String], untested: [String]) {
        var news: [String] = [], untested: [String] = [], second = false
        for line in notes.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty {
            if line.hasPrefix("#") {
                second = line.lowercased().contains("не проверено")
                if second || line.lowercased().contains("что нового") { continue }
            }
            if second { untested.append(line) } else { news.append(line) }
        }
        return (news, untested)
    }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }

    /// 7.0.0-beta.1 < 7.0.0-beta.2 < 7.0.0
    static func isNewer(_ a: String, than b: String) -> Bool {
        let a = split(a), b = split(b)
        let order = a.core.compare(b.core, options: .numeric)
        if order != .orderedSame { return order == .orderedDescending }
        guard let new = a.mark else { return b.mark != nil }
        guard let old = b.mark else { return false }
        return new.compare(old, options: .numeric) == .orderedDescending
    }

    static func parse(_ data: Data) -> [Release] {
        struct Item: Decodable {
            struct Asset: Decodable { let name: String; let size: Int; let digest: String?; let browser_download_url: URL }
            let tag_name: String, body: String?, draft: Bool, prerelease: Bool, assets: [Asset]
        }
        let items = (try? JSONDecoder().decode([Item].self, from: data)) ?? []
        return items.compactMap { item in
            guard !item.draft, let ipa = item.assets.first(where: { $0.name.lowercased().hasSuffix(".ipa") }),
                  ipa.browser_download_url.scheme == "https" else { return nil }
            let tag = item.tag_name
            // The store used to be tagged store-v1.0.1
            let start = tag.hasPrefix("store-v") ? "store-v" : "v"
            let digest = ipa.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
            return Release(version: tag.hasPrefix(start) ? String(tag.dropFirst(start.count)) : tag, notes: item.body ?? "",
                           file: ipa.browser_download_url, size: ipa.size, sha256: digest, beta: item.prerelease)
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
            if let data = UserDefaults.standard.data(forKey: "releases." + source.id) { releases[source.id] = Release.parse(data) }
        }
        #if DEBUG
        // Screenshots in the automatic build
        if UserDefaults.standard.bool(forKey: "shotBeta") { demo() }
        #endif
    }

    func latest(_ source: Source) -> Release? { releases[source.id]?.first { !$0.beta } }
    /// Only when betas are switched on, and only while there is no finished version that is newer
    func beta(_ source: Source) -> Release? {
        guard UserDefaults.standard.bool(forKey: "betas"), let beta = releases[source.id]?.first(where: \.beta) else { return nil }
        if let ready = latest(source), !Release.isNewer(beta.version, than: ready.version) { return nil }
        return beta
    }
    func older(_ source: Source) -> [Release] {
        let betas = UserDefaults.standard.bool(forKey: "betas"), now = [latest(source)?.version, beta(source)?.version]
        return (releases[source.id] ?? []).filter { (betas || !$0.beta) && !now.contains($0.version) }
    }

    #if DEBUG
    private func demo() {
        let file = URL(string: "https://example.com/Pulse.ipa")!
        releases[Source.pulse.id] = [
            Release(version: "7.0.0-beta.1", notes: "- Звонки\n- Группы\n- Бейджики\n\n## Ещё не проверено\n- Звук звонка на настоящих телефонах", file: file, size: 24_000_000, sha256: nil, beta: true),
            Release(version: "6.2.0", notes: "- Видеокружки\n- Стикеры", file: file, size: 9_000_000, sha256: nil),
        ]
    }
    #endif

    func refresh() async {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "shotBeta") { return }
        #endif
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
            releases[source.id] = Release.parse(data)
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

    /// Runs on launch and when iOS wakes the store up. Betas are never fetched or announced here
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

    /// iOS only knows "2.1.0", so a beta of the store is remembered by the store itself
    static var storeVersion: String? {
        let own = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        guard let put = UserDefaults.standard.string(forKey: "installed." + Source.store.id), Release.core(put) == own else { return own }
        return put
    }
}
