import AVFoundation
import CryptoKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A video, circle or file kept on the server in encrypted pieces. The key travels only inside the encrypted message.
struct MediaInfo: Codable, Hashable {
    var id: String
    var key: String    // base64, 32 bytes
    var size: Int      // bytes before encryption
    var name: String
    var w: Int? = nil
    var h: Int? = nil

    init(size: Int, name: String, w: Int? = nil, h: Int? = nil) {
        id = UUID().uuidString.lowercased()
        key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
        self.size = size
        self.name = name
        self.w = w
        self.h = h
    }

    /// The other side fills this in, so nothing in it is trusted
    var isValid: Bool {
        id.range(of: "^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$", options: .regularExpression) != nil
            && Data(base64Encoded: key)?.count == 32 && size > 0 && size <= FileBox.limit
    }

    var safeName: String {
        let clean = name.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters).union(.newlines)).joined(separator: "_")
        var trimmed = String(clean.drop { $0 == "." || $0 == " " }.suffix(100))
        while trimmed.utf8.count > 200 { trimmed.removeFirst() } // file systems allow 255 bytes
        return trimmed.isEmpty ? "Файл" : trimmed
    }

    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
}

enum TransferError: Error {
    case offline
    case gone
    case refused(String)
}

/// Pieces of 1 MB, each sealed with AES-GCM. The piece number is part of the seal, so pieces cannot be swapped or cut off.
/// Shared with Android (FileBox.kt) and the server (/api/files).
enum FileBox {
    static let piece = 1 << 20
    static let limit = 100 << 20
    static let autoLimit = 20 << 20 // bigger files wait for a tap

    static func count(_ size: Int) -> Int { max(1, (size + piece - 1) / piece) }
    private static func tag(_ index: Int, _ total: Int) -> Data { Data("\(index)/\(total)".utf8) }

    private static func request(_ method: String, _ path: String) throws -> URLRequest {
        guard let token = KeychainHelper.load(key: "pulse_jwt"), !token.isEmpty,
              let url = URL(string: "\(OnlineRelayManager.httpBase)/api/files/\(path)") else { throw TransferError.offline }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 90
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return req
    }

    private static func check(_ data: Data, _ response: URLResponse, reading: Bool) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200 { return }
        if code == 404 && reading { throw TransferError.gone }
        guard [400, 401, 403, 404, 413, 507].contains(code) else { throw TransferError.offline }
        let text = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
        throw TransferError.refused(code == 413 || code == 507 ? text ?? "Не удалось отправить файл" : "Не удалось отправить файл")
    }

    private static func network<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch let error as TransferError { throw error } catch is URLError {
            try Task.checkCancellation()
            throw TransferError.offline
        }
    }

    static func upload(_ source: URL, _ info: MediaInfo, progress: @escaping (Double) -> Void) async throws {
        guard let raw = Data(base64Encoded: info.key), let handle = try? FileHandle(forReadingFrom: source) else {
            throw TransferError.refused("Файл не найден на телефоне")
        }
        defer { try? handle.close() }
        let total = count(info.size)
        for index in 0..<total {
            try Task.checkCancellation()
            guard let part = try handle.read(upToCount: piece),
                  let sealed = try AES.GCM.seal(part, using: SymmetricKey(data: raw), authenticating: tag(index, total)).combined else {
                throw TransferError.refused("Не удалось прочитать файл")
            }
            let req = try request("PUT", "\(info.id)/\(index)")
            try await network {
                let (data, response) = try await URLSession.shared.upload(for: req, from: sealed)
                try check(data, response, reading: false)
            }
            progress(Double(index + 1) / Double(total))
        }
    }

    static func download(_ info: MediaInfo, to target: URL, progress: @escaping (Double) -> Void) async throws {
        guard let raw = Data(base64Encoded: info.key) else { throw TransferError.gone }
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        guard fm.createFile(atPath: temp.path, contents: nil), let handle = try? FileHandle(forWritingTo: temp) else { throw TransferError.offline }
        defer { try? handle.close() }
        let total = count(info.size)
        for index in 0..<total {
            try Task.checkCancellation()
            let req = try request("GET", "\(info.id)/\(index)")
            let sealed: Data = try await network {
                let (data, response) = try await URLSession.shared.data(for: req)
                try check(data, response, reading: true)
                return data
            }
            guard let box = try? AES.GCM.SealedBox(combined: sealed),
                  let plain = try? AES.GCM.open(box, using: SymmetricKey(data: raw), authenticating: tag(index, total)) else { throw TransferError.gone }
            try handle.write(contentsOf: plain)
            progress(Double(index + 1) / Double(total))
        }
        try handle.close()
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: target)
        try fm.moveItem(at: temp, to: target)
    }

    /// Best effort: the server removes old files by itself
    static func delete(_ info: MediaInfo) {
        guard let req = try? request("DELETE", info.id) else { return }
        URLSession.shared.dataTask(with: req).resume()
    }
}

