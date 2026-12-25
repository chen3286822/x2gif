@preconcurrency import AVFoundation
import Foundation

struct BatchSaveSummary: Sendable, Equatable {
    let tweet: ResolvedTweet
    let results: [ProcessedMediaResult]

    var gifCount: Int { results.filter { $0.outputKind == .gif }.count }
    var videoCount: Int { results.filter { $0.outputKind == .video }.count }

    var summaryMessage: String {
        switch (gifCount, videoCount) {
        case (let g, 0) where g > 0:
            return g == 1 ? "已自动保存 1 个 GIF 到相册" : "已自动保存 \(g) 个 GIF 到相册"
        case (0, let v) where v > 0:
            return v == 1 ? "已自动保存 1 个视频到相册" : "已自动保存 \(v) 个视频到相册"
        case (let g, let v) where g > 0 && v > 0:
            return "已自动保存 \(g) 个 GIF 和 \(v) 个视频到相册"
        default:
            return "处理完成"
        }
    }
}

enum PipelineStage: Sendable, Equatable {
    case parsingLink
    case fetchingTweet
    case downloading(index: Int, total: Int, progress: Double)
    case convertingGIF(index: Int, total: Int, progress: Double)
    case savingToPhotos(index: Int, total: Int)

    var descriptionText: String {
        switch self {
        case .parsingLink:
            return "正在识别 X 链接…"
        case .fetchingTweet:
            return "正在获取推文媒体信息…"
        case .downloading(let index, let total, let p):
            let pct = Int((p * 100).rounded())
            return total > 1 ? "正在下载第 \(index)/\(total) 项 (\(pct)%)…" : "正在下载媒体 (\(pct)%)…"
        case .convertingGIF(let index, let total, let p):
            let pct = Int((p * 100).rounded())
            return total > 1 ? "正在转换第 \(index)/\(total) 个 GIF (\(pct)%)…" : "正在转换并压缩 GIF (\(pct)%)…"
        case .savingToPhotos(let index, let total):
            return total > 1 ? "正在保存第 \(index)/\(total) 项到相册…" : "正在保存到系统相册…"
        }
    }

    var overallProgress: Double {
        switch self {
        case .parsingLink: return 0.08
        case .fetchingTweet: return 0.18
        case .downloading(let idx, let total, let p):
            let base = 0.20 + (Double(idx - 1) / Double(max(total, 1))) * 0.75
            let span = 0.75 / Double(max(total, 1))
            return base + p * span * 0.40
        case .convertingGIF(let idx, let total, let p):
            let base = 0.20 + (Double(idx - 1) / Double(max(total, 1))) * 0.75
            let span = 0.75 / Double(max(total, 1))
            return base + span * (0.40 + p * 0.48)
        case .savingToPhotos(let idx, let total):
            let base = 0.20 + (Double(idx - 1) / Double(max(total, 1))) * 0.75
            let span = 0.75 / Double(max(total, 1))
            return base + span * 0.94
        }
    }
}

struct XMediaPipeline: Sendable {
    private let tweetService: XTweetService
    private let converter: VideoToGIFConverter
    private let photoSaver: PhotoLibrarySaver

    init(
        tweetService: XTweetService = XTweetService(),
        converter: VideoToGIFConverter = VideoToGIFConverter(),
        photoSaver: PhotoLibrarySaver = PhotoLibrarySaver()
    ) {
        self.tweetService = tweetService
        self.converter = converter
        self.photoSaver = photoSaver
    }

