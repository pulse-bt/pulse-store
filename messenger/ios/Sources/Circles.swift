import AVFoundation
import AVKit
import SwiftUI

// MARK: - Recording

/// Records short pieces: changing the camera starts a new one, and VideoMaker.circle joins them.
final class CircleCamera: NSObject, ObservableObject, AVCaptureFileOutputRecordingDelegate {
    static let limit = 60.0
    enum Problem { case camera, microphone, failed }

    let session = AVCaptureSession()
    @Published var seconds = 0.0
    @Published var recording = false
    @Published var full = false
    @Published var problem: Problem?

    private enum After { case turn, finish, cancel }
    private let queue = DispatchQueue(label: "pulse.circle")
    private let output = AVCaptureMovieFileOutput()
    private var input: AVCaptureDeviceInput?
    private var front = true
    private var after = After.finish
    private var parts: [URL] = []
    private var before = 0.0
    private var closed = false
    private var timer: Timer?
    private var onDone: (([URL]) -> Void)?

    func start() {
        Task { @MainActor in
            guard await AVCaptureDevice.requestAccess(for: .video) else { return problem = .camera }
            guard await AVCaptureDevice.requestAccess(for: .audio) else { return problem = .microphone }
            queue.async { self.configure() }
        }
    }

    private func configure() {
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker, .allowBluetooth])
        session.beginConfiguration()
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        if let mic = AVCaptureDevice.default(for: .audio), let sound = try? AVCaptureDeviceInput(device: mic), session.canAddInput(sound) { session.addInput(sound) }
        if session.canAddOutput(output) { session.addOutput(output) }
        let ready = useCamera()
        session.commitConfiguration()
        guard ready else { return DispatchQueue.main.async { self.problem = .failed } }
        session.startRunning()
        record()
    }

    private func useCamera() -> Bool {
        let old = input
        if let old = old { session.removeInput(old) }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: front ? .front : .back),
              let next = try? AVCaptureDeviceInput(device: device), session.canAddInput(next) else {
            if let old = old, session.canAddInput(old) { session.addInput(old) }
            return false
        }
        session.addInput(next)
        input = next
        if let link = output.connection(with: .video), link.isVideoOrientationSupported { link.videoOrientation = .portrait }
        return true
    }

    private func record() {
        guard output.connection(with: .video) != nil else { return DispatchQueue.main.async { self.problem = .failed } }
        output.startRecording(to: VideoMaker.temporary("mov"), recordingDelegate: self)
    }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async {
            self.recording = true
            self.timer?.invalidate()
            self.timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.seconds = min(Self.limit, self.before + max(0, self.output.recordedDuration.seconds))
                if self.seconds >= Self.limit { // stop here, the circle can still be sent
                    self.full = true
                    self.stop(.finish)
                }
            }
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo fileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        DispatchQueue.main.async {
            self.timer?.invalidate()
            self.parts.append(fileURL)
            self.before = self.seconds
            switch self.after {
            case .turn:
                self.queue.async {
                    self.front.toggle()
                    self.session.beginConfiguration()
                    if !self.useCamera() { self.front.toggle() }
                    self.session.commitConfiguration()
                    self.record()
                }
            case .finish:
                self.close()
                self.closed = true
                if let done = self.onDone {
                    self.onDone = nil
                    done(self.parts)
                }
            case .cancel:
                self.close()
                self.dropParts()
            }
        }
    }

    private func stop(_ next: After) {
        timer?.invalidate()
        timer = nil
        recording = false
        after = next
        queue.async { if self.output.isRecording { self.output.stopRecording() } }
    }

    func turn() { if recording { stop(.turn) } }

    func finish(_ done: @escaping ([URL]) -> Void) {
        onDone = done
        if recording { stop(.finish) } else if closed {
            onDone = nil
            done(parts)
        }
    }

    func cancel() {
        onDone = nil
        if recording { stop(.cancel) } else {
            after = .cancel
            close()
            dropParts()
        }
    }

    func dropParts() {
        parts.forEach { try? FileManager.default.removeItem(at: $0) }
        parts = []
    }

    private func close() {
        queue.async {
            self.session.stopRunning()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    final class Screen: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
    func makeUIView(context: Context) -> Screen {
        let view = Screen()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = session
        return view
    }
    func updateUIView(_ view: Screen, context: Context) {}
}

struct CircleRecorder: View {
    let tone: PersonTone
    let onClip: (VideoMaker.Clip) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = CircleCamera()
    @State private var making = false
    @State private var failed = false

    private var clock: String { String(format: "%d:%02d", Int(camera.seconds) / 60, Int(camera.seconds) % 60) }

    var body: some View {
        VStack(spacing: 26) {
            Spacer()
            ZStack {
                Circle().fill(Color.card)
                CameraPreview(session: camera.session).clipShape(Circle())
                Circle().trim(from: 0, to: camera.seconds / CircleCamera.limit)
                    .stroke(tone.fill, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90)).padding(-8)
            }
            .frame(width: 290, height: 290)
            .accessibilityLabel("Камера")
            if let text = message {
                Text(text).foregroundColor(.ink).multilineTextAlignment(.center)
                if camera.problem == .camera || camera.problem == .microphone {
                    Button("Открыть настройки") { URL(string: UIApplication.openSettingsURLString).map { UIApplication.shared.open($0) } }.foregroundColor(.brand)
                }
            } else {
                Text(making ? "Готовим…" : clock).font(.title3.weight(.medium)).monospacedDigit().foregroundColor(.ink)
            }
            Spacer()
            HStack(alignment: .top) {
                action("Отмена", "xmark", false) { close() }
                if camera.problem == nil {
                    action("Сменить", "arrow.triangle.2.circlepath.camera", false) { camera.turn() }.disabled(!camera.recording || making)
                    action("Отправить", "arrow.up", true, send).disabled(making || (!camera.recording && !camera.full))
                }
            }
        }
        .buttonStyle(.plain)
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Color.paper.ignoresSafeArea())
        .onAppear { camera.start() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in if !making { close() } }
        .interactiveDismissDisabled()
    }

    private var message: String? {
        if failed { return "Не получилось записать кружок" }
        switch camera.problem {
        case .camera: return "Разреши Pulse доступ к камере"
        case .microphone: return "Разреши Pulse доступ к микрофону"
        case .failed: return "Камера сейчас недоступна"
        case nil: return nil
        }
    }

    private func close() {
        camera.cancel()
        dismiss()
    }

    private func send() {
        guard camera.seconds >= 0.5 else { return close() }
        making = true
        camera.finish { parts in
            Task { @MainActor in
                let clip = await VideoMaker.circle(parts)
                camera.dropParts()
                making = false
                guard let clip = clip else { return failed = true }
                onClip(clip)
                dismiss()
            }
        }
    }

    private func action(_ title: String, _ icon: String, _ main: Bool, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 22, weight: .medium)).foregroundColor(main ? .white : .ink)
                    .frame(width: 64, height: 64).background(main ? tone.fill : Color.card, in: Circle())
                Text(title).font(.footnote).foregroundColor(.quiet)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Watching

