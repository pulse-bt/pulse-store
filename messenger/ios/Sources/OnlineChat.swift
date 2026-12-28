import Foundation
import UIKit

/// What travels inside an end-to-end encrypted "E2E2:" payload. Shared with Android.
struct Envelope: Codable {
    var k: String              // text, photo, voice, video, circle, file, sticker, read, edit, del, react
    var x: String? = nil       // text, or the emoji of a reaction
    var d: String? = nil       // base64 media
    var r: String? = nil       // id of the message this one refers to
    var rt: String? = nil      // quoted text
    var ids: [String]? = nil   // read message ids
    var ttl: Int? = nil
    var dur: Double? = nil
    var w: [Int]? = nil        // waveform, 0...100
    var fwd: String? = nil     // original author of a forwarded message
    var f: MediaInfo? = nil    // where the encrypted file is and its key
    var th: String? = nil      // base64 JPEG preview
    var s: Int? = nil          // sticker number
}

/// Edits, reactions and read marks that still have to reach the server.
struct OutboxItem: Codable {
    let id: String
    let to: String
    let envelope: Envelope
}

extension MeshManager {
    static let onlinePrefix = "online_"

    func peerUsername(_ chatId: String) -> String? {
        chatId.hasPrefix(Self.onlinePrefix) ? String(chatId.dropFirst(Self.onlinePrefix.count)) : nil
    }

    func isMuted(_ username: String) -> Bool { UserDefaults.standard.bool(forKey: "pulse_mute_\(username.lowercased())") }
    func isBlocked(_ username: String) -> Bool { UserDefaults.standard.bool(forKey: "pulse_block_\(username.lowercased())") }
    func setMuted(_ value: Bool, _ username: String) {
        UserDefaults.standard.set(value, forKey: "pulse_mute_\(username.lowercased())")
        objectWillChange.send()
    }
    func setBlocked(_ value: Bool, _ username: String) {
        UserDefaults.standard.set(value, forKey: "pulse_block_\(username.lowercased())")
        objectWillChange.send()
    }

    func setupOnlineRelay() {
        onlineRelay.onConnected = { [weak self] in
            self?.resendUnsent()
            self?.resumeTransfers()
            PushManager.shared.start()
        }
        onlineRelay.onMessageReceived = { [weak self] id, from, body in self?.receiveOnline(id: id, from: from, body: body) }
        onlineRelay.onDelivered = { [weak self] id in self?.raiseStatus(of: [id], to: .delivered) }
        onlineRelay.onUndelivered = { [weak self] id in self?.markUndelivered(id) }
        onlineRelay.onTyping = { [weak self] from in
            guard let self = self, !self.isBlocked(from) else { return }
            self.typingUntil[from] = Date().addingTimeInterval(5)
        }
        if !myUsername.isEmpty { onlineRelay.connect(username: myUsername) }
    }

    // MARK: Keys

    /// Loads the peer's profile and key. Callers for one peer are served in order, so messages keep their order.
    func withPeer(_ username: String, refresh: Bool = false, _ done: @escaping (Bool) -> Void) {
        let fresh = profileLoadedAt[username].map { Date().timeIntervalSince($0) < 300 } ?? false
        if !refresh, fresh, keyWaiters[username] == nil, crypto.hasECDHKey(for: username) {
            done(true)
            return
        }
        if keyWaiters[username] != nil {
            keyWaiters[username]?.append(done)
            return
        }
        keyWaiters[username] = [done]
        onlineRelay.fetchUserProfile(username: username) { [weak self] profile in
            guard let self = self else { return }
            if let profile = profile {
                self.profiles[username] = profile
                self.profileLoadedAt[username] = Date()
                if let key = profile.public_key, !key.isEmpty {
                    _ = self.crypto.deriveSharedKey(peerId: username, remotePublicKeyBase64: key)
                }
            }
            let ready = self.crypto.hasECDHKey(for: username)
            while let next = self.keyWaiters[username]?.first {
                self.keyWaiters[username]?.removeFirst()
                next(ready)
            }
            self.keyWaiters[username] = nil
        }
    }

