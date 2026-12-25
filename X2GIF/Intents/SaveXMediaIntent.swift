import AppIntents
import Foundation

enum GIFPresetAppEnum: String, AppEnum {
    case wechatSticker
    case wechatChat
    case original

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "微信 GIF 体积档位")
    }

    static var caseDisplayRepresentations: [GIFPresetAppEnum: DisplayRepresentation] {
        [
            .wechatSticker: DisplayRepresentation(title: "微信表情 (≤1MB)"),
            .wechatChat: DisplayRepresentation(title: "微信聊天 (≤5MB)"),
            .original: DisplayRepresentation(title: "原画 (不限大小)")
        ]
    }

    var exportPreset: GIFExportPreset {
        switch self {
        case .wechatSticker: return .wechatSticker
        case .wechatChat: return .wechatChat
        case .original: return .original
        }
    }
}

struct SaveXMediaIntent: AppIntent {
    static let title: LocalizedStringResource = "保存 X 动图/视频到相册"
    static let description = IntentDescription(
        "自动识别 X (Twitter) 帖子链接，将 GIF 转为微信兼容动图、视频保持高清 MP4，并全部直接保存到系统相册。"
    )
    static let openAppWhenRun: Bool = false

    @Parameter(title: "X 链接或分享文本", description: "粘贴 X 帖子链接（支持含文字的分享内容或 t.co 短链）")
    var linkText: String

    @Parameter(title: "GIF 体积档位", default: .wechatSticker)
    var preset: GIFPresetAppEnum

    static var parameterSummary: some ParameterSummary {
        Summary("保存 \(\.$linkText) 中的 GIF / 视频到相册（档位：\(\.$preset)）")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let pipeline = XMediaPipeline()
        let summary = try await pipeline.processAndSaveAll(
            rawLinkText: linkText,
            preset: preset.exportPreset,
            webFallback: nil,
            recordHistory: true,
            onStage: { _ in }
        )

        let message = summary.summaryMessage
        return .result(value: message, dialog: IntentDialog(stringLiteral: message))
    }
}

struct X2GIFAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SaveXMediaIntent(),
            phrases: [
                "用 \(.applicationName) 保存 X GIF",
                "使用 \(.applicationName) 保存推文动图"
            ],
            shortTitle: "保存 X 动图/视频",
            systemImageName: "sparkles.rectangle.stack"
        )
    }
}