    /// Full automated flow: parse X link -> fetch media -> convert GIFs / keep Videos -> save ALL to Photos.
    func processAndSaveAll(
        rawLinkText: String,
        preset: GIFExportPreset,
        webFallback: (@Sendable (ParsedXLink) async throws -> ResolvedTweet)? = nil,
        recordHistory: Bool = true,
        onStage: @escaping @Sendable (PipelineStage) -> Void
    ) async throws -> BatchSaveSummary {
        onStage(.parsingLink)
        let parsed = try await XLinkParser.resolveIfNeeded(rawLinkText)

        onStage(.fetchingTweet)
        let tweet: ResolvedTweet
        do {
            tweet = try await tweetService.fetchTweet(for: parsed)
        } catch let error as X2GIFError {
            if let webFallback, (error == .tweetNotFound || error == .noAnimatedMedia) {
                tweet = try await webFallback(parsed)
            } else {
                throw error
            }
        }

        guard !tweet.mediaItems.isEmpty else {
            throw X2GIFError.noAnimatedMedia
        }

        let total = tweet.mediaItems.count
        var processedResults: [ProcessedMediaResult] = []
        processedResults.reserveCapacity(total)

        for (zeroIndex, item) in tweet.mediaItems.enumerated() {
            try Task.checkCancellation()
            let displayIndex = zeroIndex + 1

            let downloadedVideoURL = try await tweetService.downloadVideo(
                from: item.videoURL,
                tweetID: tweet.id,
                mediaID: item.id,
                progress: { p in
                    onStage(.downloading(index: displayIndex, total: total, progress: p))
                }
            )

            // Persist a copy of source video in media cache so user can re-convert presets offline
            let cachedVideoURL = await HistoryStore.shared.videoOutputURL(tweetID: tweet.id, mediaID: item.id)
            if downloadedVideoURL != cachedVideoURL {
                if FileManager.default.fileExists(atPath: cachedVideoURL.path) {
                    try? FileManager.default.removeItem(at: cachedVideoURL)
                }
                try? FileManager.default.copyItem(at: downloadedVideoURL, to: cachedVideoURL)
            }
            let localVideoURL = FileManager.default.fileExists(atPath: cachedVideoURL.path) ? cachedVideoURL : downloadedVideoURL

            switch item.kind {
            case .gif:
                let gifURL = await HistoryStore.shared.gifOutputURL(
                    tweetID: tweet.id,
                    mediaID: item.id,
                    preset: preset
                )
                let converted = try await converter.convert(
                    videoURL: localVideoURL,
                    preset: preset,
                    maxDurationSeconds: 15.0,
                    outputURL: gifURL,
                    progress: { p in
                        onStage(.convertingGIF(index: displayIndex, total: total, progress: p))
                    }
                )

                onStage(.savingToPhotos(index: displayIndex, total: total))
                try await photoSaver.saveGIF(at: converted.fileURL, fileName: converted.fileURL.lastPathComponent)

                let result = ProcessedMediaResult(
                    id: item.id,
                    outputKind: .gif,
                    fileURL: converted.fileURL,
                    sourceVideoURL: localVideoURL,
                    fileSizeBytes: converted.fileSizeBytes,
                    width: converted.width,
                    height: converted.height,
                    frameCount: converted.frameCount,
                    duration: converted.duration,
                    preset: preset,
                    truncated: converted.truncated,
                    savedToPhotos: true
                )
                processedResults.append(result)

                if recordHistory {
                    let historyItem = SavedHistoryItem(
                        id: UUID(),
                        tweetID: tweet.id,
                        sourceURLString: tweet.url.absoluteString,
                        authorName: tweet.authorName,
                        authorHandle: tweet.authorHandle,
                        tweetText: tweet.text,
                        outputKind: .gif,
                        fileName: converted.fileURL.lastPathComponent,
                        sourceVideoFileName: localVideoURL.lastPathComponent,
                        width: converted.width,
                        height: converted.height,
                        fileSizeBytes: converted.fileSizeBytes,
                        frameCount: converted.frameCount,
                        preset: preset,
                        createdAt: Date()
                    )
                    _ = await HistoryStore.shared.record(historyItem)
                }

            case .video:
                onStage(.savingToPhotos(index: displayIndex, total: total))
                try await photoSaver.saveVideo(at: localVideoURL, fileName: localVideoURL.lastPathComponent)

                let attrs = try? FileManager.default.attributesOfItem(atPath: localVideoURL.path)
                let fileSize = (attrs?[.size] as? Int64) ?? 0
                let videoMetrics = await readVideoMetrics(at: localVideoURL, fallbackWidth: item.width, fallbackHeight: item.height, fallbackDuration: item.durationSeconds ?? 0)

                let result = ProcessedMediaResult(
                    id: item.id,
                    outputKind: .video,
                    fileURL: localVideoURL,
                    sourceVideoURL: localVideoURL,
                    fileSizeBytes: fileSize,
                    width: videoMetrics.width,
                    height: videoMetrics.height,
                    frameCount: nil,
                    duration: videoMetrics.duration,
                    preset: nil,
                    truncated: false,
                    savedToPhotos: true
                )
                processedResults.append(result)

                if recordHistory {
                    let historyItem = SavedHistoryItem(
                        id: UUID(),
                        tweetID: tweet.id,
                        sourceURLString: tweet.url.absoluteString,
                        authorName: tweet.authorName,
                        authorHandle: tweet.authorHandle,
                        tweetText: tweet.text,
                        outputKind: .video,
                        fileName: localVideoURL.lastPathComponent,
                        sourceVideoFileName: localVideoURL.lastPathComponent,
                        width: videoMetrics.width,
                        height: videoMetrics.height,
                        fileSizeBytes: fileSize,
                        frameCount: nil,
                        preset: nil,
                        createdAt: Date()
                    )
                    _ = await HistoryStore.shared.record(historyItem)
                }
            }
        }

        return BatchSaveSummary(tweet: tweet, results: processedResults)
    }

