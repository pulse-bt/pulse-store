import SwiftUI
import XCTest
@testable import Pulse

/// Needs the throwaway server and the echo bot from messenger/test (see .github/workflows/messenger-test.yml)
@MainActor
final class ChatTests: XCTestCase {
    private let chat = "online_echobot"

    private func wait(_ what: String, _ seconds: Double = 60, _ ready: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !ready() {
            if Date() > end { return XCTFail("Не дождались: \(what)") }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    private func shot(_ view: some View, _ name: String) async throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return XCTFail("no scene") }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        try await Task.sleep(nanoseconds: 2_500_000_000)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        try image.pngData()?.write(to: URL(fileURLWithPath: "/tmp/pulse-shots/\(name).png"))
        window.isHidden = true
    }

    private func film(_ name: String) throws -> URL {
        let copy = VideoMaker.temporary("mp4")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/tmp/pulse-films/\(name).mp4"), to: copy)
        return copy
    }

    func testEverythingComesBack() async throws {
        let mesh = MeshManager(), auth = AuthManager()
        auth.register(email: "ios@x.test", password: "secret1", code: "", username: "iosuser", displayName: "Марк", publicKey: mesh.crypto.publicKeyBase64) { name, _, _, _ in
            mesh.switchAccount(username: name)
        }
        try await wait("подключение") { mesh.onlineRelay.isConnected }
        _ = mesh.openOnlineChat(username: "echobot")
        func back(_ kind: String) -> ChatMessage? { mesh.messagesByChat[chat]?.last { !$0.isFromMe && $0.kind == kind } }

        // A file of several pieces, the last one incomplete
        let data = Data((0..<2_600_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })
        let file = VideoMaker.temporary("bin")
        try data.write(to: file)
        XCTAssertNil(mesh.sendFile(file, kind: "file", name: "Договор.pdf", in: chat, ttl: .off))
        try await wait("файл назад") { back("file")?.localFile != nil }
        XCTAssertEqual(try back("file")?.localFile.map { try Data(contentsOf: $0) }, data)
        XCTAssertEqual(back("file")?.text, "Договор.pdf")
        XCTAssertGreaterThanOrEqual(mesh.messagesByChat[chat]?.first?.status.rank ?? 0, DeliveryStatus.sent.rank)

        for index in [0, 1] { mesh.sendSticker(index, in: chat, ttl: .off, replyTo: nil) }
        try await wait("стикер назад") { back("sticker")?.sticker == 1 }

        let clip = await VideoMaker.compress(try film("wide"))
        XCTAssertNotNil(clip?.preview)
        if let clip = clip {
            XCTAssertNil(mesh.sendFile(clip.url, kind: "video", name: "video.mp4", in: chat, ttl: .off, preview: clip.preview, size: clip.size, duration: clip.duration))
        }
        try await wait("видео назад") { back("video")?.localFile != nil }
        XCTAssertEqual(back("video")?.duration ?? 0, 3, accuracy: 0.5)

        // Two pieces of different shape, like after changing the camera
        let circle = await VideoMaker.circle([try film("wide"), try film("tall")])
        XCTAssertEqual(circle?.duration ?? 0, 6, accuracy: 0.7)
        XCTAssertEqual(circle?.size, CGSize(width: 480, height: 480))
        if let clip = circle {
            XCTAssertNil(mesh.sendFile(clip.url, kind: "circle", name: "circle.mp4", in: chat, ttl: .off, preview: clip.preview, size: clip.size, duration: clip.duration))
        }
        try await wait("кружок назад") { back("circle")?.localFile != nil }

        // Notes stay on the phone
        mesh.sendText("Код от домофона: спросить", in: MeshManager.savedId)
        if let got = back("file") { mesh.forward(got, to: MeshManager.savedId) }
        let notes = mesh.messagesByChat[MeshManager.savedId] ?? []
        XCTAssertEqual(notes.count, 2)
        XCTAssertTrue(notes.allSatisfy { $0.status == .read })
        XCTAssertNotNil(notes.last?.localFile)

        try await shot(NavigationStack { ChatView(chatId: chat) }.environmentObject(mesh).environmentObject(auth), "chat")
        try await shot(NavigationStack { ChatView(chatId: MeshManager.savedId) }.environmentObject(mesh).environmentObject(auth), "saved")
        try await shot(RootView().environmentObject(mesh).environmentObject(auth), "list")
        try await wait("доп. юзы") { mesh.loadExtraNames(); return mesh.extraUsernames.count == 7 }
        try await shot(NavigationStack { MyProfileView() }.environmentObject(mesh).environmentObject(auth), "profile")
        try await shot(LazyVGrid(columns: [GridItem(), GridItem()]) { ForEach(Sticker.all.indices, id: \.self) { StickerView(index: $0) } }, "stickers")

        // Deleting a message deletes its file, and history survives a restart
        let gone = back("video")?.localFile
        if let msg = back("video") { mesh.delete(msg, forBoth: false) }
        XCTAssertFalse(gone.map { FileManager.default.fileExists(atPath: $0.path) } ?? true)
        await withCheckedContinuation { done in mesh.saveHistory(now: true) { _ in done.resume() } }
        XCTAssertNotNil(MeshManager().messagesByChat[chat]?.last { !$0.isFromMe && $0.kind == "circle" }?.localFile)
    }
}
