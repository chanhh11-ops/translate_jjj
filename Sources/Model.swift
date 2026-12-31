import SwiftUI
import Speech
import AVFoundation
import Vision
import Network
import Translation

enum Lang: String, CaseIterable {
    case zh, en, ja, ko, vi, th, fr, de, it, tr

    private var info: (title: String, speech: String, translate: String, speak: String, hint: String) {
        switch self {
        case .zh: ("中文", "zh-TW", "zh-Hant", "按下說話", "請打字輸入或按下說話按鍵來翻譯")
        case .en: ("English（英文）", "en-US", "en", "Speak", "Type or tap the speak button to translate")
        case .ja: ("日本語（日文）", "ja-JP", "ja", "話す", "文字を入力するか、話すボタンを押して翻訳してください")
        case .ko: ("한국어（韓文）", "ko-KR", "ko", "말하기", "글자를 입력하거나 말하기 버튼을 눌러 번역하세요")
        case .vi: ("Tiếng Việt（越南文）", "vi-VN", "vi", "Nói", "Nhập văn bản hoặc nhấn nút nói để dịch")
        case .th: ("ไทย（泰文）", "th-TH", "th", "พูด", "พิมพ์ข้อความหรือกดปุ่มพูดเพื่อแปล")
        case .fr: ("Français（法文）", "fr-FR", "fr", "Appuyez pour parler", "Saisissez du texte ou appuyez pour parler")
        case .de: ("Deutsch（德文）", "de-DE", "de", "Zum Sprechen tippen", "Text eingeben oder zum Sprechen tippen")
        case .it: ("Italiano（義大利文）", "it-IT", "it", "Tocca per parlare", "Scrivi o tocca per parlare")
        case .tr: ("Türkçe（土耳其文）", "tr-TR", "tr", "Konuşmak için dokun", "Yazın veya konuşmak için dokunun")
        }
    }
    var title: String { info.title }
    var speechCode: String { info.speech }
    var translateCode: String { info.translate }
    var speakLabel: String { info.speak }
    var hint: String { info.hint }
    var photoLabel: String {
        switch self {
        case .fr: "Photo"
        case .de: "Foto"
        case .it: "Foto"
        case .tr: "Fotoğraf"
        case .zh: "拍照翻譯"
        case .en: "Photo"
        case .ja: "撮影翻訳"
        case .ko: "사진 번역"
        case .vi: "Chụp ảnh"
        case .th: "ถ่ายรูป"
        }
    }
    var clearLabel: String {
        switch self {
        case .fr: "Effacer"
        case .de: "Löschen"
        case .it: "Cancella"
        case .tr: "Temizle"
        case .zh: "清除"
        case .en: "Clear"
        case .ja: "消去"
        case .ko: "지우기"
        case .vi: "Xóa"
        case .th: "ล้าง"
        }
    }
}

enum OutputMode: String, CaseIterable {
    case text = "💬 文字", voice = "🔊 語音", both = "💬🔊 文字＋語音"
    var speaks: Bool { self != .text }
}

struct Job { let text: String; let side: Int; let to: Lang }

@MainActor
final class Model: ObservableObject {
    @Published var langs: [Lang] = [.zh, .en]
    @Published var texts = ["", ""]
    @Published var inputs = ["", ""]
    @Published var mode = OutputMode.both
    @Published var status = ""
    @Published var listening: Int?
    @Published var online = true
    @Published var config: TranslationSession.Configuration?
    var job: Job?
    @Published var selected: [Lang] = [.zh, .en]

    func check(_ lang: Lang, _ on: Bool) {
        let next = Lang.allCases.filter { $0 == lang ? on : selected.contains($0) }
        guard next.count >= 2 else { return }
        selected = next
        UserDefaults.standard.set(next.map(\.rawValue), forKey: "selected")
        applySelection()
    }

    private func applySelection() {
        for side in 0...1 where !selected.contains(langs[side]) {
            select(selected.first { $0 != langs[1 - side] } ?? selected[0], side)
        }
    }

    private let engine = AVAudioEngine()
    private let synth = AVSpeechSynthesizer()
    private let monitor = NWPathMonitor()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silence: Task<Void, Never>?
    private var heard = ""
    private var session = 0

    var voiceBlocked: Bool {
        !online && langs.contains { SFSpeechRecognizer(locale: Locale(identifier: $0.speechCode))?.supportsOnDeviceRecognition != true }
    }
    var activeMode: OutputMode { voiceBlocked ? .text : mode }

    init() {
        // 還原雙方上次選的語言
        for side in 0...1 {
            if let saved = UserDefaults.standard.string(forKey: "lang\(side)"),
               let lang = Lang(rawValue: saved) { langs[side] = lang }
        }
        let saved = (UserDefaults.standard.stringArray(forKey: "selected") ?? []).compactMap(Lang.init)
        if saved.count >= 2 { selected = saved }
        applySelection()
        monitor.pathUpdateHandler = { @Sendable [weak self] path in
            let ok = path.status == .satisfied
            Task { @MainActor in self?.online = ok }
        }
        monitor.start(queue: .global())
    }

