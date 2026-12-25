import Foundation
import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@Observable
@MainActor
final class X2GIFViewModel {
    // MARK: - X Link Tab State
    var inputURL: String = ""
    var selectedPreset: GIFExportPreset = AppSharedSettings.selectedPreset {
        didSet { AppSharedSettings.selectedPreset = selectedPreset }
    }
    var autoDetectClipboard: Bool = AppSharedSettings.autoDetectClipboard {
        didSet { AppSharedSettings.autoDetectClipboard = autoDetectClipboard }
    }

    var isProcessing: Bool = false
    var stageText: String = ""
    var progress: Double = 0
    var latestSummary: BatchSaveSummary?
    var errorMessage: String?
    var showPermissionSettingsButton: Bool = false
    var showLoginPromptButton: Bool = false

    // MARK: - Local Video-to-GIF Tab State
    var isConvertingLocalVideo: Bool = false
    var localVideoProgress: Double = 0
    var localVideoStageText: String = ""
    var localVideoResult: ProcessedMediaResult?
    var localVideoError: String?

    // MARK: - Account, History & UI Feedback
    var isXSignedIn: Bool = false
    var history: [SavedHistoryItem] = []
    var toastMessage: String?
    var showLoginSheet: Bool = false
    var showSettingsSheet: Bool = false
    var inspectingHistoryItem: SavedHistoryItem?

    private let pipeline = XMediaPipeline()
    private let photoSaver = PhotoLibrarySaver()
    private var activeTask: Task<Void, Never>?
    private var lastProcessedClipboardText: String? = AppSharedSettings.lastAutoProcessedText
    private var lastCheckedChangeCount: Int = -1
    private var isCheckingClipboard: Bool = false

    init() {
        Task {
            await refreshState()
        }
    }

    func refreshState() async {
        history = await HistoryStore.shared.loadItems()
        isXSignedIn = await XWebSessionService.shared.isSignedIn()
    }

    // MARK: - X Link Processing