extension ChatMessage {
    /// Files live next to the history, one folder per message
    private var folder: URL {
        let safe = String(id.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }.prefix(80))
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("media", isDirectory: true)
            .appendingPathComponent(safe.isEmpty ? "_" : safe, isDirectory: true)
    }
    var fileURL: URL? { file.map { folder.appendingPathComponent($0.safeName) } }
    var localFile: URL? { fileURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } }
    func removeFiles() { if file != nil { try? FileManager.default.removeItem(at: folder) } }

    var isText: Bool { kind == nil && imageData == nil && audioData == nil }
    var waitsForUpload: Bool { isFromMe && status == .sending && file != nil && ready != true }

    static func title(_ kind: String?, file: MediaInfo?, sticker: Int?) -> String? {
        switch kind {
        case "video": return "Видео"
        case "circle": return "Кружок"
        case "file": return file?.safeName ?? "Файл"
        case "sticker": return sticker.flatMap { Sticker.all.indices.contains($0) ? "Стикер «\(Sticker.all[$0].name)»" : nil } ?? "Стикер"
        default: return nil
        }
    }
}

extension MeshManager {
    /// Notes to self. They never leave the phone. "~" cannot be part of a username.
    static let savedId = "~saved"

    /// Chats with replies, reactions and the rest, unlike the Bluetooth ones
    func isRich(_ chatId: String) -> Bool { chatId == Self.savedId || peerUsername(chatId) != nil }

    func ensureSaved() {
        guard !myUsername.isEmpty, !rooms.contains(where: { $0.id == Self.savedId }) else { return }
        rooms.append(ChatRoom(
            id: Self.savedId, title: "Избранное", avatar: "", isGroup: false, memberIds: [],
            lastMessageText: "", lastMessageDate: .distantPast, supportsPhotos: true
        ))
    }

    func sendSticker(_ index: Int, in chatId: String, ttl: TTLOption, replyTo: ChatMessage?) {
        var msg = onlineMessage(chatId, text: ChatMessage.title("sticker", file: nil, sticker: index) ?? "", ttl: ttl)
        msg.kind = "sticker"
        msg.sticker = index
        msg.replyToId = replyTo?.id
        msg.replyText = replyTo.map { String($0.text.prefix(120)) }
        appendMessage(msg)
        transmit(msg)
    }

