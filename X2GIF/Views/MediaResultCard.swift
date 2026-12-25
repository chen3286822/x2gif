import AVKit
import SwiftUI

struct MediaResultCard: View {
    let result: ProcessedMediaResult
    let onSaveAgain: () -> Void
    let onReconvert: (GIFExportPreset) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Media Preview
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.secondary.opacity(0.10))

                Group {
                    switch result.outputKind {
                    case .gif:
                        AnimatedGIFView(url: result.fileURL)
                    case .video:
                        LoopingVideoPreview(url: result.fileURL)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 190, maxHeight: 320)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                // Top-left type badge
                HStack(spacing: 6) {
                    Label(
                        result.outputKind.displayLabel,
                        systemImage: result.outputKind == .gif ? "sparkles.rectangle.stack" : "film"
                    )
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())

                    if result.savedToPhotos {
                        Label("已存相册", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                }
                .padding(10)
            }

            // Metadata & WeChat Compatibility Badges
            FlowBadgeRow(result: result)

            if result.truncated {
                Label("原视频超过时长上限，已自动截取前段生成 GIF。", systemImage: "scissors")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Action Buttons
            HStack(spacing: 10) {
                ShareLink(item: result.fileURL) {
                    Label("转发 / 微信", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

                Menu {
                    ForEach(GIFExportPreset.allCases) { preset in
                        Button {
                            onReconvert(preset)
                        } label: {
                            Label(
                                "\(preset.title) (\(preset.badgeText))",
                                systemImage: result.preset == preset ? "checkmark" : "wand.and.stars"
                            )
                        }
                    }
                } label: {
                    Label(
                        result.outputKind == .video ? "转为微信 GIF" : "换档重转",
                        systemImage: "slider.horizontal.3"
                    )
                    .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)

                Button {
                    onSaveAgain()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .help("再次保存到系统相册")
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.background)
                .shadow(color: .black.opacity(0.06), radius: 12, x: 0, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}

private struct FlowBadgeRow: View {
    let result: ProcessedMediaResult

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                metaPill(result.formattedDimensions, icon: "aspectratio")
                metaPill(result.formattedFileSize, icon: "doc")

                if let frames = result.frameCount {
                    metaPill("\(frames) 帧", icon: "square.stack.3d.down.right")
                }

                if result.outputKind == .gif {
                    wechatCompatibilityPill(fileSizeBytes: result.fileSizeBytes)
                }
            }
        }
    }

    private func metaPill(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.secondary.opacity(0.10), in: Capsule())
    }

    @ViewBuilder
    private func wechatCompatibilityPill(fileSizeBytes: Int64) -> some View {
        if fileSizeBytes <= 1_024 * 1_024 {
            Label("微信表情可用 (≤1MB)", systemImage: "checkmark.seal.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.green.opacity(0.12), in: Capsule())
        } else if fileSizeBytes <= 5 * 1_024 * 1_024 {
            Label("微信聊天可直发 (≤5MB)", systemImage: "message.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.blue)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.blue.opacity(0.12), in: Capsule())
        } else {
            Label("较大 (>5MB，微信建议压缩)", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.orange)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.12), in: Capsule())
        }
    }
}

struct LoopingVideoPreview: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        Group {
            if let player {
                VideoPlayer(player: player)
            } else {
                ProgressView()
            }
        }
        .onAppear {
            let avPlayer = AVPlayer(url: url)
            avPlayer.isMuted = false
            self.player = avPlayer
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }
}