    func handlePastedStrings(_ strings: [String]) {
        guard let first = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines), !first.isEmpty else {
            return
        }
        inputURL = first
        errorMessage = nil
        recordProcessedClipboard(first)
    }

    func handleIncomingURL(_ url: URL) {
        // Supports x2gif://save?url=https%3A%2F%2Fx.com%2F...
        guard url.scheme?.lowercased() == "x2gif" else { return }
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let target = components.queryItems?.first(where: { $0.name == "url" })?.value,
           !target.isEmpty {
            inputURL = target
            processAndSaveCurrentInput()
        }
    }

    func checkClipboardIfNeeded() {
        guard autoDetectClipboard, !isProcessing, !isCheckingClipboard else { return }

        #if canImport(UIKit)
        let pasteboard = UIPasteboard.general
        let currentCount = pasteboard.changeCount
        guard currentCount != lastCheckedChangeCount else { return }
        lastCheckedChangeCount = currentCount

        // Check hasURLs first so iOS doesn't prompt when clipboard has no URL
        guard pasteboard.hasURLs else { return }
        guard let text = pasteboard.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return }
        #elseif canImport(AppKit)
        let pasteboard = NSPasteboard.general
        let currentCount = pasteboard.changeCount
        guard currentCount != lastCheckedChangeCount else { return }
        lastCheckedChangeCount = currentCount

        guard let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return }
        #else
        return
        #endif

        // Skip if already auto-processed before (persisted across app launches)
        if text == lastProcessedClipboardText || text == AppSharedSettings.lastAutoProcessedText {
            return
        }

        let parsed = XLinkParser.parse(text)
        let isShortXLink = parsed == nil && XLinkParser.extractCandidateURL(from: text).map(XLinkParser.isShortLink) == true
        guard parsed != nil || isShortXLink else { return }

        if let tweetID = parsed?.tweetID, tweetID == AppSharedSettings.lastAutoProcessedTweetID {
            recordProcessedClipboard(text, tweetID: tweetID)
            return
        }

        isCheckingClipboard = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isCheckingClipboard = false }

            // Load persisted history so we never auto-reparse a tweet already saved before
            let persistedHistory = await HistoryStore.shared.loadItems()
            self.history = persistedHistory

            if let tweetID = parsed?.tweetID,
               persistedHistory.contains(where: { $0.tweetID == tweetID }) {
                self.recordProcessedClipboard(text, tweetID: tweetID)
                return
            }

            self.recordProcessedClipboard(text, tweetID: parsed?.tweetID)
            self.inputURL = text
            self.errorMessage = nil
            self.showToast("已识别剪贴板 X 链接，点击“解析并保存”开始")
        }
    }

    private func recordProcessedClipboard(_ text: String, tweetID: String? = nil) {
        lastProcessedClipboardText = text
        AppSharedSettings.lastAutoProcessedText = text
        if let id = tweetID ?? XLinkParser.parse(text)?.tweetID {
            AppSharedSettings.lastAutoProcessedTweetID = id
        }
    }

    func processAndSaveCurrentInput() {
        let trimmed = inputURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "请先粘贴 X 帖子链接。"
            return
        }

        activeTask?.cancel()
        errorMessage = nil
        showPermissionSettingsButton = false
        showLoginPromptButton = false
        isProcessing = true
        progress = 0.05
        stageText = "正在解析链接…"

        let preset = selectedPreset
        let signedIn = isXSignedIn
        let pipeline = self.pipeline

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let webFallback: (@Sendable (ParsedXLink) async throws -> ResolvedTweet)?
                if signedIn {
                    webFallback = { parsed in
                        try await XWebSessionService.shared.fetchTweetViaAuthenticatedWebView(parsed: parsed)
                    }
                } else {
                    webFallback = nil
                }

                let summary = try await pipeline.processAndSaveAll(
                    rawLinkText: trimmed,
                    preset: preset,
                    webFallback: webFallback,
                    recordHistory: true,
                    onStage: { [weak self] stage in
                        Task { @MainActor [weak self] in
                            self?.stageText = stage.descriptionText
                            self?.progress = stage.overallProgress
                        }
                    }
                )

                self.latestSummary = summary
                self.progress = 1.0
                self.isProcessing = false
                self.recordProcessedClipboard(trimmed, tweetID: summary.tweet.id)
                self.history = await HistoryStore.shared.loadItems()
                self.triggerSuccessHaptic()
                self.showToast(summary.summaryMessage)
            } catch is CancellationError {
                self.isProcessing = false
            } catch let error as X2GIFError {
                self.isProcessing = false
                self.errorMessage = error.localizedDescription
                self.showPermissionSettingsButton = (error == .photoPermissionDenied)
                self.showLoginPromptButton = (error == .tweetNotFound || error == .tweetRequiresLogin) && !self.isXSignedIn
            } catch {
                self.isProcessing = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func cancelProcessing() {
        activeTask?.cancel()
        isProcessing = false
        stageText = ""
    }

    /// Re-converts an existing downloaded result (GIF or Video) with a new WeChat preset and saves to Photos.
    func reconvertResult(_ item: ProcessedMediaResult, to preset: GIFExportPreset) {
        guard !isProcessing else { return }
        isProcessing = true
        errorMessage = nil
        progress = 0.1
        stageText = "正在按“\(preset.title)”档位重新转换…"

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let newResult = try await self.pipeline.convertLocalVideoToGIFAndSave(
                    videoURL: item.sourceVideoURL,
                    identifier: item.id,
                    preset: preset,
                    maxDurationSeconds: 15.0,
                    title: self.latestSummary?.tweet.text ?? "X 视频转 GIF",
                    saveToPhotos: true,
                    recordHistory: true,
                    onProgress: { [weak self] p in
                        Task { @MainActor [weak self] in
                            self?.progress = p
                        }
                    }
                )

                if let summary = self.latestSummary {
                    let updatedResults = summary.results.map { $0.id == item.id ? newResult : $0 }
                    self.latestSummary = BatchSaveSummary(tweet: summary.tweet, results: updatedResults)
                }
                self.history = await HistoryStore.shared.loadItems()
                self.isProcessing = false
                self.progress = 1.0
                self.triggerSuccessHaptic()
                self.showToast("已按\(preset.title)档位转换并保存到相册 (\(newResult.formattedFileSize))")
            } catch {
                self.isProcessing = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func saveAgainToPhotos(_ item: ProcessedMediaResult) {
        Task {
            do {
                switch item.outputKind {
                case .gif:
                    try await photoSaver.saveGIF(at: item.fileURL, fileName: item.fileURL.lastPathComponent)
                case .video:
                    try await photoSaver.saveVideo(at: item.fileURL, fileName: item.fileURL.lastPathComponent)
                }
                triggerSuccessHaptic()
                showToast("已再次保存到系统相册")
            } catch let error as X2GIFError {
                errorMessage = error.localizedDescription
                showPermissionSettingsButton = (error == .photoPermissionDenied)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Local Video to GIF Tab

    func convertPickedLocalVideo(at videoURL: URL, displayName: String) {
        isConvertingLocalVideo = true
        localVideoError = nil
        localVideoProgress = 0.05
        localVideoStageText = "正在读取视频并按“\(selectedPreset.title)”档位转换…"

        let preset = selectedPreset
        let identifier = UUID().uuidString.prefix(8).lowercased()

        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.pipeline.convertLocalVideoToGIFAndSave(
                    videoURL: videoURL,
                    identifier: String(identifier),
                    preset: preset,
                    maxDurationSeconds: 10.0,
                    title: displayName,
                    saveToPhotos: true,
                    recordHistory: true,
                    onProgress: { [weak self] p in
                        Task { @MainActor [weak self] in
                            self?.localVideoProgress = p
                            let pct = Int((p * 100).rounded())
                            self?.localVideoStageText = "正在转换并适配微信大小 (\(pct)%)…"
                        }
                    }
                )
                self.localVideoResult = result
                self.isConvertingLocalVideo = false
                self.localVideoProgress = 1.0
                self.history = await HistoryStore.shared.loadItems()
                self.triggerSuccessHaptic()
                self.showToast("GIF 已自动保存到相册 (\(result.formattedFileSize))")
            } catch {
                self.isConvertingLocalVideo = false
                self.localVideoError = error.localizedDescription
            }
        }
    }

    func reconvertLocalVideoResult(to preset: GIFExportPreset) {
        guard let current = localVideoResult, !isConvertingLocalVideo else { return }
        selectedPreset = preset
        convertPickedLocalVideo(at: current.sourceVideoURL, displayName: "相册视频")
    }

    // MARK: - History Actions

    func saveHistoryItemAgain(_ item: SavedHistoryItem) {
        let url = HistoryStore.shared.fileURL(for: item.fileName)
        Task {
            do {
                switch item.outputKind {
                case .gif:
                    try await photoSaver.saveGIF(at: url, fileName: item.fileName)
                case .video:
                    try await photoSaver.saveVideo(at: url, fileName: item.fileName)
                }
                triggerSuccessHaptic()
                showToast("已重新保存到系统相册")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func reconvertHistoryItem(_ item: SavedHistoryItem, to preset: GIFExportPreset) {
        guard let sourceName = item.sourceVideoFileName else { return }
        let sourceURL = HistoryStore.shared.fileURL(for: sourceName)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            showToast("原始视频缓存已被系统清理，请重新粘贴链接。")
            return
        }

        Task {
            do {
                let result = try await pipeline.convertLocalVideoToGIFAndSave(
                    videoURL: sourceURL,
                    identifier: item.tweetID + "_" + UUID().uuidString.prefix(4),
                    preset: preset,
                    maxDurationSeconds: 15.0,
                    title: item.tweetText.isEmpty ? "重新转换 GIF" : item.tweetText,
                    saveToPhotos: true,
                    recordHistory: true,
                    onProgress: { _ in }
                )
                self.history = await HistoryStore.shared.loadItems()
                if let updated = self.history.first {
                    self.inspectingHistoryItem = updated
                }
                triggerSuccessHaptic()
                showToast("已按\(preset.title)重转并保存 (\(result.formattedFileSize))")
            } catch {
                showToast("重转失败：\(error.localizedDescription)")
            }
        }
    }

    func deleteHistoryItem(_ item: SavedHistoryItem) {
        Task {
            history = await HistoryStore.shared.delete(item)
            if inspectingHistoryItem?.id == item.id {
                inspectingHistoryItem = nil
            }
        }
    }

    func clearAllHistory() {
        Task {
            await HistoryStore.shared.clearAll()
            history = []
        }
    }

    func signOutX() {
        Task {
            await XWebSessionService.shared.signOut()
            isXSignedIn = false
            showToast("已退出 X 账号并清除本地 Cookie")
        }
    }

    func openSystemSettings() {
        #if canImport(UIKit)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        #endif
    }

    // MARK: - Helpers

    private func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if self.toastMessage == message {
                self.toastMessage = nil
            }
        }
    }

    private func triggerSuccessHaptic() {
        #if canImport(UIKit)
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
        #endif
    }
}
