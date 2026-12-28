import Foundation
import Security

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

extension Data {
    func withPS<T>(_ body: (PSData) -> T) -> T {
        var copy = self
        return copy.withUnsafeMutableBytes { raw in
            body(PSData(bytes: raw.bindMemory(to: UInt8.self).baseAddress, length: raw.count))
        }
    }

    /// Takes over a buffer from the signing core
    init(taking ps: inout PSData) {
        if let bytes = ps.bytes { self.init(bytes: bytes, count: ps.length) } else { self.init() }
        ps_free(&ps)
    }
}

struct Certificate: Codable, Identifiable, Equatable {
    var id = UUID()
    let name: String
    let team: String
    let prefix: String
    /// "*" or the one written in the profile, e.g. "com.pulsebt.ios"
    let appID: String
    let expires: Date
    let allDevices: Bool
    let devices: [String]
    let push: Bool
    let key: Data
    let cert: Data
    let chain: Data
    let profile: Data
    var revoked = false

    enum State { case works, soon, expired, revoked }
    var daysLeft: Int { Int(expires.timeIntervalSinceNow / 86400) }
    var state: State { revoked ? .revoked : expires < Date() ? .expired : daysLeft < 14 ? .soon : .works }
    var oneID: Bool { !appID.hasSuffix("*") }
    var usable: Bool { state == .works || state == .soon }

    /// iOS hides the phone's identifier from apps, so only two cases are certain. nil = shows at install time.
    var coversThisPhone: Bool? {
        if allDevices { return true }
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let own = try? Data(contentsOf: url), let info = try? Self.read(profile: own),
              let ownDevices = info["ProvisionedDevices"] as? [String] else { return nil }
        return Set(ownDevices).isSubset(of: Set(devices)) && !ownDevices.isEmpty ? true : nil
    }

