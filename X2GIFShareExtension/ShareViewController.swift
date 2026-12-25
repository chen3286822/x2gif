#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let rootView = ShareExtensionRootView(
            extensionContext: extensionContext,
            onDismiss: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            }
        )

        let hosting = UIHostingController(rootView: rootView)
        hosting.view.backgroundColor = .clear
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        hosting.didMove(toParent: self)
    }
}

private struct ShareExtensionRootView: View {
    let extensionContext: NSExtensionContext?
    let onDismiss: () -> Void

    @State private var statusText: String = "正在读取分享的 X 链接…"
    @State private var progress: Double = 0.08
    @State private var isFinished: Bool = false
    @State private var isSuccess: Bool = false
    @State private var detailText: String = ""
    @State private var sharedURLString: String?

    var body: some View {
        ZStack {
            Color.black.opacity(0.32)
                .ignoresSafeArea()
                .onTapGesture {
                    if isFinished { onDismiss() }
                }

            VStack(spacing: 16) {
                HStack {
                    Label("X2GIF", systemImage: "sparkles.rectangle.stack")
                        .font(.headline)
                    Spacer()
                    Button("关闭") {
                        onDismiss()
                    }
                    .font(.subheadline.weight(.medium))
                }

                if !isFinished {
                    VStack(spacing: 12) {
                        ProgressView(value: progress, total: 1.0)
                            .tint(.accentColor)
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(statusText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                    .padding(.vertical, 6)
                } else if isSuccess {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 42))
                            .foregroundStyle(.green)
                        Text(statusText)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                        if !detailText.isEmpty {
                            Text(detailText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding(.vertical, 8)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 36))
                            .foregroundStyle(.orange)
                        Text(statusText)
                            .font(.subheadline)
                            .multilineTextAlignment(.center)

                        if let urlString = sharedURLString,
                           let encoded = urlString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                           let appURL = URL(string: "x2gif://save?url=\(encoded)") {
                            Link("在 X2GIF 主 App 中打开重试", destination: appURL)
                                .font(.subheadline.weight(.semibold))
                                .padding(.top, 4)
                        }
                    }
                    .padding(.vertical, 6)
                }

                if isFinished {
                    Button("完成") {
                        onDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(20)
            .frame(maxWidth: 360)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: .black.opacity(0.22), radius: 24, x: 0, y: 10)
            .padding(20)
        }
        .task {
            await runSharePipeline()
        }
    }

    @MainActor
    private func runSharePipeline() async {
        guard let extractedText = await extractSharedText(from: extensionContext) else {
            isFinished = true
            isSuccess = false
            statusText = "未在分享内容中检测到有效的 X 链接。"
            return
        }
        sharedURLString = extractedText

        let preset = AppSharedSettings.selectedPreset
        let pipeline = XMediaPipeline()

        do {
            let summary = try await pipeline.processAndSaveAll(
                rawLinkText: extractedText,
                preset: preset,
                webFallback: nil,
                recordHistory: false,
                onStage: { stage in
                    Task { @MainActor in
                        self.statusText = stage.descriptionText
                        self.progress = stage.overallProgress
                    }
                }
            )
            progress = 1.0
            isSuccess = true
            isFinished = true
            statusText = summary.summaryMessage
            let sizeInfo = summary.results.map { "\($0.outputKind.displayLabel) \($0.formattedFileSize)" }.joined(separator: " · ")
            detailText = sizeInfo

            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.success)

            try? await Task.sleep(nanoseconds: 1_500_000_000)
            onDismiss()
        } catch {
            isFinished = true
            isSuccess = false
            statusText = error.localizedDescription
        }
    }

    private func extractSharedText(from context: NSExtensionContext?) async -> String? {
        guard let items = context?.inputItems as? [NSExtensionItem] else { return nil }
        for item in items {
            guard let providers = item.attachments else { continue }
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = await loadURL(from: provider) {
                        return url.absoluteString
                    }
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await loadText(from: provider), !text.isEmpty {
                        return text
                    }
                }
            }
        }
        return nil
    }

    private func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let str = item as? String {
                    continuation.resume(returning: str)
                } else if let url = item as? URL {
                    continuation.resume(returning: url.absoluteString)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
#endif
