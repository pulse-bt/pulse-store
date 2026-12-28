import Foundation

struct RemoteUserProfile: Identifiable, Hashable, Codable {
    var id: String { username }
    let username: String
    let display_name: String
    let bio: String
    let avatar: String
    let avatar_photo: String?
    let verified: Bool
    let is_online: Bool?
    let last_seen: Int64?
    let public_key: String?
    let extra_usernames: [String]?
    let color: String?
    let proto: Int?

    var isOnlineNow: Bool { is_online == true }

    var avatarImageData: Data? {
        guard let b64 = avatar_photo, !b64.isEmpty else { return nil }
        return Data(base64Encoded: b64)
    }

    var statusText: String {
        if is_online == true { return "в сети" }
        guard let ts = last_seen, ts > 0 else { return "был(а) недавно" }
        let date = Date(timeIntervalSince1970: Double(ts) / 1000.0)
        if Date().timeIntervalSince(date) < 60 { return "был(а) только что" }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "ru_RU")
        if Calendar.current.isDateInToday(date) {
            fmt.dateFormat = "HH:mm"
            return "был(а) сегодня в \(fmt.string(from: date))"
        }
        fmt.dateFormat = "d MMM в HH:mm"
        return "был(а) \(fmt.string(from: date))"
    }
}

enum SendResult {
    case stored
    case rejected(String)
    case offline
}

/// Connection to the Pulse server. All state lives on the main thread.
/// A message stays on the server until `acknowledge` is called for it.
final class OnlineRelayManager: ObservableObject {
    @Published var isConnected = false
    @Published var searchResults: [RemoteUserProfile] = []

    static let httpBase = "https://pulsebt-chat.duckdns.org"
    private let serverURL = URL(string: "wss://pulsebt-chat.duckdns.org/ws")!
    private var wsTask: URLSessionWebSocketTask?
    private var currentUsername = ""
    private var pingTimer: Timer?
    private var retry: DispatchWorkItem?
    private var retryDelay: TimeInterval = 2
    private var searchTask: URLSessionDataTask?

    var onConnected: (() -> Void)?
    var onMessageReceived: ((String, String, String) -> Void)?
    var onDelivered: ((String) -> Void)?
    /// The recipient did not appear for a week and the server gave up
    var onUndelivered: ((String) -> Void)?
    var onTyping: ((String) -> Void)?
    var onSessionEnded: (() -> Void)?

    private var token: String { KeychainHelper.load(key: "pulse_jwt") ?? "" }

    static func clean(_ username: String) -> String {
        username.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")).lowercased()
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    // MARK: Connection

    func connect(username: String) {
        onMain {
            let name = Self.clean(username)
            guard !name.isEmpty, !self.token.isEmpty else { return }
            self.currentUsername = name
            self.retryDelay = 2
            self.open()
        }
    }

    func reconnectIfNeeded() {
        onMain {
            guard !self.currentUsername.isEmpty else { return }
            guard self.isConnected, let task = self.wsTask else {
                self.retryDelay = 2
                self.open()
                return
            }
            self.ping(task)
        }
    }

    func disconnect() {
        onMain {
            self.currentUsername = ""
            self.close()
            self.searchResults = []
        }
    }

    private func close() {
        retry?.cancel()
        retry = nil
        pingTimer?.invalidate()
        pingTimer = nil
        let old = wsTask
        wsTask = nil // callbacks of the old task are ignored from here on
        old?.cancel(with: .goingAway, reason: nil)
        if isConnected { isConnected = false }
    }

    private func open() {
        close()
        let task = URLSession.shared.webSocketTask(with: serverURL)
        task.maximumMessageSize = 24 * 1024 * 1024
        wsTask = task
        task.resume()
        listen(task)
        sendJSON(["type": "auth", "token": token, "ack": 1, "fail": 1])
        pingTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            guard let self = self, let task = self.wsTask else { return }
            self.ping(task)
        }
    }

