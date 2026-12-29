import AVFoundation
import PDFKit
import PhotosUI
import Speech
import SwiftUI
import UniformTypeIdentifiers

/// Manual attachments stay local and editable. A page's task eligibility
/// determines whether to retry recognition, never which lines to import.
enum AssistantReader {
    @concurrent
    static func image(_ data: Data) async throws -> String {
        try Task.checkCancellation()
        guard data.count <= AssistantImport.maxBytes else { throw AssistantImport.Issue.tooLarge }
        do {
            let source = try PageReader.input(data)
            let read = try TaskPolicy.read({ retry in
                // The first pass retains the original spelling correction. A
                // failed small-text pass must not discard a usable first read.
                return try PageReader.lines(source, smallText: retry, languageCorrection: !retry)
            }, assess: { PageObservation.local($0).evidence }, choose: { first, second in
                let previous = first.map(\.text).joined()
                let next = second.map(\.text).joined()
                if next.isEmpty || next.contains("�") { return first }
                return previous.contains("�") || next.count > previous.count ? second : first
            })
            try Task.checkCancellation()
            return try AssistantImport.draft(read.value.map(\.text).joined(separator: "\n"))
        } catch is PageReader.Issue {
            throw AssistantImport.Issue.unreadableImage
        }
    }

    @concurrent
    static func document(_ url: URL) async throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: AssistantImport.maxBytes + 1) ?? Data()
        guard data.count <= AssistantImport.maxBytes else { throw AssistantImport.Issue.tooLarge }
        var text = ""
        if url.pathExtension.lowercased() == "pdf" || data.starts(with: "%PDF-".utf8) {
            guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.allowsCopying else {
                throw AssistantImport.Issue.unreadablePDF
            }
            for page in 0..<pdf.pageCount {
                try Task.checkCancellation()
                guard let content = pdf.page(at: page)?.string else { throw AssistantImport.Issue.unreadablePDF }
                text += content + "\n"
                guard text.unicodeScalars.count <= AssistantImport.maxScalars else { throw AssistantImport.Issue.tooLong }
            }
        } else {
            text = try AssistantImport.documentText(data)
        }
        return try AssistantImport.draft("【文档】\n" + AssistantImport.draft(text))
    }
}

struct AssistantCaptureBar: View {
    let supportsPageVision: Bool
    let onImport: (String) -> Void
    let onDictation: (String) -> Void
    @EnvironmentObject private var service: AnalysisServiceSettings
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var dictation = AssistantDictation()
    @State private var photos: [PhotosPickerItem] = []
    @State private var photoPicker = false
    @State private var filePicker = false
    @State private var askingForCamera = false
    @State private var camera = false
    @State private var cameraImage: Data?
    @State private var reviewingPage = false
    @State private var preview: Preview?
    @State private var work: Task<Void, Never>?
    @State private var issue: String?

    private struct Preview: Identifiable {
        let id = UUID()
        let text: String
    }

