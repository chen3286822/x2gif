import CoreGraphics
import ImageIO
import SwiftUI

/// Cross-platform (iOS + macOS) live animated GIF renderer backed by ImageIO with accurate per-frame timing.
struct AnimatedGIFView: View {
    let url: URL

    @State private var frames: [(image: CGImage, delay: Double)] = []
    @State private var currentIndex: Int = 0
    @State private var loadFailed: Bool = false

    var body: some View {
        ZStack {
            if let current = frames[safe: currentIndex] {
                Image(decorative: current.image, scale: 1.0)
                    .resizable()
                    .scaledToFit()
            } else if loadFailed {
                ContentUnavailableView(
                    "无法预览 GIF",
                    systemImage: "photo.badge.exclamationmark"
                )
            } else {
                ProgressView()
            }
        }
        .task(id: url) {
            await loadAndAnimate()
        }
    }

    private func loadAndAnimate() async {
        loadFailed = false
        currentIndex = 0

        let decoded: [(image: CGImage, delay: Double)] = await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                return []
            }
            let count = CGImageSourceGetCount(source)
            guard count > 0 else { return [] }

            var result: [(CGImage, Double)] = []
            result.reserveCapacity(count)

            for idx in 0..<count {
                if Task.isCancelled { return [] }
                guard let cgImage = CGImageSourceCreateImageAtIndex(source, idx, nil) else { continue }
                let delay = Self.frameDelay(source: source, index: idx)
                result.append((cgImage, delay))
            }
            return result
        }.value

        if Task.isCancelled { return }

        guard !decoded.isEmpty else {
            loadFailed = true
            return
        }

        frames = decoded
        guard decoded.count > 1 else { return }

        var idx = 0
        while !Task.isCancelled {
            currentIndex = idx
            let delay = max(0.02, decoded[idx].delay)
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            idx = (idx + 1) % decoded.count
        }
    }

    private nonisolated static func frameDelay(source: CGImageSource, index: Int) -> Double {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let gifProps = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] else {
            return 0.08
        }
        if let unclamped = gifProps[kCGImagePropertyGIFUnclampedDelayTime] as? Double, unclamped > 0.01 {
            return unclamped
        }
        if let clamped = gifProps[kCGImagePropertyGIFDelayTime] as? Double, clamped > 0.01 {
            return clamped
        }
        return 0.08
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