    /// Re-converts an already downloaded video into a GIF with a different WeChat preset and saves it to Photos.
    func convertLocalVideoToGIFAndSave(
        videoURL: URL,
        identifier: String,
        preset: GIFExportPreset,
        maxDurationSeconds: Double = 10.0,
        title: String,
        saveToPhotos: Bool = true,
        recordHistory: Bool = true,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> ProcessedMediaResult {
        let gifURL = await HistoryStore.shared.gifOutputURL(
            tweetID: "local",
            mediaID: identifier,
            preset: preset
        )

        let converted = try await converter.convert(
            videoURL: videoURL,
            preset: preset,
            maxDurationSeconds: maxDurationSeconds,
            outputURL: gifURL,
            progress: onProgress
        )

        if saveToPhotos {
            try await photoSaver.saveGIF(at: converted.fileURL, fileName: converted.fileURL.lastPathComponent)
        }

        let result = ProcessedMediaResult(
            id: identifier,
            outputKind: .gif,
            fileURL: converted.fileURL,
            sourceVideoURL: videoURL,
            fileSizeBytes: converted.fileSizeBytes,
            width: converted.width,
            height: converted.height,
            frameCount: converted.frameCount,
            duration: converted.duration,
            preset: preset,
            truncated: converted.truncated,
            savedToPhotos: saveToPhotos
        )

        if recordHistory {
            let cachedVideoURL = await HistoryStore.shared.videoOutputURL(tweetID: "local", mediaID: identifier)
            if videoURL != cachedVideoURL && !FileManager.default.fileExists(atPath: cachedVideoURL.path) {
                try? FileManager.default.copyItem(at: videoURL, to: cachedVideoURL)
            }

            let historyItem = SavedHistoryItem(
                id: UUID(),
                tweetID: "local",
                sourceURLString: "",
                authorName: "相册视频转 GIF",
                authorHandle: "local",
                tweetText: title,
                outputKind: .gif,
                fileName: converted.fileURL.lastPathComponent,
                sourceVideoFileName: cachedVideoURL.lastPathComponent,
                width: converted.width,
                height: converted.height,
                fileSizeBytes: converted.fileSizeBytes,
                frameCount: converted.frameCount,
                preset: preset,
                createdAt: Date()
            )
            _ = await HistoryStore.shared.record(historyItem)
        }

        return result
    }

    private func readVideoMetrics(
        at url: URL,
        fallbackWidth: Int,
        fallbackHeight: Int,
        fallbackDuration: Double
    ) async -> (width: Int, height: Int, duration: Double) {
        let asset = AVURLAsset(url: url)
        let duration = (try? await asset.load(.duration)).map { max(0, CMTimeGetSeconds($0)) } ?? fallbackDuration
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let natural = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            let rect = CGRect(origin: .zero, size: natural).applying(transform)
            return (max(1, Int(abs(rect.width).rounded())), max(1, Int(abs(rect.height).rounded())), duration)
        }
        return (fallbackWidth, fallbackHeight, duration)
    }
}
