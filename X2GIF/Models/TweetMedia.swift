import Foundation

enum X2GIFError: LocalizedError, Sendable, Equatable {
    case invalidURL
    case shortLinkResolutionFailed
    case tweetNotFound
    case tweetRequiresLogin
    case noAnimatedMedia
    case networkFailure(String)
    case downloadFailed(String)
    case conversionFailed(String)
    case photoPermissionDenied
    case photoSaveFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "未识别到有效的 X (Twitter) 帖子链接，请检查后重试。"
        case .shortLinkResolutionFailed:
            return "无法展开短链接，请尝试复制完整的 x.com 帖子链接。"
        case .tweetNotFound:
            return "未找到该帖子，可能是帖子已删除、受保护或需要登录查看。"
        case .tweetRequiresLogin:
            return "该帖子可能是私密或年龄受限内容，请在右上角“X 账号”中登录后重试。"
        case .noAnimatedMedia:
            return "这条帖子中不包含 GIF 或视频内容。"
        case .networkFailure(let detail):
            return "网络请求失败：\(detail)"
        case .downloadFailed(let detail):
            return "下载媒体文件失败：\(detail)"
        case .conversionFailed(let detail):
            return "GIF 转换失败：\(detail)"
        case .photoPermissionDenied:
            return "没有相册写入权限，请在系统“设置”中允许 X2GIF 添加照片。"
        case .photoSaveFailed(let detail):
            return "保存到相册失败：\(detail)"
        }
    }
}

struct TweetMediaItem: Identifiable, Sendable, Equatable, Hashable {
    enum Kind: String, Codable, Sendable, Equatable, Hashable {
        case gif
        case video

        var badgeText: String {
            switch self {
            case .gif: return "GIF"
            case .video: return "视频"
            }
        }
    }

    let id: String
    let kind: Kind
    let videoURL: URL
    let thumbnailURL: URL?
    let width: Int
    let height: Int
    let durationSeconds: Double?
}

struct ResolvedTweet: Sendable, Equatable {
    let id: String
    let url: URL
    let authorName: String
    let authorHandle: String
    let authorAvatarURL: URL?
    let text: String
    let mediaItems: [TweetMediaItem]
    let preferredMediaIndex: Int
}

/// WeChat-friendly adaptive GIF compression presets.
enum GIFExportPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    /// ≤ 1 MB: auto-plays in WeChat chat and can be added as custom WeChat sticker.
    case wechatSticker
    /// ≤ 5 MB: higher clarity for WeChat chat sharing.
    case wechatChat
    /// Uncapped size up to 720px / 20fps.
    case original

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wechatSticker: return "微信表情"
        case .wechatChat: return "微信聊天"
        case .original: return "原画"
        }
    }

    var badgeText: String {
        switch self {
        case .wechatSticker: return "≤1MB"
        case .wechatChat: return "≤5MB"
        case .original: return "不限大小"
        }
    }

    var subtitle: String {
        switch self {
        case .wechatSticker: return "≤1MB · 自动播放 / 可加表情"
        case .wechatChat: return "≤5MB · 高清动图可直发"
        case .original: return "≤720px · 20fps 原画质"
        }
    }

    /// Safe target size ceiling in bytes (leaves slight headroom under WeChat limits).
    var maxFileSizeBytes: Int64? {
        switch self {
        case .wechatSticker: return 980 * 1024          // ~0.96 MB < 1 MB
        case .wechatChat: return 4_900 * 1024           // ~4.78 MB < 5 MB
        case .original: return nil
        }
    }

    /// Progressive quality ladder (maxDimension, targetFPS).
    /// Prioritizes keeping pixel dimensions large enough for WeChat's full GIF bubble width (≥320–360px)
    /// by lowering FPS first before shrinking resolution.
    var compressionLadder: [(maxDimension: CGFloat, fps: Double)] {
        switch self {
        case .wechatSticker:
            return [
                (400, 14),
                (380, 11),
                (360, 9),
                (340, 7),
                (320, 6),
                (260, 6),
                (200, 6)
            ]
        case .wechatChat:
            return [
                (560, 18),
                (480, 15),
                (440, 12),
                (380, 10),
                (340, 8)
            ]
        case .original:
            return [
                (720, 20)
            ]
        }
    }

    var maxDimension: CGFloat {
        compressionLadder[0].maxDimension
    }

    var targetFPS: Double {
        compressionLadder[0].fps
    }
}

