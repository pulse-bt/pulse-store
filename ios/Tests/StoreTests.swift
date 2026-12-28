import XCTest
@testable import PulseStore

final class StoreTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: Bundle(for: Self.self).bundleURL.appendingPathComponent("Fixtures/" + name))
    }
    private func certificate(_ p12: String = "modern.p12", _ profile: String = "wildcard.mobileprovision") throws -> Certificate {
        try Certificate.open(p12: fixture(p12), password: "test", profile: fixture(profile))
    }

    func testCertificates() throws {
        for p12 in ["modern.p12", "legacy.p12"] {
            let c = try certificate(p12)
            XCTAssertEqual(c.team, "TESTTEAM01"); XCTAssertEqual(c.appID, "*"); XCTAssertEqual(c.state, .works); XCTAssertFalse(c.push)
            XCTAssertNil(c.coversThisPhone)
            XCTAssertThrowsError(try Certificate.open(p12: fixture(p12), password: "bad", profile: fixture("wildcard.mobileprovision")))
        }
        XCTAssertThrowsError(try Certificate.open(p12: Data("x".utf8), password: "", profile: fixture("wildcard.mobileprovision")))
        XCTAssertThrowsError(try Certificate.open(p12: fixture("modern.p12"), password: "test", profile: Data("x".utf8)))
    }

    func testIdentifiers() throws {
        let any = try certificate(), one = try certificate("modern.p12", "explicit.mobileprovision")
        XCTAssertEqual(try Signer.bundleID(original: Signer.pulseID, wanted: "com.a.b", certificate: any), "com.a.b")
        XCTAssertEqual(try Signer.bundleID(original: Signer.pulseID, wanted: "com.a.b", certificate: one), "com.a.b")
        // One ID in the profile: apps keep their own, the signed rights carry the profile's
        XCTAssertEqual(try Signer.bundleID(original: "com.other", wanted: nil, certificate: one), "com.other")
        let rights = try PropertyListSerialization.propertyList(from: Signer.entitlements(one, bundleID: "com.other"), format: nil) as? [String: Any]
        XCTAssertEqual(rights?["application-identifier"] as? String, one.prefix + "." + one.appID)
        XCTAssertEqual(Signer.fullID(any, bundleID: "com.other"), any.prefix + ".com.other")
        XCTAssertEqual(try Signer.ownBundleID(any), Bundle.main.bundleIdentifier)
        XCTAssertThrowsError(try Signer.bundleID(original: Bundle.main.bundleIdentifier!, wanted: nil, certificate: any))
    }

    func testCatalog() throws {
        let json = """
        [{"tag_name":"v6.0.0","draft":false,"prerelease":false,"body":"a","assets":[{"name":"a.apk","size":1,"browser_download_url":"https://x.y/a.apk"},{"name":"P.ipa","size":5,"digest":"sha256:ab","browser_download_url":"https://x.y/P.ipa"}]},
         {"tag_name":"v6.10.0","draft":false,"prerelease":false,"body":null,"assets":[{"name":"P.ipa","size":5,"digest":null,"browser_download_url":"https://x.y/P.ipa"}]},
         {"tag_name":"v7.0.0","draft":false,"prerelease":true,"body":null,"assets":[]},
         {"tag_name":"v7.0.0-beta.2","draft":false,"prerelease":true,"body":"- Звонки\\n## Ещё не проверено\\n- Звук","assets":[{"name":"P.ipa","size":5,"digest":null,"browser_download_url":"https://x.y/P.ipa"}]}]
        """
        let all = Release.parse(Data(json.utf8))
        XCTAssertEqual(all.map(\.version), ["7.0.0-beta.2", "6.10.0", "6.0.0"])
        XCTAssertEqual(all.map(\.beta), [true, false, false])
        XCTAssertEqual(all[0].title, "7.0.0, бета 2")
        XCTAssertEqual(all[0].parts.news, ["- Звонки"]); XCTAssertEqual(all[0].parts.untested, ["- Звук"])
        XCTAssertTrue(Release.isNewer("7.0.0", than: "7.0.0-beta.2")); XCTAssertFalse(Release.isNewer("7.0.0-beta.2", than: "7.0.0"))
        XCTAssertTrue(Release.isNewer("7.0.0-beta.10", than: "7.0.0-beta.2")); XCTAssertTrue(Release.isNewer("7.0.0-beta.1", than: "6.10.0"))
        let mixed = json.replacingOccurrences(of: "v6.0.0", with: "store-v1.1.0")
        XCTAssertEqual(Release.parse(Data(mixed.utf8)).filter { !$0.beta }.map(\.version), ["6.10.0", "1.1.0"])
        XCTAssertEqual(Source.parse(" https://github.com/a/b-c/releases ")?.repo, "a/b-c")
        XCTAssertNil(Source.parse("https://github.com/a/..")); XCTAssertNil(Source.parse("hello"))
    }

    /// Betas stay hidden until the person switches them on, and a beta of the store is replaced by its finished version
    @MainActor func testBetas() {
        let settings = UserDefaults.standard, own = "installed." + Source.store.id
        settings.set(true, forKey: "shotBeta")
        defer { ["shotBeta", "betas", own].forEach(settings.removeObject) }
        let catalog = Catalog()
        settings.set(false, forKey: "betas")
        XCTAssertNil(catalog.beta(.pulse)); XCTAssertEqual(catalog.latest(.pulse)?.version, "6.2.0"); XCTAssertTrue(catalog.older(.pulse).isEmpty)
        settings.set(true, forKey: "betas")
        XCTAssertEqual(catalog.beta(.pulse)?.version, "7.0.0-beta.1"); XCTAssertEqual(catalog.latest(.pulse)?.version, "6.2.0")
        let now = Bundle.main.infoDictionary!["CFBundleShortVersionString"] as! String
        settings.set(now + "-beta.1", forKey: own)
        XCTAssertTrue(Release.isNewer(now, than: Catalog.storeVersion!))
        settings.set("0.9.0", forKey: own)
        XCTAssertEqual(Catalog.storeVersion, now)
    }

    /// The store signs a new version of itself only under its own ID
    func testSelfUpdate() throws {
        let folder = FileManager.default.temporaryDirectory
        let ipa = folder.appendingPathComponent("store.ipa"), out = folder.appendingPathComponent("out/store-signed.ipa")
        try fixture("Store.ipa").write(to: ipa)
        let app = try Signer.sign(ipa: ipa, certificate: certificate(), wantedID: nil, output: out, replacingStore: true)
        XCTAssertEqual(app.bundleID, Bundle.main.bundleIdentifier); XCTAssertEqual(app.version, "1.1.0")
    }

    /// Signs the released Pulse and hands it over the way iOS would fetch it
    func testSignAndServe() async throws {
        let ipa = FileManager.default.temporaryDirectory.appendingPathComponent("pulse.ipa")
        try? fixture("Pulse.ipa").write(to: ipa)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("out/signed.ipa")
        let app = try Signer.sign(ipa: ipa, certificate: certificate("legacy.p12"), wantedID: "com.test.pulse", output: out)
        XCTAssertEqual(app.bundleID, "com.test.pulse"); XCTAssertEqual(app.title, "Pulse"); XCTAssertEqual(app.version, "6.0.0")
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path + ".key"))
        XCTAssertThrowsError(try Signer.sign(ipa: ipa, certificate: certificate(), wantedID: nil, output: out, replacingStore: true))
        XCTAssertThrowsError(try Signer.sign(ipa: Bundle(for: Self.self).bundleURL.appendingPathComponent("Fixtures/ca.pem"), certificate: certificate(), wantedID: nil, output: out))

        let whole = try Data(contentsOf: out)
        let server = try LocalServer(file: out)
        let finished = expectation(description: "handed over")
        finished.assertForOverFulfill = false
        server.onProgress = { if $0 == 1 { finished.fulfill() } }
        let port = try await server.start()
        let base = "http://127.0.0.1:\(port)/"
        let (got, _) = try await URLSession.shared.data(from: URL(string: base + server.token + "/app.ipa")!)
        XCTAssertEqual(got, whole)
        var part = URLRequest(url: URL(string: base + server.token + "/app.ipa")!)
        part.setValue("bytes=10-19", forHTTPHeaderField: "Range")
        let (piece, answer) = try await URLSession.shared.data(for: part)
        XCTAssertEqual(piece, whole[10..<20]); XCTAssertEqual((answer as? HTTPURLResponse)?.statusCode, 206)
        let (_, wrong) = try await URLSession.shared.data(from: URL(string: base + "guess/app.ipa")!)
        XCTAssertEqual((wrong as? HTTPURLResponse)?.statusCode, 404)
        await fulfillment(of: [finished], timeout: 5)
        server.stop()
        // Picked up by the workflow for a check with Apple's own codesign
        try? FileManager.default.removeItem(atPath: "/tmp/store-signed.ipa")
        try? whole.write(to: URL(fileURLWithPath: "/tmp/store-signed.ipa"))
    }

    /// The way files arrive from the picker: a temporary copy, in any order
    @MainActor func testDraft() throws {
        let draft = CertificateDraft(), folder = FileManager.default.temporaryDirectory
        for name in ["wildcard.mobileprovision", "legacy.p12"] {
            let copy = folder.appendingPathComponent(name)
            try fixture(name).write(to: copy)
            draft.take(copy)
            XCTAssertNil(draft.problem)
            XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        }
        let c = try Certificate.open(p12: XCTUnwrap(draft.p12).data, password: "test", profile: XCTUnwrap(draft.profile).data)
        XCTAssertEqual(c.team, "TESTTEAM01")
        let zip = folder.appendingPathComponent("a.zip")
        try Data("x".utf8).write(to: zip)
        draft.take(zip)
        XCTAssertNotNil(draft.problem)
        XCTAssertNotNil(draft.p12)
        draft.clear()
        XCTAssertNil(draft.p12)
    }

    /// Stores up to 1.0.1 remembered Pulse under its old address
    @MainActor func testMove() {
        let settings = UserDefaults.standard, now = "team." + Source.pulse.id, old = "team." + Source.oldPulse.id
        settings.removeObject(forKey: now)
        settings.set("TEAM", forKey: old)
        _ = Installer()
        XCTAssertEqual(settings.string(forKey: now), "TEAM")
        settings.removeObject(forKey: now)
        settings.removeObject(forKey: old)
    }

    @MainActor func testVault() throws {
        let vault = Vault(), c = try certificate()
        try vault.add(c)
        XCTAssertEqual(Vault().active, c)
        try vault.remove(c)
        XCTAssertFalse(Vault().all.contains(c))
    }
}
