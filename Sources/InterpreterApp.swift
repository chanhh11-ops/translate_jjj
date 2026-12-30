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

    private func panel(_ side: Int, _ color: Color) -> some View {
        VStack {
            Menu(m.langs[side].title + " ▾") {
                ForEach(Lang.allCases, id: \.self) { lang in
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
