import AVFoundation
import SwiftUI
import PhotosUI
import QuickLook

struct ChatView: View {
    @EnvironmentObject var mesh: MeshManager
    @Environment(\.dismiss) private var dismiss
    let chatId: String

    @State private var text = ""
    @State private var replyTo: ChatMessage?
    @State private var editing: ChatMessage?
    @State private var forwarding: ChatMessage?
    @State private var deleting: ChatMessage?
    @State private var photo: ChatMessage?
    @State private var movie: ChatMessage?
    @State private var document: URL?
    @State private var picking = false
    @State private var pickingMovie = false
    @State private var pickedMovie: PhotosPickerItem?
    @State private var pickingFile = false
    @State private var shooting = false
    @State private var circling = false
    @State private var stickers = false
    @State private var preparing = false
    @State private var picked: PhotosPickerItem?
    @State private var ttl: TTLOption = .off
    @State private var showPerson = false
    @State private var searching = false
    @State private var query = ""
    @State private var lastTyping = Date.distantPast
    @FocusState private var focused: Bool

    private var saved: Bool { chatId == MeshManager.savedId }
    private var user: String { mesh.peerUsername(chatId) ?? "" }
    private var tone: PersonTone { mesh.tone(user.isEmpty ? chatId : user) }
    private var profile: RemoteUserProfile? { mesh.profiles[user] }
    private var title: String { profile?.display_name ?? mesh.rooms.first { $0.id == chatId }?.title ?? "@\(user)" }
    private var messages: [ChatMessage] {
        let all = mesh.messagesByChat[chatId] ?? []
        let q = query.trimmingCharacters(in: .whitespaces)
        return searching && !q.isEmpty ? all.filter { $0.text.localizedCaseInsensitiveContains(q) } : all
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    let list = messages
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, msg in
                        let previous = i > 0 ? list[i - 1] : nil
                        let newDay = previous.map { !Calendar.current.isDate($0.timestamp, inSameDayAs: msg.timestamp) } ?? true
                        if newDay {
                            Text(When.day(msg.timestamp)).font(.footnote.weight(.medium)).foregroundColor(.quiet).padding(.vertical, 14)
                        }
                        Bubble(
                            msg: msg, tone: tone, isGroup: user.isEmpty && !saved,
                            onReply: { replyTo = msg; editing = nil; focused = true },
                            onEdit: { editing = msg; replyTo = nil; text = msg.text; focused = true },
                            onForward: { forwarding = msg },
                            onDelete: { deleting = msg },
                            onPhoto: { photo = msg },
                            onOpen: { open(msg) },
                            onQuote: { id in withAnimation { proxy.scrollTo(id, anchor: .center) } }
                        )
                        .padding(.top, !newDay && previous?.isFromMe != msg.isFromMe ? 10 : 3)
                        .id(msg.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                if messages.isEmpty {
                    Text(searching ? "Ничего не нашлось" : saved ? "Сохраняй сюда заметки, фото и файлы. Они остаются на этом телефоне" : "Напиши первое сообщение")
                        .multilineTextAlignment(.center).padding(.horizontal, 40)
                        .foregroundColor(.quiet).padding(.top, 180)
                }
                Color.clear.frame(height: 1).id("end")
            }
            .scrollDismissesKeyboard(.interactively)
            .background { Color.paper.overlay(tone.fill.opacity(0.05)).ignoresSafeArea() }
            .safeAreaInset(edge: .top, spacing: 0) { header }
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            .onAppear {
                // Rows get their real height only once drawn, so the first jump can stop short
                for wait in [0, 0.15, 0.4] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { proxy.scrollTo("end", anchor: .bottom) }
                }
            }
            .onChange(of: mesh.messagesByChat[chatId]?.last?.id) { _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: focused) { on in
                guard on else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            mesh.activeChatId = chatId
            mesh.markRead(chatId)
            text = mesh.rooms.first { $0.id == chatId }?.draft ?? ""
            if !user.isEmpty { mesh.withPeer(user, refresh: true) { _ in } }
        }
        .onDisappear {
            if mesh.activeChatId == chatId { mesh.activeChatId = nil }
            if mesh.voiceAndNotify.isRecording { mesh.voiceAndNotify.cancelRecording() }
            if let i = mesh.rooms.firstIndex(where: { $0.id == chatId }), editing == nil {
                mesh.rooms[i].draft = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
                mesh.saveHistory()
            }
        }
        .photosPicker(isPresented: $picking, selection: $picked, matching: .images)
        .onChange(of: picked) { item in
            guard let item = item else { return }
            picked = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else { return }
                await MainActor.run { mesh.sendPhoto(data, in: chatId, ttl: ttl) }
            }
        }
        .photosPicker(isPresented: $pickingMovie, selection: $pickedMovie, matching: .videos)
        .onChange(of: pickedMovie) { item in
            guard let item = item else { return }
            pickedMovie = nil
            preparing = true
            Task { @MainActor in
                if let film = try? await item.loadTransferable(type: PickedMovie.self) { await sendMovie(film.url) } else { mesh.notice = "Не удалось открыть видео" }
                preparing = false
            }
        }
        .sheet(isPresented: $pickingFile) {
            FilePicker { url in
                mesh.notice = mesh.sendFile(url, kind: "file", name: url.lastPathComponent, in: chatId, ttl: ttl, replyTo: replyTo)
                replyTo = nil
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $shooting) {
            CameraPicker { mesh.sendPhoto($0, in: chatId, ttl: ttl) } onMovie: { url in
                preparing = true
                Task { @MainActor in
                    await sendMovie(url)
                    preparing = false
                }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $circling) {
            CircleRecorder(tone: tone) { clip in
                mesh.notice = mesh.sendFile(clip.url, kind: "circle", name: "circle.mp4", in: chatId, ttl: ttl, replyTo: replyTo, preview: clip.preview, size: clip.size, duration: clip.duration)
                replyTo = nil
            }
        }
        .fullScreenCover(item: $movie) { msg in if let url = msg.localFile { MovieViewer(url: url) } }
        .quickLookPreview($document)
        .alert(mesh.notice ?? "", isPresented: Binding(get: { mesh.notice != nil }, set: { if !$0 { mesh.notice = nil } })) { Button("Понятно") {} }
        .sheet(isPresented: $showPerson) {
            PersonView(username: user, onSearch: { showPerson = false; searching = true }) { showPerson = false }
        }
        .sheet(item: $forwarding) { ForwardSheet(msg: $0) }
        .fullScreenCover(item: $photo) { PhotoViewer(data: $0.imageData ?? Data()) }
        .confirmationDialog("Удалить сообщение?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let msg = deleting {
                if msg.isFromMe && !user.isEmpty {
                    Button("Удалить у обоих", role: .destructive) { mesh.delete(msg, forBoth: true) }
                }
                Button("Удалить у меня", role: .destructive) { mesh.delete(msg, forBoth: false) }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button { dismiss() } label: { GlassIcon(system: "chevron.left", tint: tone.text) }.accessibilityLabel("Назад")
                Button { if !user.isEmpty { showPerson = true } } label: {
                    HStack(spacing: 10) {
                        if saved { SavedAvatar(size: 34) } else { Avatar(name: title, tone: tone, photo: profile?.avatarImageData, size: 34) }
                        VStack(alignment: .leading, spacing: 0) {
                            Text(title).font(.system(size: 16, weight: .semibold)).foregroundColor(.ink).lineLimit(1)
                            Text(mesh.typingUntil[user] != nil ? "печатает…" : saved ? "видишь только ты" : profile?.statusText ?? "")
                                .font(.system(size: 12)).foregroundColor(mesh.typingUntil[user] != nil ? tone.text : .quiet).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 5).padding(.trailing, 14)
                    .frame(height: 44)
                    .contentShape(Capsule())
                    .glass(Capsule(), tint: tone.text)
                }
                Button { withAnimation(.snappy) { searching.toggle(); query = "" } } label: {
                    GlassIcon(system: searching ? "xmark" : "magnifyingglass", tint: tone.text)
                }
                .accessibilityLabel(searching ? "Закрыть поиск" : "Поиск в чате")
            }
            .buttonStyle(.plain)
            if searching {
                TextField("Искать в чате", text: $query)
                    .foregroundColor(.ink).padding(.horizontal, 16).frame(height: 44).glass(Capsule())
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    // MARK: Composer

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var composer: some View {
        VStack(spacing: 6) {
            if let msg = editing ?? replyTo {
                HStack(spacing: 10) {
                    Image(systemName: editing != nil ? "pencil" : "arrowshape.turn.up.left").foregroundColor(tone.text)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(editing != nil ? "Изменение" : msg.isFromMe ? "Ответ себе" : "Ответ: \(title)").font(.footnote.weight(.semibold)).foregroundColor(tone.text)
                        Text(msg.text).font(.footnote).foregroundColor(.quiet).lineLimit(1)
                    }
                    Spacer()
                    Button {
                        if editing != nil { text = "" }
                        editing = nil
                        replyTo = nil
                    } label: { Image(systemName: "xmark").foregroundColor(.quiet).frame(width: 36, height: 36) }
                        .accessibilityLabel("Отмена")
                }
                .padding(.leading, 16).padding(.trailing, 6).frame(height: 48)
                .glass(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            if preparing {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Готовим видео…").font(.footnote).foregroundColor(.ink) }
                    .padding(.horizontal, 16).frame(height: 36).glass(Capsule())
            }
            HStack(alignment: .bottom, spacing: 8) {
                if !mesh.voiceAndNotify.isRecording {
                    Menu {
                        Button { picking = true } label: { Label("Фото", systemImage: "photo") }
                        Button { pickingMovie = true } label: { Label("Видео", systemImage: "video") }.disabled(preparing)
                        Button { pickingFile = true } label: { Label("Файл", systemImage: "doc") }
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            Button { shoot { shooting = true } } label: { Label("Снять", systemImage: "camera") }.disabled(preparing)
                        }
                        Picker(selection: $ttl) {
                            ForEach(TTLOption.allCases) { Text($0.label).tag($0) }
                        } label: { Label("Самоуничтожение", systemImage: "timer") }
                            .pickerStyle(.menu)
                    } label: { GlassIcon(system: ttl == .off ? "plus" : "timer", tint: tone.text) }
                        .accessibilityLabel("Прикрепить")
                    HStack(alignment: .bottom, spacing: 0) {
                        TextField(ttl == .off ? (saved ? "Заметка" : "Сообщение") : "Исчезнет через \(ttl.label)", text: $text, axis: .vertical)
                            .lineLimit(1...6)
                            .foregroundColor(.ink)
                            .focused($focused)
                            .padding(.leading, 16).padding(.vertical, 11)
                        if !canSend && editing == nil {
                            fieldButton(stickers ? "keyboard" : "face.smiling", "Стикеры") {
                                withAnimation(.snappy) { stickers.toggle() }
                                focused = !stickers
                            }
                            fieldButton("circle.dashed", "Записать кружок") {
                                stickers = false
                                focused = false
                                mesh.voiceAndNotify.stopPlaying()
                                circling = true
                            }
                        }
                    }
                        .padding(.trailing, canSend ? 16 : 4)
                        .frame(minHeight: 44)
                        .glass(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .onChange(of: text) { _ in typing() }
                }
                if canSend && !mesh.voiceAndNotify.isRecording {
                    Button(action: send) { SendIcon(tone: tone, system: editing != nil ? "checkmark" : "arrow.up") }
                        .buttonStyle(.plain).accessibilityLabel(editing != nil ? "Сохранить" : "Отправить")
                } else {
                    VoiceRecorder(voice: mesh.voiceAndNotify, tone: tone) { clip in
                        mesh.sendVoice(clip, in: chatId, ttl: ttl, replyTo: replyTo)
                        replyTo = nil
                    }
                }
            }
            if stickers && !canSend {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 6) {
                    ForEach(Sticker.all.indices, id: \.self) { index in
                        Button {
                            mesh.sendSticker(index, in: chatId, ttl: ttl, replyTo: replyTo)
                            replyTo = nil
                            withAnimation(.snappy) { stickers = false }
                        } label: { StickerView(index: index).frame(maxWidth: 96) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(14)
                .glass(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onChange(of: focused) { if $0 { stickers = false } }
    }

    private func fieldButton(_ icon: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: icon).font(.system(size: 19)).foregroundColor(.quiet).frame(width: 40, height: 44).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }

    /// Without the permission the system camera is just a black screen
    private func shoot(_ run: @escaping () -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async { if ok { run() } else { mesh.notice = "Разреши Pulse доступ к камере в настройках iPhone" } }
        }
    }

    @MainActor private func sendMovie(_ url: URL) async {
        let clip = await VideoMaker.compress(url)
        try? FileManager.default.removeItem(at: url)
        guard let clip = clip else { return mesh.notice = "Не удалось подготовить видео" }
        mesh.notice = mesh.sendFile(clip.url, kind: "video", name: "video.mp4", in: chatId, ttl: ttl, replyTo: replyTo, preview: clip.preview, size: clip.size, duration: clip.duration)
        replyTo = nil
    }

    private func open(_ msg: ChatMessage) {
        guard let url = msg.localFile else { return mesh.download(msg) }
        focused = false
        if msg.kind == "video" { movie = msg } else { document = url }
    }

    private func typing() {
        guard focused, canSend, !user.isEmpty, Date().timeIntervalSince(lastTyping) > 3 else { return }
        lastTyping = Date()
        mesh.onlineRelay.sendTyping(to: user)
    }

    private func send() {
        if let msg = editing {
            mesh.edit(msg, to: text)
            editing = nil
        } else {
            mesh.sendText(text, in: chatId, ttl: ttl, replyTo: replyTo)
            replyTo = nil
        }
        text = ""
        if mesh.hapticsEnabled { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
    }
}

private struct SendIcon: View {
    let tone: PersonTone
    let system: String
    var body: some View {
        Image(systemName: system).font(.system(size: 18, weight: .semibold)).foregroundColor(.white)
            .frame(width: 44, height: 44).background(tone.fill, in: Circle())
    }
}

/// Hold to record, slide left to cancel, slide up to lock.
private struct VoiceRecorder: View {
    @ObservedObject var voice: VoiceAndNotifyManager
    let tone: PersonTone
    let onClip: (VoiceClip) -> Void
    @State private var drag: CGSize = .zero
    @State private var locked = false
    @State private var pressed = false
    @State private var started = Date()
    @State private var hint = false

    var body: some View {
        HStack(spacing: 8) {
            if voice.isRecording {
                if locked {
                    Button(action: cancel) { GlassIcon(system: "trash", tint: .danger) }.buttonStyle(.plain).accessibilityLabel("Удалить запись")
                }
                HStack(spacing: 10) {
                    Circle().fill(Color.danger).frame(width: 9, height: 9)
                    Text(String(format: "%d:%02d", voice.recordingSeconds / 60, voice.recordingSeconds % 60)).monospacedDigit().foregroundColor(.ink)
                    Spacer()
                    if !locked {
                        Text("Влево: отмена, вверх: закрепить").font(.footnote).foregroundColor(.quiet).lineLimit(1).minimumScaleFactor(0.7)
                            .offset(x: min(0, drag.width * 0.4))
                    }
                }
                .padding(.horizontal, 16).frame(height: 44).glass(Capsule())
            }
            if locked {
                Button(action: finish) { SendIcon(tone: tone, system: "arrow.up") }.buttonStyle(.plain).accessibilityLabel("Отправить запись")
            } else {
                SendIcon(tone: tone, system: "mic")
                    .scaleEffect(voice.isRecording ? 1.2 : 1)
                    .animation(.snappy, value: voice.isRecording)
                    .gesture(hold)
                    .accessibilityLabel("Голосовое сообщение")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { voice.startRecording(); locked = true }
            }
        }
        .overlay(alignment: .topTrailing) {
            if hint {
                Text("Удерживай, чтобы записать").font(.footnote).foregroundColor(.ink).fixedSize()
                    .padding(.horizontal, 14).frame(height: 36).glass(Capsule()).offset(y: -46)
            }
        }
        .onChange(of: voice.isRecording) { if !$0 { locked = false; drag = .zero } }
    }

    private var hold: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !pressed {
                    pressed = true
                    started = Date()
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    voice.startRecording()
                }
                guard voice.isRecording, !locked else { return }
                drag = value.translation
                if drag.height < -60 { UIImpactFeedbackGenerator(style: .heavy).impactOccurred(); locked = true; pressed = false }
                else if drag.width < -90 { cancel() }
            }
            .onEnded { _ in
                defer { pressed = false }
                guard !locked, pressed else { return }
                if Date().timeIntervalSince(started) < 0.35 {
                    // isRecording is set a moment later, so cancel after it
                    DispatchQueue.main.async { cancel() }
                    withAnimation { hint = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { withAnimation { hint = false } }
                } else if voice.isRecording { finish() }
            }
    }

    private func cancel() { voice.cancelRecording(); locked = false; drag = .zero }
    private func finish() { voice.stopRecording(onFinished: onClip); locked = false; drag = .zero }
}

// MARK: - Bubble

struct Bubble: View {
    @EnvironmentObject var mesh: MeshManager
    let msg: ChatMessage
    let tone: PersonTone
    let isGroup: Bool
    let onReply: () -> Void
    let onEdit: () -> Void
    let onForward: () -> Void
    let onDelete: () -> Void
    let onPhoto: () -> Void
    let onOpen: () -> Void
    let onQuote: (String) -> Void
    @State private var pull: CGFloat = 0

    private var main: Color { msg.isFromMe ? .white : .ink }
    private var soft: Color { msg.isFromMe && !bare ? .white.opacity(0.85) : .quiet }
    private var online: Bool { mesh.isRich(msg.chatId) }
    private var saved: Bool { msg.chatId == MeshManager.savedId }
    private var bare: Bool { msg.kind == "sticker" || msg.kind == "circle" }

    var body: some View {
        HStack(spacing: 0) {
            if msg.isFromMe { Spacer(minLength: 56) }
            VStack(alignment: msg.isFromMe ? .trailing : .leading, spacing: 4) {
                content
                    .padding(.horizontal, bare ? 2 : 13).padding(.vertical, bare ? 2 : 9)
                    .background(bare ? Color.clear : msg.isFromMe ? tone.fill : Color.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .contextMenu { menu }
                if let reactions = msg.reactions {
                    HStack(spacing: 4) {
                        ForEach(reactions.sorted { $0.key < $1.key }, id: \.key) { who, emoji in
                            Button { if who == "me" { mesh.react(emoji, to: msg) } } label: {
                                Text(emoji).font(.system(size: 15)).padding(.horizontal, 8).frame(height: 28).background(tone.wash, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if msg.status == .failed {
                    Button { mesh.retry(msg) } label: {
                        Text("Не доставлено. Повторить").font(.footnote.weight(.medium)).foregroundColor(.danger).frame(minHeight: 32)
                    }
                    .buttonStyle(.plain)
                }
            }
            if msg.status == .failed {
                Button { mesh.retry(msg) } label: {
                    Image(systemName: "exclamationmark.circle.fill").font(.system(size: 22))
                        .symbolRenderingMode(.palette).foregroundStyle(Color.white, Color(UIColor(hex: 0xD93A32)))
                        .frame(width: 36, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Не доставлено. Отправить ещё раз")
            }
            if !msg.isFromMe { Spacer(minLength: 56) }
        }
        .offset(x: pull)
        .background(alignment: .trailing) {
            Image(systemName: "arrowshape.turn.up.left.fill").foregroundColor(tone.text).opacity(Double(min(1, -pull / 50)))
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { v in
                    if online, v.translation.width < 0, abs(v.translation.width) > abs(v.translation.height) * 1.6 { pull = max(-64, v.translation.width + 24) }
                }
                .onEnded { _ in
                    if pull < -44 { UIImpactFeedbackGenerator(style: .light).impactOccurred(); onReply() }
                    withAnimation(.snappy) { pull = 0 }
                }
        )
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isGroup && !msg.isFromMe {
                Text(msg.senderName).font(.footnote.weight(.semibold)).foregroundColor(PersonTone(username: msg.senderName).text)
            }
            if let author = msg.forwardedFrom {
                Label("Переслано: \(author)", systemImage: "arrowshape.turn.up.right").font(.footnote).foregroundColor(soft)
            }
            if let quote = msg.replyText {
                Button { msg.replyToId.map(onQuote) } label: {
                    Text(quote).font(.footnote).foregroundColor(soft).lineLimit(2)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background((msg.isFromMe ? Color.white : tone.fill).opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            if let data = msg.imageData, let image = AvatarCache.image(data) {
                Button(action: onPhoto) {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: 236, height: min(300, max(120, 236 * image.size.height / max(1, image.size.width))))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain).padding(.horizontal, -7).padding(.top, -3).accessibilityLabel("Открыть фото")
                footer.frame(maxWidth: .infinity, alignment: .trailing).frame(width: 222)
            } else if let audio = msg.audioData {
                voice(audio)
            } else if msg.kind == "sticker" {
                StickerView(index: msg.sticker ?? -1).frame(width: 132, height: 132)
                footer.frame(width: 132, alignment: .trailing)
            } else if msg.kind == "circle" {
                CircleMessage(msg: msg)
                HStack {
                    Text(msg.lost == true ? "Больше не хранится" : length).font(.system(size: 12)).foregroundColor(.quiet)
                    Spacer()
                    footer
                }
                .frame(width: 200)
            } else if msg.kind == "video" {
                Button(action: onOpen) {
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.25)
                        if let data = msg.preview, let image = AvatarCache.image(data) {
                            Image(uiImage: image).resizable().scaledToFill().frame(width: 236, height: videoHeight).clipped()
                        }
                        TransferMark(part: mesh.transfers[msg.id], icon: here ? "play.fill" : msg.lost == true ? "xmark" : "arrow.down")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        Text(transferText ?? (here ? length : msg.file?.sizeText ?? "")).font(.system(size: 12, weight: .medium)).foregroundColor(.white)
                            .padding(.horizontal, 8).frame(height: 24).background(.black.opacity(0.45), in: Capsule()).padding(8)
                    }
                    .frame(width: 236, height: videoHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.horizontal, -7).padding(.top, -3)
                .accessibilityLabel(here ? "Открыть видео, \(length)" : "Скачать видео")
                footer.frame(width: 222, alignment: .trailing)
            } else if msg.kind == "file" {
                Button(action: onOpen) {
                    HStack(spacing: 12) {
                        Image(systemName: here || msg.lost == true || mesh.transfers[msg.id] != nil ? "doc.fill" : "arrow.down").font(.system(size: 17))
                            .foregroundColor(msg.isFromMe ? tone.fill : .white).frame(width: 42, height: 42)
                            .background(msg.isFromMe ? Color.white : tone.fill, in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(msg.text).font(.system(size: 16, weight: .medium)).foregroundColor(main).lineLimit(2).truncationMode(.middle)
                            Text(transferText ?? msg.file?.sizeText ?? "").font(.system(size: 13)).monospacedDigit().foregroundColor(soft)
                        }
                    }
                    .frame(minWidth: 190, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                footer.frame(maxWidth: .infinity, alignment: .trailing).frame(maxWidth: 230)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .lastTextBaseline, spacing: 10) { Text(msg.text).lineLimit(1); footer }
                    VStack(alignment: .trailing, spacing: 2) { Text(msg.text).frame(maxWidth: .infinity, alignment: .leading); footer }
                }
                .font(.system(size: 16)).foregroundColor(main)
            }
        }
    }

    private var here: Bool { msg.localFile != nil }
    private var length: String { String(format: "%d:%02d", Int((msg.duration ?? 0).rounded()) / 60, Int((msg.duration ?? 0).rounded()) % 60) }
    private var videoHeight: CGFloat {
        guard let w = msg.file?.w, let h = msg.file?.h, w > 0, h > 0 else { return 236 }
        return min(300, max(120, 236 * CGFloat(h) / CGFloat(w)))
    }
    private var transferText: String? {
        if msg.lost == true { return "Больше не хранится" }
        return mesh.transfers[msg.id].map { "\(msg.isFromMe && msg.ready != true ? "Отправляем" : "Скачиваем"), \(Int($0 * 100))%" }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            if msg.ttlSeconds > 0 { Image(systemName: "timer") }
            if msg.edited == true { Text("изменено") }
            Text(When.time(msg.timestamp))
            if msg.isFromMe && !saved && msg.status != .failed { StatusMark(status: msg.status, color: soft) }
        }
        .font(.system(size: 12)).foregroundColor(soft).fixedSize()
    }

    private func voice(_ audio: Data) -> some View {
        let playing = mesh.voiceAndNotify.playingMessageId == msg.id
        let bars = msg.waveform.flatMap { $0.isEmpty ? nil : $0 } ?? Array(repeating: 12, count: 32)
        let seconds = Int((msg.duration ?? VoiceLength.of(audio, id: msg.id)).rounded())
        return Button { mesh.voiceAndNotify.playAudio(audio, messageId: msg.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 16))
                    .foregroundColor(msg.isFromMe ? tone.fill : .white).frame(width: 40, height: 40)
                    .background(msg.isFromMe ? Color.white : tone.fill, in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 2.5) {
                        ForEach(Array(bars.prefix(32).enumerated()), id: \.offset) { _, level in
                            Capsule().fill(main.opacity(playing ? 1 : 0.6)).frame(width: 2.5, height: 4 + 20 * CGFloat(max(0, min(100, level))) / 100)
                        }
                    }
                    .frame(height: 24)
                    HStack {
                        Text(String(format: "%d:%02d", seconds / 60, seconds % 60)).font(.system(size: 12)).foregroundColor(soft)
                        Spacer()
                        footer
                    }
                }
                .frame(width: 158)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playing ? "Остановить голосовое" : "Слушать голосовое, \(seconds) секунд")
    }

    @ViewBuilder private var menu: some View {
        if online {
            Menu {
                ForEach(["❤️", "👍", "😂", "😮", "😢", "🔥"], id: \.self) { emoji in Button(emoji) { mesh.react(emoji, to: msg) } }
            } label: { Label("Реакция", systemImage: "face.smiling") }
            Button(action: onReply) { Label("Ответить", systemImage: "arrowshape.turn.up.left") }
        }
        if msg.isText {
            Button { UIPasteboard.general.string = msg.text } label: { Label("Скопировать", systemImage: "doc.on.doc") }
            if online && msg.isFromMe && msg.status.rank >= DeliveryStatus.sent.rank { Button(action: onEdit) { Label("Изменить", systemImage: "pencil") } }
        }
        if let url = msg.localFile { ShareLink(item: url) { Label("Поделиться", systemImage: "square.and.arrow.up") } }
        if online && msg.ttlSeconds == 0 && (msg.file == nil || here) { Button(action: onForward) { Label("Переслать", systemImage: "arrowshape.turn.up.right") } }
        Button(role: .destructive, action: onDelete) { Label("Удалить", systemImage: "trash") }
    }
}

struct ForwardSheet: View {
    @EnvironmentObject var mesh: MeshManager
    @Environment(\.dismiss) private var dismiss
    let msg: ChatMessage

    var body: some View {
        NavigationStack {
            List(mesh.rooms.filter { mesh.isRich($0.id) }) { room in
                let user = mesh.peerUsername(room.id) ?? ""
                Button {
                    mesh.forward(msg, to: room.id)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        if room.id == MeshManager.savedId { SavedAvatar(size: 40) } else {
                            Avatar(name: mesh.profiles[user]?.display_name ?? room.title, tone: mesh.tone(user), photo: mesh.profiles[user]?.avatarImageData, size: 40)
                        }
                        Text(mesh.profiles[user]?.display_name ?? room.title).foregroundColor(.ink)
                    }
                }
                .listRowBackground(Color.card)
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Кому переслать")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } } }
        }
    }
}

struct PhotoViewer: View {
    @Environment(\.dismiss) private var dismiss
    let data: Data
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var shift: CGSize = .zero
    @State private var baseShift: CGSize = .zero

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            if let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scaleEffect(zoom).offset(shift)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { zoom = min(5, max(1, baseZoom * $0)) }
                            .onEnded { _ in baseZoom = zoom; if zoom == 1 { reset() } }
                            .simultaneously(with: DragGesture()
                                .onChanged { v in shift = CGSize(width: zoom > 1 ? baseShift.width + v.translation.width : 0, height: baseShift.height + v.translation.height) }
                                .onEnded { v in
                                    if zoom > 1 { baseShift = shift } else if abs(v.translation.height) > 120 { dismiss() } else { reset() }
                                })
                    )
                    .onTapGesture(count: 2) { if zoom > 1 { reset() } else { withAnimation(.snappy) { zoom = 2.5; baseZoom = 2.5 } } }
                    .accessibilityLabel("Фото")
                HStack {
                    Button { dismiss() } label: { GlassIcon(system: "xmark") }.accessibilityLabel("Закрыть")
                    Spacer()
                    ShareLink(item: Image(uiImage: image), preview: SharePreview("Фото", image: Image(uiImage: image))) { GlassIcon(system: "square.and.arrow.up") }
                        .accessibilityLabel("Поделиться")
                }
                .buttonStyle(.plain).padding(.horizontal, 14).environment(\.colorScheme, .dark)
            }
        }
    }

    private func reset() { withAnimation(.snappy) { zoom = 1; baseZoom = 1; shift = .zero; baseShift = .zero } }
}