    static func read(profile: Data) throws -> [String: Any] {
        var out = PSData()
        let status = profile.withPS { ps_profile_plist($0.bytes, $0.length, &out) }
        guard status == 0 else { throw Problem("Это не файл .mobileprovision") }
        let plist = Data(taking: &out)
        guard let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any] else {
            throw Problem("Файл .mobileprovision повреждён")
        }
        return info
    }

    static func open(p12: Data, password: String, profile: Data) throws -> Certificate {
        let (key, cert, chain) = try identity(p12: p12, password: password)
        let info = try read(profile: profile)
        guard let listed = info["DeveloperCertificates"] as? [Data], listed.contains(cert) else {
            throw Problem("Эти файлы из разных наборов: сертификата .p12 нет в .mobileprovision")
        }
        guard let rights = info["Entitlements"] as? [String: Any],
              let fullID = rights["application-identifier"] as? String, let dot = fullID.firstIndex(of: "."),
              let team = (info["TeamIdentifier"] as? [String])?.first else {
            throw Problem("Этот .mobileprovision не для iPhone")
        }
        var rawName = PSData(), notAfter: Int64 = 0
        guard cert.withPS({ ps_cert_info($0, &rawName, &notAfter) }) == 0 else { throw Problem("Сертификат не читается") }
        let name = String(decoding: Data(taking: &rawName), as: UTF8.self)
        let certEnd = Date(timeIntervalSince1970: TimeInterval(notAfter))
        let result = Certificate(
            name: name.isEmpty ? "Мой сертификат" : name, team: team, prefix: String(fullID[..<dot]),
            appID: String(fullID[fullID.index(after: dot)...]),
            expires: min(certEnd, info["ExpirationDate"] as? Date ?? certEnd),
            allDevices: info["ProvisionsAllDevices"] as? Bool ?? false,
            devices: info["ProvisionedDevices"] as? [String] ?? [],
            push: rights["aps-environment"] != nil,
            key: key, cert: cert, chain: chain, profile: profile)
        guard result.expires > Date() else { throw Problem("Срок этого сертификата уже закончился") }
        guard result.allDevices || !result.devices.isEmpty else {
            throw Problem("Этот .mobileprovision для App Store, ставить приложения напрямую он не разрешает")
        }
        return result
    }

    private static func identity(p12: Data, password: String) throws -> (Data, Data, Data) {
        var key = PSData(), cert = PSData(), chain = PSData()
        let status = p12.withPS { ps_open_p12($0.bytes, $0.length, password, &key, &cert, &chain) }
        if status == 0 { return (Data(taking: &key), Data(taking: &cert), Data(taking: &chain)) }
        if status == 2 { throw Problem("Это не файл .p12") }

        // Older exports use a cipher that only the system still opens
        var items: CFArray?
        let result = SecPKCS12Import(p12 as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &items)
        guard result == errSecSuccess, let item = (items as? [[String: Any]])?.first,
              let raw = item[kSecImportItemIdentity as String] else {
            throw Problem(result == errSecAuthFailed ? "Пароль не подошёл" : "Не получилось открыть .p12. Проверь файл и пароль")
        }
        let identity = raw as! SecIdentity
        var secKey: SecKey?, secCert: SecCertificate?
        SecIdentityCopyPrivateKey(identity, &secKey)
        SecIdentityCopyCertificate(identity, &secCert)
        guard let secKey, let secCert, let keyData = SecKeyCopyExternalRepresentation(secKey, nil) as Data? else {
            throw Problem("Ключ из .p12 не читается")
        }
        let certData = SecCertificateCopyData(secCert) as Data
        guard keyData.withPS({ k in certData.withPS { c in ps_key_matches(k, c) } }) == 1 else {
            throw Problem("Ключ из .p12 не читается")
        }
        let others = (item[kSecImportItemCertChain as String] as? [SecCertificate] ?? []).map { SecCertificateCopyData($0) as Data }
        let pem = others.filter { $0 != certData }.map {
            "-----BEGIN CERTIFICATE-----\n\($0.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]))\n-----END CERTIFICATE-----\n"
        }.joined()
        return (keyData, certData, Data(pem.utf8))
    }

    /// Asks Apple. nil = no answer that can be trusted
    func askRevoked() async -> Bool? {
        var request = PSData(), url = PSData()
        guard cert.withPS({ c in chain.withPS { ps_ocsp_request(c, $0, &request, &url) } }) == 0 else { return nil }
        let body = Data(taking: &request), address = String(decoding: Data(taking: &url), as: UTF8.self)
        guard let target = URL(string: address) else { return nil }
        var call = URLRequest(url: target, timeoutInterval: 12)
        call.httpMethod = "POST"
        call.httpBody = body
        call.setValue("application/ocsp-request", forHTTPHeaderField: "Content-Type")
        guard let (answer, _) = try? await URLSession.shared.data(for: call) else { return nil }
        let status = cert.withPS { c in chain.withPS { h in answer.withPS { ps_ocsp_result(c, h, $0.bytes, $0.length) } } }
        return status < 0 ? nil : status == 1
    }
}

struct SignedApp: Codable, Equatable {
    let file: URL
    let bundleID: String
    let version: String
    let title: String
}

enum Signer {
    static let pulseID = "com.pulsebt.ios"
    static let storeID = "com.pulsebt.store"
    /// Added to Pulse while signing, so the store can see that it is installed and open it
    static let pulseScheme = "pulsemessenger"

    /// Which identifier the app gets under this certificate
    static func bundleID(original: String, wanted: String?, certificate: Certificate) throws -> String {
        let id: String
        if certificate.appID == "*" || certificate.oneID {
            // With one ID in the profile the app keeps its own bundle ID, and only the signed rights carry the profile's
            id = wanted ?? original
        } else {
            let base = String(certificate.appID.dropLast(1))
            let want = wanted ?? original
            id = want.hasPrefix(base) ? want : base + (want.split(separator: ".").last.map(String.init) ?? "app")
        }
        guard id != Bundle.main.bundleIdentifier else {
            throw Problem("С этим ID приложение встанет на место Pulse Store. Поменяй ID в настройках")
        }
        return id
    }

