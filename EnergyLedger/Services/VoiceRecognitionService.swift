import Foundation
import Speech
import AVFoundation
import Combine

/// 系统原生语音识别：Speech Framework（zh-CN）+ AVAudioEngine。
/// 仅在本机完成识别，不上传录音文件；权限被拒绝或设备不支持时给出明确提示而不崩溃。
@MainActor
final class VoiceRecognitionService: NSObject, ObservableObject {
    @Published var isRecording = false
    @Published var transcript = ""
    @Published var errorMessage: String?

    var onFinish: ((String) -> Void)?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var audioEngine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var hasEmittedFinish = false

    var isSupported: Bool {
        recognizer?.isAvailable == true
    }

    func start() {
        errorMessage = nil
        transcript = ""
        hasEmittedFinish = false
        guard let recognizer else {
            errorMessage = "当前设备不支持语音识别"
            return
        }
        guard recognizer.isAvailable else {
            errorMessage = "语音识别服务暂不可用，请稍后再试"
            return
        }
        let status = SFSpeechRecognizer.authorizationStatus()
        if status == .denied || status == .restricted {
            errorMessage = "未获得语音识别权限，请在系统设置中允许「语音识别」"
            return
        }
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                guard status == .authorized else {
                    self.errorMessage = "未获得语音识别权限，请在系统设置中允许「语音识别」"
                    return
                }
                self.requestMicrophone { granted in
                    Task { @MainActor in
                        guard granted else {
                            self.errorMessage = "未获得麦克风权限，请在系统设置中允许「麦克风」"
                            return
                        }
                        self.beginRecording()
                    }
                }
            }
        }
    }

    func stop() {
        guard isRecording else { return }
        teardownAudio()
        emitFinishIfNeeded()
    }

    func cancel() {
        hasEmittedFinish = true
        teardownAudio()
    }

    // MARK: - 权限

    private func requestMicrophone(_ completion: @escaping (Bool) -> Void) {
        if #available(iOS 17.0, *) {
            AVAudioApplication.requestRecordPermission { granted in
                Task { @MainActor in completion(granted) }
            }
        } else {
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                Task { @MainActor in completion(granted) }
            }
        }
    }

    // MARK: - 录音与识别

    private func beginRecording() {
        guard let recognizer else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }
            engine.prepare()
            try engine.start()

            self.audioEngine = engine
            self.request = request
            self.isRecording = true

            self.task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let result {
                        self.transcript = result.bestTranscription.formattedString
                        if result.isFinal && self.isRecording {
                            self.teardownAudio()
                            self.emitFinishIfNeeded()
                            return
                        }
                    }
                    if let error, self.isRecording {
                        if self.transcript.isEmpty {
                            self.errorMessage = "语音识别失败：\(error.localizedDescription)"
                        }
                        self.teardownAudio()
                        self.emitFinishIfNeeded()
                    }
                }
            }
        } catch {
            teardownAudio()
            errorMessage = "无法开始录音：\(error.localizedDescription)"
        }
    }

    private func teardownAudio() {
        if let engine = audioEngine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        task?.cancel()
        audioEngine = nil
        request = nil
        task = nil
        isRecording = false
    }

    private func emitFinishIfNeeded() {
        guard !hasEmittedFinish else { return }
        hasEmittedFinish = true
        onFinish?(transcript)
    }
}
