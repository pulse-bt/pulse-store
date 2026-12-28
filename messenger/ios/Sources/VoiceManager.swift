import Foundation
import AVFoundation
import UserNotifications

struct VoiceClip {
    let data: Data
    let duration: Double
    let waveform: [Int]
}

final class VoiceAndNotifyManager: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var isRecording = false
    @Published var recordingSeconds: Int = 0
    @Published var playingMessageId: String?

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var currentRecordingURL: URL?
    private var recTimer: Timer?
    private var levels: [Float] = []

    override init() {
        super.init()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func sendLocalNotification(title: String, body: String, sound: Bool = true) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = sound ? .default : nil
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func startRecording() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice_\(UUID().uuidString).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 16000,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
            ]
            recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder?.isMeteringEnabled = true
            recorder?.record()
            levels = []
            currentRecordingURL = url
            DispatchQueue.main.async {
                self.isRecording = true
                self.recordingSeconds = 0
                self.recTimer?.invalidate()
                self.recTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                    guard let self = self, let rec = self.recorder else { return }
                    rec.updateMeters()
                    self.levels.append(rec.averagePower(forChannel: 0))
                    let seconds = Int(rec.currentTime)
                    if seconds != self.recordingSeconds { self.recordingSeconds = seconds }
                    if seconds >= 1800 { // 30 minutes: stop listening, the clip can still be sent
                        self.recTimer?.invalidate()
                        rec.pause()
                    }
                }
            }
        } catch {
            isRecording = false
        }
    }

    func cancelRecording() {
        recTimer?.invalidate()
        recTimer = nil
        recorder?.stop()
        isRecording = false
        recordingSeconds = 0
        if let url = currentRecordingURL {
            try? FileManager.default.removeItem(at: url)
        }
        currentRecordingURL = nil
    }

    func stopRecording(onFinished: @escaping (VoiceClip) -> Void) {
        recTimer?.invalidate()
        recTimer = nil
        let duration = recorder?.currentTime ?? 0
        recorder?.stop()
        isRecording = false
        recordingSeconds = 0
        guard let url = currentRecordingURL else { return }
        currentRecordingURL = nil
        if let data = try? Data(contentsOf: url), duration > 0 {
            onFinished(VoiceClip(data: data, duration: duration, waveform: Self.waveform(levels)))
        }
        try? FileManager.default.removeItem(at: url)
    }

    /// 32 bars from the measured loudness, 0...100
    private static func waveform(_ levels: [Float]) -> [Int] {
        guard !levels.isEmpty else { return [] }
        return (0..<32).map { bar in
            let from = bar * levels.count / 32
            let to = max(from + 1, (bar + 1) * levels.count / 32)
            let peak = levels[from..<min(to, levels.count)].max() ?? -50
            return Int(max(0, min(1, (peak + 50) / 45)) * 100)
        }
    }

    func stopPlaying() {
        player?.stop()
        playingMessageId = nil
    }

    func playAudio(_ data: Data, messageId: String) {
        if playingMessageId == messageId {
            player?.stop()
            playingMessageId = nil
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            player = try AVAudioPlayer(data: data)
            player?.delegate = self
            player?.play()
            playingMessageId = messageId
        } catch {
            playingMessageId = nil
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            self.playingMessageId = nil
        }
    }
}
