import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct PrintView: View {
    let page: JournalPage
    let onBack: () -> Void

    private struct Preview {
        let sheet: PrintDocument.Sheet
        let document: PDFDocument
    }

    @State private var preview: Preview?
    @State private var failed = false
    @State private var sharing = false
    @State private var printing = false
    @State private var exporting = false
    @State private var saving = false
    @State private var archive: SavedPDF?
    @State private var error: (title: String, message: String)?
    @State private var printer = PrintAnchor()

    var body: some View {
        NavigationStack {
            Group {
                if let preview {
                    VStack(spacing: 0) {
                        PaperPreview(document: preview.document, anchor: printer)
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("清单预览")
                            .accessibilityIdentifier("print.preview")
                        if preview.sheet.abbreviated { overflowActions }
                    }
                } else if failed {
                    ContentUnavailableView {
                        Label("无法生成 PDF", systemImage: "doc")
                    } actions: {
                        Button("重试") { Task { await prepare() } }
                    }
                } else {
                    ProgressView("正在生成预览")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("打印预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel, action: onBack) {
                        Label("关闭", systemImage: "xmark")
                    }
                    .accessibilityLabel("关闭")
                    .accessibilityIdentifier("print.close")
                }
                if let preview {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("打印") { printPage(preview.sheet.data) }
                            .disabled(exporting)
                            .accessibilityIdentifier("print.action")
                    }
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button("分享 PDF", systemImage: "square.and.arrow.up") { sharing = true }
                            .disabled(exporting)
                        Spacer()
                        HStack {
                            Text("A4 纵向")
                            Text("1 页")
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityElement(children: .contain)
                    }
                }
            }
        }
        .disabled(printing)
        .task(id: page.id) { await prepare() }
        .task(id: exporting) {
            if exporting { await exportFull() }
        }
        .sheet(isPresented: $sharing) {
            if let preview { PDFShare(data: preview.sheet.data) }
        }
        .fileExporter(
            isPresented: $saving, document: archive, contentTypes: [.pdf], defaultFilename: "早页清单（含原文）"
        ) { result in
            if case .failure(let issue) = result, !(issue is CancellationError) {
                error = ("无法保存 PDF", "请检查可用储存空间，或选择其他位置。")
            }
            archive = nil
        } onCancellation: {
            archive = nil
        }
        .alert(error?.title ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(error?.message ?? "")
        }
    }

    private var overflowActions: some View {
        VStack(spacing: 0) {
            Text("单页清单已省略部分内容。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button {
                exporting.toggle()
            } label: {
                HStack {
                    if exporting { ProgressView() }
                    Text(exporting ? "取消导出" : "导出完整清单（含原文）")
                }
                .font(.callout)
                .frame(minHeight: 44)
            }
            .accessibilityIdentifier("print.full")
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal)
        .padding(.top, 8)
    }

    @concurrent
    private static func render<T: Sendable>(_ make: @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let output = try make()
        try Task.checkCancellation()
        return output
    }

    private func prepare() async {
        failed = false
        preview = nil
        do {
            let sheet = try await Self.render { [page] in
                try PrintDocument.sheet(for: page)
            }
            guard !Task.isCancelled else { return }
            guard let document = PDFDocument(data: sheet.data), document.pageCount == 1 else {
                failed = true
                return
            }
            preview = Preview(sheet: sheet, document: document)
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    private func exportFull() async {
        do {
            let data = try await Self.render { [page] in
                try PrintDocument.fullPDF(for: page)
            }
            guard exporting, !Task.isCancelled else { return }
            archive = SavedPDF(data: data)
            saving = true
        } catch is CancellationError {
            return
        } catch {
            self.error = ("无法导出完整清单", "清单和原文已保留。请稍后重试。")
        }
        exporting = false
    }

    private func printPage(_ data: Data) {
        let controller = UIPrintInteractionController.shared
        guard !printing, UIPrintInteractionController.isPrintingAvailable,
              UIPrintInteractionController.canPrint(data), let view = printer.view, view.window != nil else {
            error = ("无法打印", "请稍后重试，或分享 PDF 以在其他设备上打印。")
            return
        }
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = "早页清单"
        info.outputType = .grayscale
        info.orientation = .portrait
        controller.printInfo = info
        controller.printingItem = data
        controller.delegate = printer
        controller.showsPaperSelectionForLoadedPapers = true
        printing = true
        let completion: UIPrintInteractionController.CompletionHandler = { current, _, issue in
            current.printingItem = nil
            current.delegate = nil
            printing = false
            if issue != nil { error = ("打印失败", "请检查打印机连接，然后重试。") }
        }
        let presented: Bool
        if view.traitCollection.userInterfaceIdiom == .pad {
            let source = CGRect(x: view.bounds.maxX - 32, y: view.bounds.minY, width: 1, height: 1)
            presented = controller.present(from: source, in: view, animated: true, completionHandler: completion)
        } else {
            presented = controller.present(animated: true, completionHandler: completion)
        }
        if !presented {
            controller.printingItem = nil
            controller.delegate = nil
            printing = false
            error = ("无法打开打印选项", "请稍后重试或分享 PDF。")
        }
    }
}

private struct PaperPreview: UIViewRepresentable {
    let document: PDFDocument
    let anchor: PrintAnchor

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        anchor.view = view
        view.backgroundColor = .secondarySystemBackground
        view.displayMode = .singlePage
        view.displaysPageBreaks = true
        view.pageBreakMargins = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        view.document = document
        view.autoScales = true
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document {
            view.document = document
            view.autoScales = true
        }
    }
}

@MainActor
private final class PrintAnchor: NSObject, UIPrintInteractionControllerDelegate {
    weak var view: PDFView?

    func printInteractionController(_ printInteractionController: UIPrintInteractionController,
                                    choosePaper paperList: [UIPrintPaper]) -> UIPrintPaper {
        UIPrintPaper.bestPaper(forPageSize: PrintDocument.paperSize, withPapersFrom: paperList)
    }
}

private struct PDFShare: UIViewControllerRepresentable {
    let data: Data

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let item = NSItemProvider()
        item.suggestedName = "早页清单.pdf"
        item.registerDataRepresentation(forTypeIdentifier: UTType.pdf.identifier, visibility: .all) { [data] reply in
            reply(data, nil)
            return nil
        }
        return UIActivityViewController(activityItemsConfiguration: UIActivityItemsConfiguration(itemProviders: [item]))
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct SavedPDF: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = bytes
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