    /// The identifier in the signed rights. iOS replaces an installed app only when it stays the same
    static func fullID(_ certificate: Certificate, bundleID: String) -> String {
        certificate.prefix + "." + (certificate.oneID ? certificate.appID : bundleID)
    }

    /// The store updates itself under the ID it is installed with
    static func ownBundleID(_ certificate: Certificate) throws -> String {
        let id = Bundle.main.bundleIdentifier ?? storeID
        if let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
           let info = try? Certificate.read(profile: Data(contentsOf: url)),
           let now = (info["Entitlements"] as? [String: Any])?["application-identifier"] as? String, let dot = now.firstIndex(of: ".") {
            let current = now.hasSuffix("*") ? now[..<dot] + "." + id : now[...]
            guard current == fullID(certificate, bundleID: id) else {
                throw Problem("Pulse Store подписан другим сертификатом. Выбери в сторе тот же, иначе iPhone не поставит обновление поверх")
            }
        }
        return id
    }

    static func entitlements(_ certificate: Certificate, bundleID: String) throws -> Data {
        var rights = try Certificate.read(profile: certificate.profile)["Entitlements"] as? [String: Any] ?? [:]
        let full = fullID(certificate, bundleID: bundleID)
        rights["application-identifier"] = full
        if let groups = rights["keychain-access-groups"] as? [String] {
            var seen = Set<String>()
            rights["keychain-access-groups"] = groups.map { $0 == certificate.prefix + ".*" ? full : $0 }.filter { seen.insert($0).inserted }
        }
        return try PropertyListSerialization.data(fromPropertyList: rights, format: .xml, options: 0)
    }

    static func sign(ipa: URL, certificate: Certificate, wantedID: String?, output: URL, replacingStore: Bool = false) throws -> SignedApp {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("sign-" + UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let folder = work.appendingPathComponent("app")
        guard ps_unpack(ipa.path, folder.path) == 0,
              let app = try? fm.contentsOfDirectory(at: folder.appendingPathComponent("Payload"), includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "app" }) else { throw Problem("Это не IPA, или файл скачался не полностью") }

        let infoURL = app.appendingPathComponent("Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              var info = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
              let original = info["CFBundleIdentifier"] as? String,
              let executable = info["CFBundleExecutable"] as? String else { throw Problem("В IPA нет описания приложения") }
        switch ps_is_encrypted(app.appendingPathComponent(executable).path) {
        case 0: break
        case 1: throw Problem("Этот файл защищён App Store. Такие приложения можно ставить только оттуда")
        default: throw Problem("В IPA нет программы для iPhone")
        }

        guard !replacingStore || original == storeID else { throw Problem("В этом релизе не Pulse Store") }
        let id = replacingStore ? try ownBundleID(certificate)
            : try bundleID(original: original, wanted: original == pulseID ? wantedID : nil, certificate: certificate)
        if original == pulseID {
            var types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
            types.append(["CFBundleURLName": pulseID, "CFBundleURLSchemes": [pulseScheme]])
            info["CFBundleURLTypes"] = types
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: infoURL)
        }

        let profile = work.appendingPathComponent("profile"), rights = work.appendingPathComponent("rights.plist")
        let packed = work.appendingPathComponent("signed.ipa")
        try certificate.profile.write(to: profile)
        try entitlements(certificate, bundleID: id).write(to: rights)
        let status = certificate.key.withPS { k in certificate.cert.withPS { c in certificate.chain.withPS { h in
            ps_sign(folder.path, k, c, h, profile.path, rights.path, id, packed.path)
        } } }
        guard status == 0 else {
            throw Problem("Не получилось подписать: " + String(cString: ps_last_error()).trimmingCharacters(in: CharacterSet(charactersIn: "> \n")))
        }
        try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: output)
        try fm.moveItem(at: packed, to: output)
        return SignedApp(file: output, bundleID: id,
                         version: info["CFBundleShortVersionString"] as? String ?? "1.0",
                         title: info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? executable)
    }
}
