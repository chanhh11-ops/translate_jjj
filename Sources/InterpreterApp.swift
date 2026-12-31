import SwiftUI
import Translation

@main
struct InterpreterApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @StateObject private var m = Model()
    @FocusState private var typing: Int?
    @State private var camera: Int?
    @State private var showSetup = true

    var body: some View {
        VStack(spacing: 4) {
            if typing != 0 { panel(1, .yellow).rotationEffect(.degrees(typing == 1 ? 0 : 180)) }
            HStack {
                ForEach(OutputMode.allCases.filter { !m.voiceBlocked || !$0.speaks }, id: \.self) { mode in
                    Button(mode.rawValue) { m.mode = mode }
                        .buttonStyle(.bordered)
                        .tint(m.activeMode == mode ? .purple : .gray)
                }
            }
            .font(.caption)
            if m.voiceBlocked {
                Text("📶 無法使用語音：請連網或下載離線語音包，仍可打字／拍照")
                    .font(.caption2).foregroundStyle(.red)
            } else if !m.status.isEmpty {
                Text(m.status).font(.caption2)
            }
            if typing != 1 { panel(0, .teal) }
            if typing == nil { footer }
        }
        .sheet(isPresented: $showSetup) {
            NavigationStack {
                List(Lang.allCases, id: \.self) { lang in
                    Toggle(lang.title, isOn: Binding(get: { m.selected.contains(lang) },
                                                    set: { m.check(lang, $0) }))
                }
                .navigationTitle("選擇語言（至少 2 種）")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showSetup = false } }
            }
        }
        .translationTask(m.config) { session in
            guard let job = m.job else { return }
            do {
                let result = try await session.translate(job.text).targetText
                m.deliver(result, job)
            } catch {
                m.status = "翻譯失敗：\(error.localizedDescription)"
            }
        }
        .fullScreenCover(isPresented: Binding(get: { camera != nil }, set: { if !$0 { camera = nil } })) {
            CameraView { image in
                if let image, let side = camera { m.readPhoto(image, side) }
                camera = nil
            }
            .ignoresSafeArea()
        }
    }

    @State private var bannerUrl = ""
    @State private var banner: UIImage?

    private func loadBanner() async {
        for name in ["banner.png", "link.txt"] {
            let saved = URL.documentsDirectory.appending(path: name)
            var request = URLRequest(url: URL(string: "https://raw.githubusercontent.com/chanhh11-ops/translate_jjj/main/banner/\(name)")!)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if let (data, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                try? data.write(to: saved)
            }
        }
        banner = UIImage(contentsOfFile: URL.documentsDirectory.appending(path: "banner.png").path)
        let link = (try? String(contentsOf: URL.documentsDirectory.appending(path: "link.txt"), encoding: .utf8)) ?? ""
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        // 沒寫 https:// 時自動補上
        if trimmed.isEmpty || trimmed.contains("://") { bannerUrl = trimmed.hasPrefix("http") ? trimmed : "" }
        else { bannerUrl = "https://" + trimmed }
    }
    @Environment(\.openURL) private var openURL

    private var footer: some View {
        HStack {
            Text("Jeed translate Ver:\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                .font(.caption2).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                if !bannerUrl.isEmpty, let url = URL(string: bannerUrl) { openURL(url) }
            } label: {
                Group {
                    if let banner { Image(uiImage: banner).resizable() }
                    else { Color.gray.opacity(0.1) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Button { exit(0) } label: { Image("Exit").resizable().scaledToFit().frame(width: 32, height: 32) }
        }
        .task { await loadBanner() }
        .frame(height: 36)
        .padding(.horizontal, 8)
    }

    private func panel(_ side: Int, _ color: Color) -> some View {
        VStack {
            Menu(m.langs[side].title + " ▾") {
                ForEach(m.selected, id: \.self) { lang in
                    Button(lang.title) { m.select(lang, side) }
                }
            }
            ScrollView {
                Text(m.texts[side].isEmpty ? m.langs[side].hint : m.texts[side])
                    .font(.title2)
                    .foregroundStyle(m.texts[side].isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                TextField("⌨️ " + m.langs[side].title, text: $m.inputs[side], axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.roundedBorder)
                    .focused($typing, equals: side)
                Button("➤") { typing = nil; m.submit(m.inputs[side], side) }.font(.title)
            }
            HStack {
                action(m.listening == side ? "⏹️" : "🎤", m.langs[side].speakLabel) { m.toggle(side) }
                action("📷", m.langs[side].photoLabel) {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) { m.stop(); camera = side }
                }
                action("🗑️", m.langs[side].clearLabel) { m.clear(side) }
            }
        }
        .padding(8)
        .background(color.opacity(0.2))
    }

    private func action(_ icon: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack {
                Text(icon).font(.title2)
                Text(label).font(.caption).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
    }
}

struct CameraView: UIViewControllerRepresentable {
    let done: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(done) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (UIImage?) -> Void
        init(_ done: @escaping (UIImage?) -> Void) { self.done = done }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
    }
}