    private func ping(_ task: URLSessionWebSocketTask) {
        var answered = false
        task.sendPing { [weak self] error in
            DispatchQueue.main.async {
                answered = true
                if error != nil { self?.lost(task) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            if !answered { self?.lost(task) }
        }
    }

    /// Only the current task may trigger a reconnect, and only one is ever scheduled.
    private func lost(_ task: URLSessionWebSocketTask) {
        guard task === wsTask else { return }
        close()
        guard !currentUsername.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.currentUsername.isEmpty else { return }
            self.open()
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: work)
        retryDelay = min(retryDelay * 2, 30)
    }

    private func listen(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, task === self.wsTask else { return }
                switch result {
                case .success(let message):
                    if case .string(let text) = message { self.handle(text) }
                    if task === self.wsTask { self.listen(task) }
                case .failure:
                    self.lost(task)
                }
            }
        }
    }

    private func handle(_ text: String) {
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let type = json["type"] as? String else { return }
        switch type {
        case "auth_ok":
            isConnected = true
            retryDelay = 2
            onConnected?()
        case "auth_error":
            currentUsername = ""
            close()
            onSessionEnded?()
        case "msg":
            if let id = json["id"] as? String, let from = json["from"] as? String, let payload = json["payload"] as? String {
                onMessageReceived?(id, from, payload)
            }
        case "ack":
            guard let id = json["id"] as? String else { return }
            if json["delivered"] as? Bool == true { onDelivered?(id) } else if json["failed"] as? Bool == true { onUndelivered?(id) }
        case "typing":
            if let from = json["from"] as? String { onTyping?(from) }
        default:
            break
        }
    }

    private func sendJSON(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        wsTask?.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    // MARK: Messages

    func acknowledge(_ ids: [String]) {
        onMain {
            guard !ids.isEmpty, self.isConnected else { return } // otherwise the server simply sends them again
            self.sendJSON(["type": "ack", "ids": ids])
        }
    }

    func sendTyping(to username: String) {
        guard isConnected else { return }
        sendJSON(["type": "typing", "to": Self.clean(username)])
    }

    func sendMessage(id: String, toUsername: String, payload: String, notify: Bool, completion: @escaping (SendResult) -> Void) {
        guard !token.isEmpty, let url = URL(string: "\(Self.httpBase)/api/messages/send") else {
            completion(.offline)
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["id": id, "to": Self.clean(toUsername), "payload": payload, "notify": notify ? 1 : 0] as [String: Any])
        URLSession.shared.dataTask(with: req) { data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async {
                switch code {
                case 200: completion(.stored)
                case 400, 401, 404, 413: completion(.rejected(json?["error"] as? String ?? "Не удалось отправить"))
                default: completion(.offline)
                }
            }
        }.resume()
    }

    // MARK: People

    func searchUsers(query: String) {
        searchTask?.cancel()
        let q = Self.clean(query)
        var comps = URLComponents(string: "\(Self.httpBase)/api/users/search")
        comps?.queryItems = [URLQueryItem(name: "q", value: q)]
        guard !q.isEmpty, let url = comps?.url else {
            searchResults = []
            return
        }
        let task = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data = data, let users = try? JSONDecoder().decode([RemoteUserProfile].self, from: data) else { return }
            DispatchQueue.main.async { self?.searchResults = users }
        }
        searchTask = task
        task.resume()
    }

    func fetchUserProfile(username: String, completion: @escaping (RemoteUserProfile?) -> Void) {
        let name = Self.clean(username)
        guard !name.isEmpty,
              let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = URL(string: "\(Self.httpBase)/api/user/\(encoded)") else {
            completion(nil)
            return
        }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let profile = data.flatMap { try? JSONDecoder().decode(RemoteUserProfile.self, from: $0) }
            DispatchQueue.main.async { completion(profile) }
        }.resume()
    }
}