private struct FilmView: UIViewRepresentable {
    let player: AVPlayer
    final class Screen: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var film: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> Screen {
        let view = Screen()
        view.film.videoGravity = .resizeAspectFill
        view.film.player = player
        return view
    }
    func updateUIView(_ view: Screen, context: Context) { view.film.player = player }
}

struct TransferMark: View {
    let part: Double?
    let icon: String
    var body: some View {
        ZStack {
            Circle().fill(.black.opacity(0.45))
            if let part = part {
                Circle().trim(from: 0, to: max(0.03, part)).stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90)).padding(3)
                Text("\(Int(part * 100))%").font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundColor(.white)
            } else {
                Image(systemName: icon).font(.system(size: 19, weight: .semibold)).foregroundColor(.white)
            }
        }
        .frame(width: 52, height: 52)
    }
}

struct CircleMessage: View {
    @EnvironmentObject var mesh: MeshManager
    let msg: ChatMessage
    @State private var player: AVPlayer?

    var body: some View {
        let local = msg.localFile
        Button(action: tap) {
            ZStack {
                Circle().fill(Color.card)
                if let data = msg.preview, let image = AvatarCache.image(data) { Image(uiImage: image).resizable().scaledToFill() }
                if let player = player { FilmView(player: player) }
                if player == nil { TransferMark(part: mesh.transfers[msg.id], icon: local != nil ? "play.fill" : msg.lost == true ? "xmark" : "arrow.down") }
            }
            .frame(width: 210, height: 210).clipShape(Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(msg.lost == true ? "Кружок больше не хранится" : player == nil ? "Смотреть кружок" : "Остановить кружок")
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
            if let item = player?.currentItem, note.object as? AVPlayerItem === item { player = nil }
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }

    private func tap() {
        if let playing = player {
            playing.pause()
            player = nil
        } else if let url = msg.localFile {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            let next = AVPlayer(url: url)
            player = next
            next.play()
        } else {
            mesh.download(msg)
        }
    }
}

struct MovieViewer: View {
    @Environment(\.dismiss) private var dismiss
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button { dismiss() } label: { GlassIcon(system: "xmark") }.accessibilityLabel("Закрыть")
                Spacer()
                ShareLink(item: url) { GlassIcon(system: "square.and.arrow.up") }.accessibilityLabel("Поделиться")
            }
            .buttonStyle(.plain).padding(.horizontal, 14)
            VideoPlayer(player: player)
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .onAppear {
            guard player == nil else { return }
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            player = AVPlayer(url: url)
            player?.play()
        }
        .onDisappear { player?.pause() }
    }
}