    /// Takes the file away from `source`. Returns a text for the user when it cannot be sent.
    @discardableResult
    func sendFile(
        _ source: URL, kind: String, name: String, in chatId: String, ttl: TTLOption, replyTo: ChatMessage? = nil,
        preview: Data? = nil, size: CGSize? = nil, duration: Double? = nil, forwardedFrom: String? = nil
    ) -> String? {
        let bytes = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard bytes > 0 else { return "Файл пустой или не открывается" }
        guard bytes <= FileBox.limit else { return "Больше 100 МБ, такое пока не отправить" }
        let info = MediaInfo(size: bytes, name: name, w: size.map { Int($0.width) }, h: size.map { Int($0.height) })
        var msg = onlineMessage(chatId, text: ChatMessage.title(kind, file: info, sticker: nil) ?? name, ttl: ttl)
        msg.kind = kind
        msg.file = info
        msg.preview = preview
        msg.duration = duration
        msg.forwardedFrom = forwardedFrom
        msg.replyToId = replyTo?.id
        msg.replyText = replyTo.map { String($0.text.prefix(120)) }
        if chatId == Self.savedId { msg.ready = true } else { msg.expiresAt = nil } // the timer starts when it is sent
        guard let target = msg.fileURL else { return "Не удалось сохранить файл" }
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: source, to: target)
        } catch { return "На телефоне не хватает места" }
        appendMessage(msg)
        upload(msg)
        return nil
    }

    func forwardFile(_ msg: ChatMessage, to chatId: String) -> String? {
        guard let local = msg.localFile else { return "Сначала скачай файл" }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard (try? FileManager.default.copyItem(at: local, to: copy)) != nil else { return "На телефоне не хватает места" }
        let size = msg.file.flatMap { f in f.w.flatMap { w in f.h.map { CGSize(width: w, height: $0) } } }
        return sendFile(
            copy, kind: msg.kind ?? "file", name: msg.file?.safeName ?? "Файл", in: chatId, ttl: .off, preview: msg.preview, size: size,
            duration: msg.duration, forwardedFrom: msg.forwardedFrom ?? (msg.isFromMe ? myName : msg.senderName)
        )
    }

    // MARK: Transfers

    func upload(_ msg: ChatMessage) {
        guard msg.waitsForUpload, peerUsername(msg.chatId) != nil, transferTasks[msg.id] == nil, let info = msg.file else { return }
        guard let source = msg.localFile else { return setStatus(msg.id, .failed) }
        let background = UIApplication.shared.beginBackgroundTask()
        transfers[msg.id] = 0
        transferTasks[msg.id] = Task { @MainActor in
            defer {
                transferTasks[msg.id] = nil
                transfers[msg.id] = nil
                UIApplication.shared.endBackgroundTask(background)
            }
            do {
                try await FileBox.upload(source, info) { part in DispatchQueue.main.async { if self.transfers[msg.id] != nil { self.transfers[msg.id] = part } } }
                change(msg.id, in: msg.chatId) {
                    $0.ready = true
                    if $0.ttlSeconds > 0 { $0.expiresAt = Date().addingTimeInterval(TimeInterval($0.ttlSeconds)) }
                }
                transmit(msg)
            } catch TransferError.offline {
                tryAgain { self.upload($0) } find: { self.message(msg.id, in: msg.chatId) }
            } catch is CancellationError {
                return
            } catch {
                if case TransferError.refused(let text) = error { notice = text }
                setStatus(msg.id, .failed)
            }
        }
    }

    func download(_ msg: ChatMessage) {
        guard !msg.isFromMe || msg.status != .sending, msg.lost != true, msg.localFile == nil,
              transferTasks[msg.id] == nil, let info = msg.file, let target = msg.fileURL else { return }
        transfers[msg.id] = 0
        transferTasks[msg.id] = Task { @MainActor in
            defer {
                transferTasks[msg.id] = nil
                transfers[msg.id] = nil
            }
            do {
                try await FileBox.download(info, to: target) { part in DispatchQueue.main.async { if self.transfers[msg.id] != nil { self.transfers[msg.id] = part } } }
                guard message(msg.id, in: msg.chatId) != nil else { return msg.removeFiles() }
                change(msg.id, in: msg.chatId) {
                    $0.ready = true
                    if $0.ttlSeconds > 0, $0.expiresAt == nil { $0.expiresAt = Date().addingTimeInterval(TimeInterval($0.ttlSeconds)) }
                }
                if !msg.isFromMe { FileBox.delete(info) }
            } catch TransferError.gone {
                change(msg.id, in: msg.chatId) { $0.lost = true }
            } catch TransferError.offline {
                tryAgain { self.download($0) } find: { self.message(msg.id, in: msg.chatId) }
            } catch is CancellationError {
                return
            } catch {
                notice = "Не удалось скачать файл"
            }
        }
    }

    /// Without a connection nothing is scheduled: `resumeTransfers` runs on reconnect
    private func tryAgain(_ run: @escaping (ChatMessage) -> Void, find: @escaping () -> ChatMessage?) {
        guard onlineRelay.isConnected else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { find().map(run) }
    }

    func message(_ id: String, in chatId: String) -> ChatMessage? { messagesByChat[chatId]?.first { $0.id == id } }

    func wantsAutoDownload(_ msg: ChatMessage) -> Bool {
        !msg.isFromMe && msg.ready != true && msg.lost != true && (msg.file.map { $0.size <= FileBox.autoLimit } ?? false)
    }

    func resumeTransfers() {
        for msg in messagesByChat.values.joined() where msg.file != nil {
            if msg.waitsForUpload { upload(msg) } else if wantsAutoDownload(msg) { download(msg) }
        }
    }

    /// Call for messages that leave the history
    func forget(_ list: [ChatMessage]) {
        for msg in list where msg.file != nil {
            transferTasks[msg.id]?.cancel()
            msg.removeFiles()
        }
    }
}

// MARK: - Preparing videos

enum VideoMaker {
    struct Clip {
        let url: URL
        let preview: Data?
        let size: CGSize
        let duration: Double
    }

