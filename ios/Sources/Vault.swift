import Foundation
import LocalAuthentication
import Security

/// Certificates live in this iPhone's Keychain: not in backups, not on the server. The .p12 password is not kept at all.
@MainActor
final class Vault: ObservableObject {
    @Published private(set) var all: [Certificate] = []
    @Published private(set) var activeID: UUID?
    @Published private(set) var checking = false

    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.pulsebt.store",
        kSecAttrAccount as String: "certificates",
    ]

    var active: Certificate? { all.first { $0.id == activeID } ?? all.first }

    init() {
        var query = Self.query
        query[kSecReturnData as String] = true
        var found: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data {
            all = (try? JSONDecoder().decode([Certificate].self, from: data)) ?? []
        }
        activeID = UserDefaults.standard.string(forKey: "activeCertificate").flatMap(UUID.init)
    }

    private func save(_ list: [Certificate]) throws {
        let data = try JSONEncoder().encode(list)
        var status = SecItemUpdate(Self.query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = Self.query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Problem("iPhone не дал сохранить сертификат (код \(status))") }
        all = list
    }

    func add(_ certificate: Certificate) throws {
        try save(all.filter { $0.cert != certificate.cert || $0.profile != certificate.profile } + [certificate])
        choose(certificate)
    }

    func choose(_ certificate: Certificate) {
        activeID = certificate.id
        UserDefaults.standard.set(certificate.id.uuidString, forKey: "activeCertificate")
    }

    func remove(_ certificate: Certificate) throws { try save(all.filter { $0.id != certificate.id }) }

    /// Returns what to tell the user
    @discardableResult
    func check() async -> String {
        guard let current = active, !checking else { return "" }
        checking = true
        defer { checking = false }
        guard let revoked = await current.askRevoked() else { return "Apple не ответила. Попробуй позже" }
        if let i = all.firstIndex(where: { $0.id == current.id }), all[i].revoked != revoked {
            var list = all
            list[i].revoked = revoked
            try? save(list)
        }
        return revoked ? "Сертификат отозван. Нужен новый" : "Сертификат не отозван"
    }

    func unlock() async throws {
        guard UserDefaults.standard.object(forKey: "faceID") as? Bool ?? true else { return }
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return }
        guard (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Подписать приложение твоим сертификатом")) == true else {
            throw Problem("Подпись отменена")
        }
    }
}