    var body: some View {
        VStack(spacing: 0) {
            if dictation.active {
                HStack {
                    Image(systemName: "waveform").foregroundStyle(.red)
                    Text(dictation.transcript.isEmpty ? "请说话…" : dictation.transcript)
                        .font(.subheadline).lineLimit(2).truncationMode(.head)
                    Spacer()
                    Button("取消") { dictation.cancel() }
                    Button("完成") { dictation.finish() }.fontWeight(.semibold)
                        .disabled(!dictation.listening)
                }
            } else if work != nil {
                HStack {
                    ProgressView()
                    Text("正在本机提取文字…").font(.subheadline)
                    Spacer()
                    Button("取消") { stopImport() }
                }
            } else {
                controls
            }
        }
        .frame(minHeight: 36)
        .disabled(askingForCamera)
        .photosPicker(isPresented: $photoPicker, selection: $photos, maxSelectionCount: AssistantImport.maxPhotos,
                      selectionBehavior: .ordered, matching: .images)
        .fileImporter(isPresented: $filePicker, allowedContentTypes: [.plainText, .pdf, .init(filenameExtension: "md") ?? .plainText]) { result in
            read { try await AssistantReader.document(result.get()) }
        }
        .onChange(of: photos) { items in
            guard !items.isEmpty else { return }
            photos = []
            read {
                var texts = [String]()
                for item in items {
                    try Task.checkCancellation()
                    guard let data = try await item.loadTransferable(type: Data.self) else { throw AssistantImport.Issue.unreadableImage }
                    texts.append(try await AssistantReader.image(data))
                }
                return try AssistantImport.photos(texts)
            }
        }
        .task(id: askingForCamera) {
            guard askingForCamera else { return }
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled else { return }
            askingForCamera = false
            if granted { camera = true }
            else { issue = "请在系统设置中允许使用相机，或选择已有图片。" }
        }
        .fullScreenCover(isPresented: $camera, onDismiss: {
            guard let data = cameraImage else { return }
            cameraImage = nil
            read { try await AssistantImport.photos([AssistantReader.image(data)]) }
        }) {
            AssistantCamera { data in
                cameraImage = data
                camera = false
            }.ignoresSafeArea()
        }
        .sheet(item: $preview) { draft in
            ImportPreview(text: draft.text, onImport: onImport)
        }
        .alert("无法获取输入", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
        .sheet(isPresented: $reviewingPage) {
            PageReview(goal: "提取页面关键信息，保留数字和单位", client: supportsPageVision ? try? service.makeClient() : nil,
                       confirmation: PageReview.draftAction) { page in
                onImport(PageReview.draftPrefix + page.summary)
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background { dictation.interrupt() }
        }
        .onDisappear {
            dictation.cancel()
            askingForCamera = false
            stopImport()
        }
    }

    private var controls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button {
                    dictation.start { result in
                        switch result {
                        case .success(let text): onDictation(text)
                        case .failure(let error): issue = error.localizedDescription
                        }
                    }
                } label: { chip("语音", "mic") }.accessibilityIdentifier("assistantVoice")
                Button {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) { askingForCamera = true }
                    else { issue = "当前设备没有可用相机，请选择已有图片。" }
                } label: { chip("拍照", "camera") }.accessibilityIdentifier("assistantCamera")
                Menu {
                    Button { photoPicker = true } label: { Label("图片", systemImage: "photo.on.rectangle") }
                        .accessibilityIdentifier("assistantPhotos")
                    Button { filePicker = true } label: { Label("文件", systemImage: "doc") }
                        .accessibilityIdentifier("assistantDocument")
                } label: { chip("附件", "paperclip") }.accessibilityIdentifier("assistantAttachments")
                Button { reviewingPage = true } label: { chip("问屏幕", "iphone") }.accessibilityIdentifier("assistantScreen")
            }.buttonStyle(.plain)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chip(_ title: String, _ image: String) -> some View {
        HStack(spacing: 4) { Image(systemName: image); Text(title) }
            .font(.footnote.weight(.medium))
            .foregroundStyle(AssistantTheme.ink)
            .padding(.horizontal, 9).padding(.vertical, 8)
            .background(AssistantTheme.soft, in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
    }

    private func stopImport() {
        work?.cancel()
        work = nil
    }

    private func read(_ operation: @escaping @MainActor () async throws -> String) {
        stopImport()
        work = Task {
            defer { if !Task.isCancelled { work = nil } }
            do {
                let text = try await operation()
                try Task.checkCancellation()
                preview = Preview(text: text)
            } catch {
                guard !Task.isCancelled else { return }
                issue = (error as? AssistantImport.Issue)?.localizedDescription ?? "无法读取所选内容，请确认文件已下载并重试。"
            }
        }
    }
}

private struct ImportPreview: View {
    @Environment(\.dismiss) private var dismiss
    @State var text: String
    let onImport: (String) -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Text("仅将下方文字加入草稿，原图和文件留在本机。请核对数字，删除敏感信息。")
                    .font(.subheadline).foregroundStyle(.secondary)
                TextEditor(text: $text)
                    .accessibilityIdentifier("assistantImportPreview")
                Text("\(text.unicodeScalars.count) / \(AssistantImport.maxScalars)").font(.caption).foregroundStyle(.secondary)
            }
            .padding()
            .navigationTitle("核对提取内容")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("加入草稿") {
                        guard let value = try? AssistantImport.draft(text) else { return }
                        onImport(value)
                        dismiss()
                    }.disabled((try? AssistantImport.draft(text)) == nil)
                }
            }
        }
    }
}