    static func temporary(_ ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    /// 720p, or smaller when a long video would not fit into the limit
    static func compress(_ source: URL) async -> Clip? {
        let asset = AVURLAsset(url: source)
        for preset in [AVAssetExportPreset1280x720, AVAssetExportPreset960x540, AVAssetExportPreset640x480] {
            guard let url = await export(asset, preset, nil) else { continue }
            let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if bytes <= FileBox.limit || preset == AVAssetExportPreset640x480 { return await describe(url) }
            try? FileManager.default.removeItem(at: url)
        }
        return nil
    }

    /// Joins the pieces recorded by different cameras into one 480x480 video
    static func circle(_ parts: [URL]) async -> Clip? {
        let film = AVMutableComposition()
        guard let video = film.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audio = film.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
        var at = CMTime.zero
        for part in parts {
            let asset = AVURLAsset(url: part)
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let (range, natural, turn) = try? await track.load(.timeRange, .naturalSize, .preferredTransform),
                  range.duration > .zero, (try? video.insertTimeRange(range, of: track, at: at)) != nil else { continue }
            if let sound = try? await asset.loadTracks(withMediaType: .audio).first, let span = try? await sound.load(.timeRange) {
                try? audio.insertTimeRange(CMTimeRange(start: span.start, duration: CMTimeMinimum(span.duration, range.duration)), of: sound, at: at)
            }
            let frame = CGRect(origin: .zero, size: natural).applying(turn)
            let scale = 480 / max(1, min(frame.width, frame.height))
            layer.setTransform(
                turn.concatenating(CGAffineTransform(translationX: -frame.minX, y: -frame.minY))
                    .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                    .concatenating(CGAffineTransform(translationX: (480 - frame.width * scale) / 2, y: (480 - frame.height * scale) / 2)),
                at: at
            )
            at = at + range.duration
        }
        guard at > .zero else { return nil }
        let step = AVMutableVideoCompositionInstruction()
        step.timeRange = CMTimeRange(start: .zero, duration: film.duration)
        step.layerInstructions = [layer]
        let look = AVMutableVideoComposition()
        look.renderSize = CGSize(width: 480, height: 480)
        look.frameDuration = CMTime(value: 1, timescale: 30)
        look.instructions = [step]
        guard let url = await export(film, AVAssetExportPreset640x480, look) else { return nil }
        return await describe(url)
    }

    private static func export(_ asset: AVAsset, _ preset: String, _ look: AVVideoComposition?) async -> URL? {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { return nil }
        let url = temporary("mp4")
        session.outputURL = url
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        session.metadataItemFilter = .forSharing() // no place where it was filmed
        if let look = look { session.videoComposition = look }
        await session.export()
        if session.status == .completed { return url }
        try? FileManager.default.removeItem(at: url)
        return nil
    }

    private static func describe(_ url: URL) async -> Clip {
        let asset = AVURLAsset(url: url)
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        let images = AVAssetImageGenerator(asset: asset)
        images.appliesPreferredTrackTransform = true
        images.maximumSize = CGSize(width: 480, height: 480)
        let frame = try? images.copyCGImage(at: CMTime(seconds: min(0.3, duration / 2), preferredTimescale: 600), actualTime: nil)
        let picture = frame.map { UIImage(cgImage: $0) }
        return Clip(url: url, preview: picture?.jpegData(compressionQuality: 0.6), size: picture?.size ?? CGSize(width: 480, height: 480), duration: duration)
    }
}

struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { got in
            let copy = VideoMaker.temporary(got.file.pathExtension)
            try FileManager.default.copyItem(at: got.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}

/// The system file picker in copy mode: apps with a personal certificate often may not open files in place
struct FilePicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item, .data], asCopy: true)
        picker.delegate = context.coordinator
        picker.shouldShowFileExtensions = true
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) { context.coordinator.parent = self }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var parent: FilePicker
        init(_ parent: FilePicker) { self.parent = parent }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { parent.onPick(url) }
            parent.dismiss()
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { parent.dismiss() }
    }
}

/// The system camera for photos and videos
struct CameraPicker: UIViewControllerRepresentable {
    let onPhoto: (Data) -> Void
    let onMovie: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.videoQuality = .typeHigh
        picker.videoMaximumDuration = 600
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) { context.coordinator.parent = self }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let url = info[.mediaURL] as? URL {
                let copy = VideoMaker.temporary(url.pathExtension)
                if (try? FileManager.default.copyItem(at: url, to: copy)) != nil { parent.onMovie(copy) }
            } else if let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.9) {
                parent.onPhoto(data)
            }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
