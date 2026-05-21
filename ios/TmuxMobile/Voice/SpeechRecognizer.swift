import Foundation
import Speech
import AVFoundation
import Observation

/// Async-friendly wrapper around `SFSpeechRecognizer` for hold-to-talk dictation.
///
/// Lifecycle:
///   - `start(locale:)` requests permissions, configures the audio session, and
///     opens a streaming recognition request. Live partial transcripts are
///     published to `transcript`.
///   - `stop()` ends audio capture and finalises the transcript.
///
/// Errors during recording are surfaced on `errorMessage` and clear the recording flag.
@MainActor
@Observable
final class SpeechRecognizer {
    /// Latest partial / final transcript text.
    var transcript: String = ""
    /// True while audio is being captured.
    private(set) var isRecording: Bool = false
    /// Human-readable error message, if any.
    var errorMessage: String?
    /// Peak audio amplitude (0…1) of the latest captured buffer. Used by
    /// VoicePushToTalkOverlay (§ 9) to draw the waveform.
    private(set) var audioLevel: Float = 0

    private var recognizer: SFSpeechRecognizer?
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    /// Request permissions up front. Safe to call repeatedly.
    func requestAuthorization() async -> Bool {
        let speech = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        guard speech == .authorized else { return false }
        return await requestMicrophoneAuthorization()
    }

    private func requestMicrophoneAuthorization() async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            AVAudioApplication.requestRecordPermission { granted in
                cont.resume(returning: granted)
            }
        }
    }

    /// Begin streaming recognition. Updates `transcript` as partials arrive.
    func start(locale: String) async {
        guard !isRecording else { return }
        errorMessage = nil
        transcript = ""

        let authorized = await requestAuthorization()
        guard authorized else {
            errorMessage = "Microphone or Speech access denied. Enable in Settings."
            return
        }

        let recognizerLocale = Locale(identifier: locale)
        guard let recognizer = SFSpeechRecognizer(locale: recognizerLocale), recognizer.isAvailable else {
            errorMessage = "Speech recognizer for \(locale) is not available."
            return
        }
        self.recognizer = recognizer

        do {
            try configureAudioSession()
        } catch {
            errorMessage = "Audio session error: \(error.localizedDescription)"
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if #available(iOS 16.0, *) {
            request.addsPunctuation = true
        }
        self.request = request

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] buffer, _ in
            self?.request?.append(buffer)
            // Update audioLevel for the voice overlay's waveform (§ 9).
            let level = Self.peakLevel(of: buffer)
            Task { @MainActor [weak self] in
                self?.audioLevel = level
            }
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            errorMessage = "Audio engine error: \(error.localizedDescription)"
            cleanup()
            return
        }

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            Task { @MainActor in
                if let result {
                    self.transcript = result.bestTranscription.formattedString
                }
                if error != nil {
                    // End the session cleanly; many errors here are just "no speech detected".
                    self.cleanup()
                }
            }
        }

        isRecording = true
    }

    /// Stop streaming recognition. The final transcript remains in `transcript`.
    func stop() {
        guard isRecording else { return }
        request?.endAudio()
        cleanup()
        audioLevel = 0
    }

    /// Cancel without keeping the transcript.
    func cancel() {
        transcript = ""
        guard isRecording else { return }
        request?.endAudio()
        cleanup()
        audioLevel = 0
    }

    private func cleanup() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        task?.cancel()
        task = nil
        request = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private static func peakLevel(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frames = Int(buffer.frameLength)
        var peak: Float = 0
        for i in 0..<frames {
            peak = max(peak, abs(channelData[i]))
        }
        return min(1, peak)
    }

    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
    }
}