private struct AssistantCamera: UIViewControllerRepresentable {
    let completion: (Data?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let completion: (Data?) -> Void
        init(completion: @escaping (Data?) -> Void) { self.completion = completion }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { completion(nil) }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            completion((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.9) ?? Data())
        }
    }
}

@MainActor
private final class AssistantDictation: ObservableObject {
    @Published private(set) var transcript = ""
    @Published private(set) var active = false
    @Published private(set) var listening = false
    private var operation: Task<Void, Never>?
    private var session = UUID()
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var completion: ((Result<String, Error>) -> Void)?

    private enum Issue: String, LocalizedError {
        case permission = "请在系统设置中允许麦克风和语音识别，或改用键盘输入。"
        case unavailable = "本机暂不支持普通话听写，请使用键盘听写或文字输入。"
        case audio = "无法启动麦克风，请检查设备是否正被其他应用占用。"
        case empty = "没有听清，请再说一次。"
        var errorDescription: String? { rawValue }
    }

    func start(_ completion: @escaping (Result<String, Error>) -> Void) {
        cancel()
        self.completion = completion
        active = true
        operation = Task {
            let allowed = await Self.requestPermission()
            guard !Task.isCancelled else { return }
            guard allowed else { complete(.failure(Issue.permission)); return }
            do {
                try listen()
                try await Task.sleep(for: .seconds(55))
                finish()
            } catch {
                guard !Task.isCancelled else { return }
                complete(.failure(error as? Issue ?? Issue.audio))
            }
        }
    }

    private static func requestPermission() async -> Bool {
        let canRecord: Bool
        if #available(iOS 17.0, *) {
            canRecord = await AVAudioApplication.requestRecordPermission()
        } else {
            canRecord = await withCheckedContinuation { continuation in
                AVAudioSession.sharedInstance().requestRecordPermission { continuation.resume(returning: $0) }
            }
        }
        guard canRecord, !Task.isCancelled else { return false }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    private func listen() throws {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { throw Issue.unavailable }
        self.recognizer = recognizer
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.record, mode: .measurement)
        try audio.setActive(true)
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Issue.audio }
        let request = SFSpeechAudioBufferRecognitionRequest()
        self.request = request
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        Self.attach(input, format: format, request: request)
        recognition = recognizer.recognitionTask(with: request) { @Sendable [weak self, session] result, error in
            let value = result?.bestTranscription.formattedString
            let done = result?.isFinal == true || error != nil
            Task { @MainActor in
                guard let self, self.session == session else { return }
                if let value, !value.isEmpty { self.transcript = value }
                if done { self.deliver() }
            }
        }
        try engine.start()
        listening = true
    }

    // AVAudioEngine calls its tap on an audio thread, never on the UI actor.
    nonisolated private static func attach(_ input: AVAudioInputNode, format: AVAudioFormat,
                                           request: SFSpeechAudioBufferRecognitionRequest) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    // The app may be suspended before the recognizer can flush a final result.
    // Deliver the latest partial text synchronously, and ignore any later callbacks.
    func interrupt() {
        guard active else { return }
        if transcript.isEmpty { cancel() }
        else { complete(.success(transcript)) }
    }

    func finish() {
        guard listening else { return }
        stopAudio()
        // Give the on-device recognizer a moment to flush the last spoken words.
        operation?.cancel()
        operation = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { deliver() }
        }
    }

    private func stopAudio() {
        guard let engine else { return }
        listening = false
        engine.stop()
        if request != nil { engine.inputNode.removeTap(onBus: 0) }
        request?.endAudio()
        self.engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func deliver() {
        complete(transcript.isEmpty ? .failure(Issue.empty) : .success(transcript))
    }

    private func complete(_ result: Result<String, Error>) {
        let callback = completion
        cancel()
        callback?(result)
    }

    func cancel() {
        session = UUID()
        operation?.cancel()
        operation = nil
        stopAudio()
        recognition?.cancel()
        recognition = nil
        recognizer = nil
        request = nil
        completion = nil
        active = false
        transcript = ""
    }
}