struct ConvertedGIFResult: Sendable, Equatable {
    let fileURL: URL
    let fileSizeBytes: Int64
    let width: Int
    let height: Int
    let frameCount: Int
    let duration: Double
    let preset: GIFExportPreset
    let truncated: Bool
    let compressedToFitLimit: Bool

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    var formattedDimensions: String {
        "\(width) × \(height)"
    }

    var fitsWeChatSticker: Bool {
        fileSizeBytes <= 1_024 * 1_024
    }

    var fitsWeChatChat: Bool {
        fileSizeBytes <= 5 * 1_024 * 1_024
    }
}

enum SavedMediaOutputKind: String, Codable, Sendable, Equatable {
    case gif
    case video

    var displayLabel: String {
        switch self {
        case .gif: return "GIF 动图"
        case .video: return "MP4 视频"
        }
    }
}

struct ProcessedMediaResult: Identifiable, Sendable, Equatable {
    let id: String
    let outputKind: SavedMediaOutputKind
    let fileURL: URL
    let sourceVideoURL: URL
    let fileSizeBytes: Int64
    let width: Int
    let height: Int
    let frameCount: Int?
    let duration: Double
    let preset: GIFExportPreset?
    let truncated: Bool
    let savedToPhotos: Bool

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    var formattedDimensions: String {
        "\(width) × \(height)"
    }
}

struct SavedHistoryItem: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    let tweetID: String
    let sourceURLString: String
    let authorName: String
    let authorHandle: String
    let tweetText: String
    let outputKind: SavedMediaOutputKind
    let fileName: String
    let sourceVideoFileName: String?
    let width: Int
    let height: Int
    let fileSizeBytes: Int64
    let frameCount: Int?
    let preset: GIFExportPreset?
    let createdAt: Date

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    var formattedDimensions: String {
        "\(width) × \(height)"
    }
}

enum AppSharedSettings {
    static let appGroupID = "group.com.x2gif.shared"
    static let presetKey = "x2gif.selectedPreset"
    static let autoDetectClipboardKey = "x2gif.autoDetectClipboard"
    static let lastAutoProcessedTextKey = "x2gif.lastAutoProcessedText"
    static let lastAutoProcessedTweetIDKey = "x2gif.lastAutoProcessedTweetID"

    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    static var lastAutoProcessedText: String? {
        get { defaults.string(forKey: lastAutoProcessedTextKey) ?? UserDefaults.standard.string(forKey: lastAutoProcessedTextKey) }
        set {
            defaults.set(newValue, forKey: lastAutoProcessedTextKey)
            UserDefaults.standard.set(newValue, forKey: lastAutoProcessedTextKey)
        }
    }

    static var lastAutoProcessedTweetID: String? {
        get { defaults.string(forKey: lastAutoProcessedTweetIDKey) ?? UserDefaults.standard.string(forKey: lastAutoProcessedTweetIDKey) }
        set {
            defaults.set(newValue, forKey: lastAutoProcessedTweetIDKey)
            UserDefaults.standard.set(newValue, forKey: lastAutoProcessedTweetIDKey)
        }
    }

    static var selectedPreset: GIFExportPreset {
        get {
            guard let raw = defaults.string(forKey: presetKey),
                  let preset = GIFExportPreset(rawValue: raw) else {
                return .wechatSticker
            }
            return preset
        }
        set {
            defaults.set(newValue.rawValue, forKey: presetKey)
            UserDefaults.standard.set(newValue.rawValue, forKey: presetKey)
        }
    }

    static var autoDetectClipboard: Bool {
        get {
            if defaults.object(forKey: autoDetectClipboardKey) == nil {
                return true
            }
            return defaults.bool(forKey: autoDetectClipboardKey)
        }
        set {
            defaults.set(newValue, forKey: autoDetectClipboardKey)
            UserDefaults.standard.set(newValue, forKey: autoDetectClipboardKey)
        }
    }
}