    func select(_ lang: Lang, _ side: Int) {
        stop()
        langs[side] = lang
        UserDefaults.standard.set(lang.rawValue, forKey: "lang\(side)")
        texts = ["", ""]
        inputs = ["", ""]
    }

    func clear(_ side: Int) {
        stop()
        inputs[side] = ""
        texts = ["", ""]
        status = ""
    }

    func stop() {
        session += 1
        silence?.cancel()
        if engine.isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        listening = nil
        synth.stopSpeaking(at: .immediate)
    }

    func toggle(_ side: Int) {
        if listening == side { finish(side); return }
        stop()
        let id = session
        Task {
            guard await Self.authorize() else { status = "請到設定允許麥克風與語音辨識"; return }
            if id == session { listen(side) }
        }
    }

    nonisolated private static func authorize() async -> Bool {
        let speech = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        let mic = await AVAudioApplication.requestRecordPermission()
        return speech && mic
    }

    // 錄音回呼在背景執行緒，不能綁定主執行緒
    nonisolated private static func tap(_ node: AVAudioInputNode, _ format: AVAudioFormat,
                                        _ request: SFSpeechAudioBufferRecognitionRequest) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
    }

    private func listen(_ side: Int) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: langs[side].speechCode)),
              recognizer.isAvailable else { status = "目前無法辨識此語言，請改用打字"; return }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playAndRecord, mode: .default, options: .defaultToSpeaker)
            try audio.setActive(true)
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.requiresOnDeviceRecognition = !online && recognizer.supportsOnDeviceRecognition
            let format = engine.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else { status = "找不到麥克風"; return }
            Self.tap(engine.inputNode, format, req)
            request = req
            engine.prepare()
            try engine.start()
        } catch { stop(); status = "無法錄音：\(error.localizedDescription)"; return }

        heard = ""
        texts = ["", ""]
        listening = side
        status = "聆聽中…"
        let id = session
        task = recognizer.recognitionTask(with: request!) { @Sendable [weak self] result, error in
            let said = result?.bestTranscription.formattedString
            let ended = error != nil || result?.isFinal == true
            Task { @MainActor in
                guard let self, id == self.session else { return }
                if let said, !said.isEmpty {
                    self.heard = said
                    self.texts[side] = said
                    // 停頓 2 秒視為說完
                    self.silence?.cancel()
                    self.silence = Task {
                        try? await Task.sleep(for: .seconds(2))
                        if !Task.isCancelled { self.finish(side) }
                    }
                }
                if ended { self.finish(side) }
            }
        }
    }

    private func finish(_ side: Int) {
        let said = heard
        heard = ""
        stop()
        if said.isEmpty { status = "沒有聽到內容" } else { submit(said, side) }
    }

    func submit(_ text: String, _ side: Int) {
        guard !text.isEmpty else { return }
        stop()
        texts = ["", ""]
        texts[side] = text
        status = "翻譯中…"
        let from = langs[side], to = langs[1 - side]
        let next = Job(text: text, side: side, to: to)
        job = next
        if from == to { deliver(text, next); return }
        let source = Locale.Language(identifier: from.translateCode)
        let target = Locale.Language(identifier: to.translateCode)
        if config?.source == source && config?.target == target { config?.invalidate() }
        else { config = .init(source: source, target: target) }
    }

    func deliver(_ result: String, _ done: Job) {
        guard done.text == job?.text, texts[done.side] == done.text else { return }
        status = ""
        let voice = AVSpeechSynthesisVoice(language: done.to.speechCode)
        texts[1 - done.side] = activeMode != .voice || voice == nil ? result : "🔊"
        guard activeMode.speaks, let voice else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string: result)
        utterance.voice = voice
        synth.speak(utterance)
    }

    // 只填入輸入框，按 ➤ 才翻譯
    func readPhoto(_ image: UIImage, _ side: Int) {
        let upright = UIGraphicsImageRenderer(size: image.size).image { _ in image.draw(at: .zero) }
        guard let cg = upright.cgImage else { return }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let code = langs[side].translateCode
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        guard let language = supported.first(where: { $0.hasPrefix(code) }) else {
            status = "此 iOS 版本不支援這個語言的拍照辨識"; return
        }
        request.recognitionLanguages = [language]
        try? VNImageRequestHandler(cgImage: cg).perform([request])
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        inputs[side] = text
        texts = ["", ""]
        status = text.isEmpty ? "照片中沒有辨識到文字" : "請確認文字，按 ➤ 翻譯"
    }
}
