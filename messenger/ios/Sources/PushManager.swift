import SwiftUI
import UIKit
import UserNotifications

/// Registers this iPhone for push. Works when the certificate allows push and the server has that team's Apple key.
final class PushManager: ObservableObject {
    static let shared = PushManager()

    enum State: Equatable {
        case unknown, on, denied, certificate, server
        var text: String {
            switch self {
            case .unknown: return "Проверяем…"
            case .on: return "Включены"
            case .denied: return "Выключены в настройках iPhone"
            case .certificate: return "Сертификат не поддерживает push"
            case .server: return "На сервере нет ключа Apple для твоего сертификата"
            }
        }
    }

    @Published private(set) var state = State.unknown
    /// Called when a push wakes the app: fetch what is waiting
    var onWake: (() -> Void)?
    private var token: String?
    private var jwt: String { KeychainHelper.load(key: "pulse_jwt") ?? "" }

    /// Team and push environment of the certificate this copy was signed with
    private lazy var signature: (team: String, sandbox: Bool)? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any],
              let rights = plist["Entitlements"] as? [String: Any],
              let environment = rights["aps-environment"] as? String,
              let team = (plist["TeamIdentifier"] as? [String])?.first else { return nil }
        return (team, environment == "development")
    }()

    func start() {
        guard signature != nil else { state = .certificate; return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { allowed, _ in
            DispatchQueue.main.async {
                guard allowed else { self.state = .denied; return }
                if self.token == nil { UIApplication.shared.registerForRemoteNotifications() } else { self.send() }
            }
        }
    }

    func received(_ data: Data) {
        token = data.map { String(format: "%02x", $0) }.joined()
        send()
    }
    func failed() { state = .certificate }

    private func request(_ method: String, _ body: [String: Any]) -> URLRequest? {
        guard !jwt.isEmpty, let url = URL(string: "\(OnlineRelayManager.httpBase)/api/push") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return req
    }

    private func send() {
        guard let token = token, let signature = signature, let topic = Bundle.main.bundleIdentifier,
              let req = request("PUT", ["token": token, "topic": topic, "team": signature.team, "sandbox": signature.sandbox]) else { return }
        URLSession.shared.dataTask(with: req) { data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async {
                if code == 200 { self.state = json?["supported"] as? Bool == true ? .on : .server } else if code == 404 { self.state = .server }
            }
        }.resume()
    }

    /// Call before the session is erased
    func forget() {
        guard let token = token, let req = request("DELETE", ["token": token]) else { return }
        URLSession.shared.dataTask(with: req).resume()
    }

    /// The app has the message itself now, so the nameless push is no longer needed
    static func clearPlaceholders() {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { list in
            center.removeDeliveredNotifications(withIdentifiers: list.filter { $0.request.trigger is UNPushNotificationTrigger }.map(\.request.identifier))
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushManager.shared.received(deviceToken)
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushManager.shared.failed()
    }
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        PushManager.shared.onWake?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { completionHandler(.newData) }
    }
}
