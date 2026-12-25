@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct VideoToGIFConverter: Sendable {
    private struct PlannedFrame: Sendable {
        let pts: Double
        let delay: Double
    }

    /// Converts a local video file into a true looping animated GIF.
    /// Automatically steps down resolution & FPS when `preset.maxFileSizeBytes` is set so the GIF fits WeChat limits.
    func convert(
        videoURL: URL,
        preset: GIFExportPreset,
        maxDurationSeconds: Double = 10.0,
        outputURL: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> ConvertedGIFResult {
        try Task.checkCancellation()

        let asset = AVURLAsset(url: videoURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw X2GIFError.conversionFailed("视频文件中未找到画面轨道。")
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let rawDuration = try await asset.load(.duration)
        let totalDurationSeconds = max(0, CMTimeGetSeconds(rawDuration))
        let nominalFrameRate = try await videoTrack.load(.nominalFrameRate)

        let transformedRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let displaySize = CGSize(
            width: abs(transformedRect.width),
            height: abs(transformedRect.height)
        )

        guard displaySize.width > 0, displaySize.height > 0 else {
            throw X2GIFError.conversionFailed("无法读取视频分辨率。")
        }

        let ladder = preset.compressionLadder
        let limitBytes = preset.maxFileSizeBytes
        let outputDirectory = outputURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        var lastResult: ConvertedGIFResult?

        for (attemptIndex, tier) in ladder.enumerated() {
            try Task.checkCancellation()

            let maxSide = max(displaySize.width, displaySize.height)
            let scale: CGFloat = maxSide > tier.maxDimension ? (tier.maxDimension / maxSide) : 1.0
            let expectedWidth = max(2, Int((displaySize.width * scale).rounded()))
            let expectedHeight = max(2, Int((displaySize.height * scale).rounded()))

            let (plannedFrames, truncated) = try planFrames(
                asset: asset,
                videoTrack: videoTrack,
                targetFPS: tier.fps,
                maxDurationSeconds: maxDurationSeconds,
                nominalFrameRate: Double(nominalFrameRate),
                totalDuration: totalDurationSeconds
            )

            guard !plannedFrames.isEmpty else {
                throw X2GIFError.conversionFailed("无法提取视频帧。")
            }

            let tempOutputURL = outputDirectory.appendingPathComponent("tmp_\(UUID().uuidString).gif")
            let baseProgress = attemptIndex == 0 ? 0.0 : 0.72
            let spanProgress = attemptIndex == 0 ? 0.72 : 0.23

            let written = try decodeAndWriteGIF(
                asset: asset,
                videoTrack: videoTrack,
                preferredTransform: preferredTransform,
                scale: scale,
                plannedFrames: plannedFrames,
                outputURL: tempOutputURL,
                progress: { p in
                    progress(min(0.96, baseProgress + p * spanProgress))
                }
            )

            let attrs = try FileManager.default.attributesOfItem(atPath: tempOutputURL.path)
            let fileSize = (attrs[.size] as? Int64) ?? 0

            let candidate = ConvertedGIFResult(
                fileURL: outputURL,
                fileSizeBytes: fileSize,
                width: written.width > 0 ? written.width : expectedWidth,
                height: written.height > 0 ? written.height : expectedHeight,
                frameCount: written.frameCount,
                duration: written.totalDuration,
                preset: preset,
                truncated: truncated,
                compressedToFitLimit: attemptIndex > 0
            )

            let fitsLimit = limitBytes.map { fileSize <= $0 } ?? true
            let isLastAttempt = attemptIndex == ladder.count - 1

            if fitsLimit || isLastAttempt {
                if FileManager.default.fileExists(atPath: outputURL.path) {
                    try? FileManager.default.removeItem(at: outputURL)
                }
                try FileManager.default.moveItem(at: tempOutputURL, to: outputURL)
                progress(1.0)
                return candidate
            } else {
                // Exceeds WeChat target size — discard and step down to next tier automatically
                try? FileManager.default.removeItem(at: tempOutputURL)
                lastResult = candidate
            }
        }

        if let lastResult {
            return lastResult
        }
        throw X2GIFError.conversionFailed("无法完成 GIF 转换。")
    }

    // MARK: - Pass 1: Fast Timestamp Scan

    private func planFrames(
        asset: AVURLAsset,
        videoTrack: AVAssetTrack,
        targetFPS: Double,
        maxDurationSeconds: Double,
        nominalFrameRate: Double,
        totalDuration: Double
    ) throws -> ([PlannedFrame], Bool) {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw X2GIFError.conversionFailed("无法初始化视频时间轴读取器。")
        }
        reader.add(output)

        guard reader.startReading() else {
            throw X2GIFError.conversionFailed(reader.error?.localizedDescription ?? "无法读取视频帧时间。")
        }

        var rawTimestamps: [Double] = []
        rawTimestamps.reserveCapacity(256)

        while let sample = output.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            if pts.isValid && pts.isNumeric {
                rawTimestamps.append(CMTimeGetSeconds(pts))
            }
        }

        reader.cancelReading()

        guard !rawTimestamps.isEmpty else {
            return ([], false)
        }

        // Compressed H.264/HEVC samples may arrive in decode order; sort into presentation order.
        rawTimestamps.sort()
        let firstPTS = rawTimestamps[0]
        let fullSpan = (rawTimestamps.last ?? firstPTS) - firstPTS
        let truncated = fullSpan > maxDurationSeconds + 0.25 || totalDuration > maxDurationSeconds + 0.25

        let minInterval = 1.0 / targetFPS
        var selectedPTS: [Double] = []
        var lastKept = -Double.greatestFiniteMagnitude

        for pts in rawTimestamps {
            let elapsed = pts - firstPTS
            if elapsed > maxDurationSeconds {
                break
            }
            if selectedPTS.isEmpty || (pts - lastKept) >= (minInterval - 0.002) {
                selectedPTS.append(pts)
                lastKept = pts
            }
        }

        guard !selectedPTS.isEmpty else {
            return ([], truncated)
        }

        let fallbackFrameDuration: Double
        if nominalFrameRate > 1 {
            fallbackFrameDuration = max(1.0 / targetFPS, 1.0 / nominalFrameRate)
        } else {
            fallbackFrameDuration = 1.0 / targetFPS
        }

        var planned: [PlannedFrame] = []
        planned.reserveCapacity(selectedPTS.count)

        for i in 0..<selectedPTS.count {
            let delay: Double
            if i + 1 < selectedPTS.count {
                delay = clampGIFDelay(selectedPTS[i + 1] - selectedPTS[i])
            } else if i > 0 {
                delay = clampGIFDelay(selectedPTS[i] - selectedPTS[i - 1])
            } else {
                delay = clampGIFDelay(fallbackFrameDuration)
            }
            planned.append(PlannedFrame(pts: selectedPTS[i], delay: delay))
        }

        return (planned, truncated)
    }

    // MARK: - Pass 2: Decode & Encode GIF

    private func decodeAndWriteGIF(
        asset: AVURLAsset,
        videoTrack: AVAssetTrack,
        preferredTransform: CGAffineTransform,
        scale: CGFloat,
        plannedFrames: [PlannedFrame],
        outputURL: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) throws -> (width: Int, height: Int, frameCount: Int, totalDuration: Double) {
        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: outputSettings)
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else {
            throw X2GIFError.conversionFailed("无法初始化视频解码器。")
        }
        reader.add(trackOutput)

        guard reader.startReading() else {
            throw X2GIFError.conversionFailed(reader.error?.localizedDescription ?? "视频解码启动失败。")
        }

        guard let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.gif.identifier as CFString,
            plannedFrames.count,
            nil
        ) else {
            reader.cancelReading()
            throw X2GIFError.conversionFailed("无法创建 GIF 写入目标。")
        }

        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0
            ]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

        let ciContext = CIContext(options: [
            .useSoftwareRenderer: false,
            .cacheIntermediates: false
        ])

        var nextPlanIndex = 0
        var lastWrittenImage: CGImage?
        var actualWidth = 0
        var actualHeight = 0
        var totalDelay = 0.0
        let totalCount = plannedFrames.count

        while nextPlanIndex < totalCount {
            if Task.isCancelled {
                reader.cancelReading()
                try? FileManager.default.removeItem(at: outputURL)
                throw CancellationError()
            }

            guard let sampleBuffer = trackOutput.copyNextSampleBuffer() else {
                break
            }

            let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            let targetFrame = plannedFrames[nextPlanIndex]

            if pts + 0.002 < targetFrame.pts {
                continue
            }

            var chosenDelay = targetFrame.delay
            while nextPlanIndex + 1 < totalCount && pts + 0.002 >= plannedFrames[nextPlanIndex + 1].pts {
                chosenDelay = plannedFrames[nextPlanIndex].delay
                nextPlanIndex += 1
            }

            autoreleasepool {
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
                guard let cgImage = renderCGImage(
                    from: pixelBuffer,
                    preferredTransform: preferredTransform,
                    scale: scale,
                    context: ciContext
                ) else { return }

                actualWidth = cgImage.width
                actualHeight = cgImage.height
                lastWrittenImage = cgImage

                let delay = clampGIFDelay(chosenDelay)
                let frameProps: [CFString: Any] = [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFDelayTime: delay,
                        kCGImagePropertyGIFUnclampedDelayTime: delay
                    ]
                ]
                CGImageDestinationAddImage(destination, cgImage, frameProps as CFDictionary)
                totalDelay += delay
            }

            nextPlanIndex += 1
            progress(min(0.98, Double(nextPlanIndex) / Double(totalCount)))
        }

        reader.cancelReading()

        // Ensure CGImageDestination gets the exact count it expects
        if nextPlanIndex < totalCount, let fallbackImage = lastWrittenImage {
            let paddingDelay = 0.02
            let frameProps: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: paddingDelay,
                    kCGImagePropertyGIFUnclampedDelayTime: paddingDelay
                ]
            ]
            while nextPlanIndex < totalCount {
                CGImageDestinationAddImage(destination, fallbackImage, frameProps as CFDictionary)
                totalDelay += paddingDelay
                nextPlanIndex += 1
            }
        }

        guard nextPlanIndex > 0 else {
            try? FileManager.default.removeItem(at: outputURL)
            throw X2GIFError.conversionFailed("未能解码任何有效视频帧。")
        }

        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: outputURL)
            throw X2GIFError.conversionFailed("生成 GIF 文件时写入失败。")
        }

        return (actualWidth, actualHeight, nextPlanIndex, totalDelay)
    }

    private func renderCGImage(
        from pixelBuffer: CVPixelBuffer,
        preferredTransform: CGAffineTransform,
        scale: CGFloat,
        context: CIContext
    ) -> CGImage? {
        var image = CIImage(cvPixelBuffer: pixelBuffer)

        if !preferredTransform.isIdentity {
            let oriented = image.transformed(by: preferredTransform.ciRotationTransform())
            image = oriented.transformed(by: CGAffineTransform(
                translationX: -oriented.extent.origin.x,
                y: -oriented.extent.origin.y
            ))
        }

        if scale < 0.999 {
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }

        let extent = image.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        return context.createCGImage(image, from: extent)
    }

    private func clampGIFDelay(_ rawDelay: Double) -> Double {
        let clamped = min(max(rawDelay, 0.02), 2.0)
        return (clamped * 100.0).rounded() / 100.0
    }
}

private extension CGAffineTransform {
    func ciRotationTransform() -> CGAffineTransform {
        let angle = atan2(b, a)
        let degrees = Int((angle * 180 / .pi).rounded())
        let normalized = ((degrees % 360) + 360) % 360

        switch normalized {
        case 90:
            return CGAffineTransform(rotationAngle: -.pi / 2)
        case 180:
            return CGAffineTransform(rotationAngle: .pi)
        case 270:
            return CGAffineTransform(rotationAngle: .pi / 2)
        default:
            return .identity
        }
    }
}