    // MARK: Sending

    func onlineMessage(_ chatId: String, text: String, image: Data? = nil, audio: Data? = nil, ttl: TTLOption?) -> ChatMessage {
        let seconds = (ttl ?? defaultTTL).rawValue
        return ChatMessage(
            id: UUID().uuidString, chatId: chatId, senderId: myId, senderName: myName, text: text,
            imageData: image, audioData: audio, timestamp: Date(), isFromMe: true, status: chatId == Self.savedId ? .read : .sending,
            ttlSeconds: seconds, expiresAt: seconds > 0 ? Date().addingTimeInterval(TimeInterval(seconds)) : nil
        )
    }

    func transmit(_ msg: ChatMessage) {
        if let user = peerUsername(msg.chatId) { pump(user) }
    }

    /// Sends what waits for this person, strictly one by one, so the order never changes.
    /// Ids stay the same on a retry, so the server keeps a single copy.
    private func pump(_ user: String) {
        guard !inFlight.contains(user) else { return }
        let msg = messagesByChat[Self.onlinePrefix + user]?.first { $0.isFromMe && $0.status == .sending && !$0.waitsForUpload }
        let item = msg == nil ? outbox.first { $0.to == user } : nil
        guard let id = msg?.id ?? item?.id else { return }
        inFlight.insert(user)
        withPeer(user) { [weak self] ready in
            guard let self = self else { return }
            let drop = {
                if msg != nil { self.setStatus(id, .failed) }
                self.outbox.removeAll { $0.id == id }
                self.saveHistory()
            }
            let next = {
                self.inFlight.remove(user)
                self.pump(user)
            }
            let later = {
                self.inFlight.remove(user)
                guard self.onlineRelay.isConnected else { return } // continues on reconnect
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.pump(user) }
            }
            guard ready else {
                if self.profileLoadedAt[user] != nil, (self.profiles[user]?.public_key ?? "").isEmpty { drop(); next() } else { later() }
                return
            }
            var payload: String?
            if let msg = msg {
                payload = self.payload(for: msg, to: user)
            } else if let item = item, (self.profiles[user]?.proto ?? 1) >= 2 { // an old app would show it as gibberish
                payload = self.seal(item.envelope, to: user)
            }
            guard let body = payload else { drop(); next(); return }
            self.onlineRelay.sendMessage(id: id, toUsername: user, payload: body, notify: msg != nil) { result in
                switch result {
                case .stored:
                    self.raiseStatus(of: [id], to: .sent)
                    self.outbox.removeAll { $0.id == id }
                    self.saveHistory()
                    next()
                case .rejected:
                    drop()
                    next()
                case .offline:
                    later()
                }
            }
        }
    }

    private func payload(for msg: ChatMessage, to user: String) -> String? {
        if (profiles[user]?.proto ?? 1) >= 2 {
            var env = Envelope(k: "text", x: msg.text)
            if let image = msg.imageData { env = Envelope(k: "photo", d: image.base64EncodedString()) }
            if let audio = msg.audioData {
                env = Envelope(k: "voice", d: audio.base64EncodedString(), dur: msg.duration, w: msg.waveform)
            }
            if let kind = msg.kind { // versions 6.0 and 6.1 show the text
                env = Envelope(k: kind, x: "\(msg.text). Обнови Pulse, чтобы открыть", dur: msg.duration, f: msg.file, th: msg.preview?.base64EncodedString(), s: msg.sticker)
            }
            env.r = msg.replyToId
            env.rt = msg.replyText
            env.ttl = msg.ttlSeconds > 0 ? msg.ttlSeconds : nil
            env.fwd = msg.forwardedFrom
            return seal(env, to: user)
        }
        // Apps before 6.0 only understand these three formats
        let (prefix, data): (String, Data) = msg.audioData.map { ("E2E_VOICE:", $0) }
            ?? msg.imageData.map { ("E2E_PHOTO:", $0) }
            ?? ("E2E:", Data((msg.kind == nil ? msg.text : "\(msg.text). Обнови Pulse, чтобы открыть").utf8))
        return crypto.encryptOnline(data, peerId: user).map { prefix + $0.base64EncodedString() }
    }

    private func seal(_ envelope: Envelope, to user: String) -> String? {
        guard let json = try? JSONEncoder().encode(envelope),
              let cipher = crypto.encryptOnline(json, peerId: user) else { return nil }
        return "E2E2:" + cipher.base64EncodedString()
    }

    func sendControl(_ envelope: Envelope, to user: String) {
        outbox.append(OutboxItem(id: UUID().uuidString, to: user, envelope: envelope))
        saveHistory()
        pump(user)
    }

    private func resendUnsent() {
        let users = Set(rooms.compactMap { peerUsername($0.id) } + outbox.map(\.to))
        users.forEach(pump)
    }

    func retry(_ msg: ChatMessage) {
        if msg.file != nil { // the server may have dropped the old copy, so send a new one
            change(msg.id, in: msg.chatId) {
                $0.file = $0.file.map { MediaInfo(size: $0.size, name: $0.name, w: $0.w, h: $0.h) }
                $0.ready = nil
                if $0.ttlSeconds > 0 { $0.expiresAt = nil }
            }
        }
        setStatus(msg.id, .sending)
        if let user = peerUsername(msg.chatId) { profileLoadedAt[user] = nil }
        transmit(msg)
        message(msg.id, in: msg.chatId).map(upload)
    }

    // MARK: Receiving

    private func receiveOnline(id: String, from: String, body: String) {
        if handledIds.contains(id) {
            onlineRelay.acknowledge([id])
            return
        }
        guard !processing.contains(id) else { return }
        if isBlocked(from) {
            onlineRelay.acknowledge([id])
            return
        }
        processing.insert(id)
        guard let mark = body.firstIndex(of: ":"), body.hasPrefix("E2E"),
              let cipher = Data(base64Encoded: String(body[body.index(after: mark)...])) else {
            accept(id, from, Envelope(k: "text", x: "⚠️ Без шифрования: \(body)"))
            return
        }
        let kind = String(body[..<mark])
        withPeer(from) { [weak self] ready in
            guard let self = self else { return }
            if ready, let plain = self.crypto.decryptOnline(cipher, peerId: from) {
                self.accept(id, from, Self.envelope(kind, plain))
                return
            }
            // The peer may have a new key (new phone or reinstall): load it once more
            self.withPeer(from, refresh: true) { ready in
                guard ready, Date().timeIntervalSince(self.profileLoadedAt[from] ?? .distantPast) < 60 else {
                    self.processing.remove(id) // offline: not confirmed, so the server sends it again
                    return
                }
                let plain = self.crypto.decryptOnline(cipher, peerId: from)
                self.accept(id, from, plain.flatMap { Self.envelope(kind, $0) }
                    ?? Envelope(k: "text", x: "🔒 Не удалось расшифровать сообщение"))
            }
        }
    }

    private static func envelope(_ kind: String, _ plain: Data) -> Envelope? {
        switch kind {
        case "E2E": return Envelope(k: "text", x: String(decoding: plain, as: UTF8.self))
        case "E2E_VOICE": return Envelope(k: "voice", d: plain.base64EncodedString())
        case "E2E_PHOTO": return Envelope(k: "photo", d: plain.base64EncodedString())
        case "E2E2": return try? JSONDecoder().decode(Envelope.self, from: plain)
        default: return nil
        }
    }

    private func accept(_ id: String, _ from: String, _ envelope: Envelope?) {
        let env = envelope ?? Envelope(k: "text", x: "Сообщение из новой версии Pulse. Обновите приложение.")
        let chatId = Self.onlinePrefix + from
        switch env.k {
        case "read":
            raiseStatus(of: env.ids ?? [], to: .read, in: chatId)
        case "edit":
            update(env.r, in: chatId, fromMe: false) { $0.text = env.x ?? $0.text; $0.edited = true }
        case "del":
            if let ref = env.r { remove(ref, in: chatId, fromMe: false) }
        case "react":
            update(env.r, in: chatId, fromMe: nil) { $0.reactions = Self.merged($0.reactions, from, env.x) }
        default:
            typingUntil[from] = nil
            let media = env.d.flatMap { Data(base64Encoded: $0) }
            let ttl = max(0, env.ttl ?? 0)
            let file = env.f.flatMap { $0.isValid ? $0 : nil }
            let known = env.k == "sticker" ? env.s.map(Sticker.all.indices.contains) == true : ["video", "circle", "file"].contains(env.k) && file != nil
            let title = known ? ChatMessage.title(env.k, file: file, sticker: env.s) : nil
            var msg = ChatMessage(
                id: id, chatId: chatId, senderId: chatId, senderName: profiles[from]?.display_name ?? "@\(from)",
                text: env.k == "photo" ? "Фото" : env.k == "voice" ? "Голосовое сообщение" : title ?? env.x ?? "Сообщение из новой версии Pulse. Обнови приложение.",
                imageData: env.k == "photo" ? media : nil, audioData: env.k == "voice" ? media : nil,
                timestamp: Date(), isFromMe: false, status: .delivered, ttlSeconds: ttl,
                expiresAt: ttl > 0 ? Date().addingTimeInterval(TimeInterval(ttl)) : nil
            )
            msg.replyToId = env.r
            msg.replyText = env.rt
            msg.duration = env.dur
            msg.waveform = env.w
            msg.forwardedFrom = env.fwd
            if known {
                msg.kind = env.k
                msg.sticker = env.s
                msg.preview = env.th.flatMap { Data(base64Encoded: $0) }
                if let file = file, env.k != "sticker" {
                    msg.file = file
                    msg.expiresAt = nil // the timer starts when the file is here
                }
            }
            deliver(msg, from: from)
            if wantsAutoDownload(msg) { download(msg) }
        }
        handledIds.insert(id)
        // Confirm only after the message is safely on disk
        saveHistory(now: true) { [weak self] saved in
            self?.processing.remove(id)
            if saved { self?.onlineRelay.acknowledge([id]) } else { self?.handledIds.remove(id) }
        }
    }

    private func deliver(_ msg: ChatMessage, from: String) {
        _ = openOnlineChat(username: from)
        let isNew = !(messagesByChat[msg.chatId] ?? []).contains { $0.id == msg.id }
        appendMessage(msg)
        guard isNew else { return }
        if activeChatId == msg.chatId && UIApplication.shared.applicationState == .active {
            sendControl(Envelope(k: "read", ids: [msg.id]), to: from)
            return
        }
        if let i = rooms.firstIndex(where: { $0.id == msg.chatId }) { rooms[i].unread = (rooms[i].unread ?? 0) + 1 }
        PushManager.clearPlaceholders()
        if !isMuted(from) {
            voiceAndNotify.sendLocalNotification(title: msg.senderName, body: msg.text, sound: soundEnabled)
        }
    }

    // MARK: Chat actions

    func markRead(_ chatId: String) {
        guard let i = rooms.firstIndex(where: { $0.id == chatId }), let count = rooms[i].unread, count > 0 else { return }
        rooms[i].unread = 0
        saveHistory()
        let ids = (messagesByChat[chatId] ?? []).filter { !$0.isFromMe }.suffix(count).map(\.id)
        if let user = peerUsername(chatId), !ids.isEmpty { sendControl(Envelope(k: "read", ids: Array(ids)), to: user) }
    }

    func edit(_ msg: ChatMessage, to text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != msg.text else { return }
        update(msg.id, in: msg.chatId, fromMe: true) { $0.text = clean; $0.edited = true }
        if let user = peerUsername(msg.chatId) { sendControl(Envelope(k: "edit", x: clean, r: msg.id), to: user) }
    }

    func delete(_ msg: ChatMessage, forBoth: Bool) {
        remove(msg.id, in: msg.chatId, fromMe: nil)
        if forBoth, msg.isFromMe, let user = peerUsername(msg.chatId) {
            sendControl(Envelope(k: "del", r: msg.id), to: user)
            msg.file.map(FileBox.delete)
        }
    }

    func react(_ emoji: String, to msg: ChatMessage) {
        let next = msg.reactions?["me"] == emoji ? nil : emoji
        update(msg.id, in: msg.chatId, fromMe: nil) { $0.reactions = Self.merged($0.reactions, "me", next) }
        if let user = peerUsername(msg.chatId) { sendControl(Envelope(k: "react", x: next ?? "", r: msg.id), to: user) }
    }

    func forward(_ msg: ChatMessage, to chatId: String) {
        if msg.file != nil {
            notice = forwardFile(msg, to: chatId)
            return
        }
        var copy = onlineMessage(chatId, text: msg.text, image: msg.imageData, audio: msg.audioData, ttl: .off)
        copy.duration = msg.duration
        copy.waveform = msg.waveform
        copy.kind = msg.kind
        copy.sticker = msg.sticker
        copy.forwardedFrom = msg.forwardedFrom ?? (msg.isFromMe ? myName : msg.senderName)
        appendMessage(copy)
        transmit(copy)
    }

    private static func merged(_ old: [String: String]?, _ who: String, _ emoji: String?) -> [String: String]? {
        var all = old ?? [:]
        all[who] = (emoji ?? "").isEmpty ? nil : String((emoji ?? "").prefix(4))
        return all.isEmpty ? nil : all
    }

    // MARK: Message updates

    private func update(_ id: String?, in chatId: String, fromMe: Bool?, _ change: (inout ChatMessage) -> Void) {
        guard let id = id, let i = messagesByChat[chatId]?.firstIndex(where: { $0.id == id }),
              fromMe == nil || messagesByChat[chatId]?[i].isFromMe == fromMe else { return }
        change(&messagesByChat[chatId]![i])
        refreshPreview(chatId)
        saveHistory()
    }

    func change(_ id: String, in chatId: String, _ edit: (inout ChatMessage) -> Void) { update(id, in: chatId, fromMe: nil, edit) }

    private func remove(_ id: String, in chatId: String, fromMe: Bool?) {
        forget((messagesByChat[chatId] ?? []).filter { $0.id == id && (fromMe == nil || $0.isFromMe == fromMe) })
        messagesByChat[chatId]?.removeAll { $0.id == id && (fromMe == nil || $0.isFromMe == fromMe) }
        refreshPreview(chatId)
        saveHistory()
    }

    func setStatus(_ id: String, _ status: DeliveryStatus) {
        for (chatId, list) in messagesByChat {
            if let i = list.firstIndex(where: { $0.id == id }) {
                messagesByChat[chatId]?[i].status = status
                saveHistory()
                return
            }
        }
    }

    private func markUndelivered(_ id: String) {
        guard messagesByChat.values.contains(where: { $0.contains { $0.id == id && $0.isFromMe && $0.status == .sent } }) else { return }
        setStatus(id, .failed)
    }

    /// Moves outgoing messages forward only: sending, sent, delivered, read.
    func raiseStatus(of ids: [String], to status: DeliveryStatus, in onlyChat: String? = nil) {
        let wanted = Set(ids)
        guard !wanted.isEmpty else { return }
        for (chatId, list) in messagesByChat where onlyChat == nil || onlyChat == chatId {
            for (i, msg) in list.enumerated() where msg.isFromMe && wanted.contains(msg.id) && msg.status.rank < status.rank {
                messagesByChat[chatId]?[i].status = status
            }
        }
        saveHistory()
    }
}
