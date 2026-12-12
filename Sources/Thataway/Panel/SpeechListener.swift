import AVFoundation
import Speech

enum SpeechFailure: LocalizedError {
    case speechNotAllowed
    case microphoneNotAllowed
    case unavailable
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .speechNotAllowed:
            "Speech Recognition is off for Thataway. Turn it on in System Settings > Privacy & Security."
        case .microphoneNotAllowed:
            "The microphone is off for Thataway. Turn it on in System Settings > Privacy & Security."
        case .unavailable:
            "Speech recognition is not available right now."
        case let .failed(message):
            "Speech recognition stopped: \(message)"
        }
    }
}

@MainActor
final class SpeechListener {
    private let engine = AVAudioEngine()
    private var task: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var generation = 0

    func start(
        onText: @escaping @MainActor (String) -> Void,
        onEnd: @escaping @MainActor (SpeechFailure?) -> Void
    ) {
        stop()
        let current = generation
        Task { [weak self] in
            let failure = await Self.authorize()
            guard let self, current == self.generation else { return }
            if let failure {
                onEnd(failure)
                return
            }
            guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
                onEnd(.unavailable)
                return
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }

            let input = engine.inputNode
            Self.installTap(on: input, feeding: request)
            engine.prepare()
            do {
                try engine.start()
            } catch {
                input.removeTap(onBus: 0)
                onEnd(.failed(error.localizedDescription))
                return
            }
            self.request = request
            task = Self.recognize(with: recognizer, request: request) { [weak self] text, isFinal, failure in
                guard let self, current == self.generation else { return }
                if let text { onText(text) }
                if isFinal || failure != nil {
                    self.stop()
                    onEnd(failure)
                }
            }
        }
    }

    func stop() {
        generation += 1
        if engine.isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
    }

    private nonisolated static func authorize() async -> SpeechFailure? {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else { return .speechNotAllowed }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { return .microphoneNotAllowed }
        return nil
    }

    private nonisolated static func installTap(
        on input: AVAudioInputNode,
        feeding request: SFSpeechAudioBufferRecognitionRequest
    ) {
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
            request.append(buffer)
        }
    }

    private nonisolated static func recognize(
        with recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        handler: @escaping @MainActor (String?, Bool, SpeechFailure?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failure = error.map { SpeechFailure.failed($0.localizedDescription) }
            Task { @MainActor in handler(text, isFinal, failure) }
        }
    }
}
