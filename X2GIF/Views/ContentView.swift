import SwiftUI

struct ContentView: View {
    @Bindable var viewModel: X2GIFViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: AppTab = .xLink

    enum AppTab: Hashable {
        case xLink
        case videoToGIF
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                XLinkDownloaderView(viewModel: viewModel)
                    .navigationTitle("X2GIF")
                    .toolbar {
                        toolbarItems
                    }
            }
            .tabItem {
                Label("X 链接保存", systemImage: "link.badge.plus")
            }
            .tag(AppTab.xLink)

            NavigationStack {
                VideoToGIFTabView(viewModel: viewModel)
                    .navigationTitle("视频转 GIF")
                    .toolbar {
                        toolbarItems
                    }
            }
            .tabItem {
                Label("视频转 GIF", systemImage: "film.stack")
            }
            .tag(AppTab.videoToGIF)
        }
        .overlay(alignment: .top) {
            if let toast = viewModel.toastMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(toast)
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThickMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.14), radius: 12, x: 0, y: 6)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: viewModel.toastMessage)
        .sheet(isPresented: $viewModel.showLoginSheet) {
            XLoginSheetView(
                isSignedIn: $viewModel.isXSignedIn,
                onSignOut: { viewModel.signOutX() }
            )
        }
        .sheet(isPresented: $viewModel.showSettingsSheet) {
            SettingsSheetView(viewModel: viewModel)
        }
        .sheet(item: $viewModel.inspectingHistoryItem) { item in
            HistoryDetailSheet(
                item: item,
                onSaveAgain: { viewModel.saveHistoryItemAgain(item) },
                onReconvert: { preset in viewModel.reconvertHistoryItem(item, to: preset) },
                onDelete: { viewModel.deleteHistoryItem(item) }
            )
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                viewModel.checkClipboardIfNeeded()
                Task { await viewModel.refreshState() }
            }
        }
        .onAppear {
            viewModel.checkClipboardIfNeeded()
        }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .automatic) {
            Button {
                viewModel.showLoginSheet = true
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(viewModel.isXSignedIn ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 7, height: 7)
                    Text("X 账号")
                        .font(.subheadline)
                }
            }
            .help("登录 X 账号以解析私密或受限推文")
        }

        ToolbarItem(placement: .automatic) {
            Button {
                viewModel.showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape")
            }
            .help("设置与快捷指令说明")
        }
    }
}

// MARK: - X Link Main Tab View

private struct XLinkDownloaderView: View {
    @Bindable var viewModel: X2GIFViewModel

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                inputCard
                if viewModel.isProcessing {
                    progressCard
                }
                if let error = viewModel.errorMessage {
                    errorCard(error)
                }
                if let summary = viewModel.latestSummary {
                    latestResultSection(summary)
                }
                if !viewModel.history.isEmpty {
                    historySection
                } else if viewModel.latestSummary == nil && !viewModel.isProcessing {
                    emptyTipsCard
                }
            }
            .padding(16)
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("粘贴 X 链接，自动转存相册", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                if viewModel.autoDetectClipboard {
                    Text("自动填入剪贴板")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.12), in: Capsule())
                }
            }

            HStack(spacing: 8) {
                TextField("https://x.com/username/status/...", text: $viewModel.inputURL)
                    .textFieldStyle(.plain)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit {
                        viewModel.processAndSaveCurrentInput()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if !viewModel.inputURL.isEmpty {
                    Button {
                        viewModel.inputURL = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            // WeChat GIF Size Preset Selector
            VStack(alignment: .leading, spacing: 6) {
                Picker("GIF 档位", selection: $viewModel.selectedPreset) {
                    ForEach(GIFExportPreset.allCases) { preset in
                        Text("\(preset.title) \(preset.badgeText)").tag(preset)
                    }
                }
                .pickerStyle(.segmented)

                Text("X 动图自动转 GIF（\(viewModel.selectedPreset.subtitle)），X 视频自动保存高清 MP4。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                PasteButton(payloadType: String.self) { strings in
                    viewModel.handlePastedStrings(strings)
                }
                .labelStyle(.titleAndIcon)
                .tint(.accentColor)

                Button {
                    viewModel.processAndSaveCurrentInput()
                } label: {
                    Label("解析并保存", systemImage: "arrow.down.circle.fill")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(viewModel.isProcessing || viewModel.inputURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .background(cardBackground)
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text(viewModel.stageText)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("取消") {
                    viewModel.cancelProcessing()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            }
            ProgressView(value: viewModel.progress, total: 1.0)
                .tint(.accentColor)
        }
        .padding(16)
        .background(cardBackground)
    }

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.subheadline)
                Spacer()
            }

            HStack(spacing: 10) {
                if viewModel.showPermissionSettingsButton {
                    Button("前往系统设置开启相册权限") {
                        viewModel.openSystemSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                if viewModel.showLoginPromptButton {
                    Button("登录 X 账号后重试") {
                        viewModel.showLoginSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
    }

    private func latestResultSection(_ summary: BatchSaveSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.tweet.authorName)
                        .font(.subheadline.weight(.semibold))
                    Text("@\(summary.tweet.authorHandle)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Label(summary.summaryMessage, systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            }

            if !summary.tweet.text.isEmpty {
                Text(summary.tweet.text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            ForEach(summary.results) { item in
                MediaResultCard(
                    result: item,
                    onSaveAgain: {
                        viewModel.saveAgainToPhotos(item)
                    },
                    onReconvert: { preset in
                        viewModel.reconvertResult(item, to: preset)
                    }
                )
            }
        }
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("最近保存")
                    .font(.headline)
                Spacer()
                Button("清空", role: .destructive) {
                    viewModel.clearAllHistory()
                }
                .font(.caption.weight(.medium))
            }

            LazyVStack(spacing: 10) {
                ForEach(viewModel.history) { item in
                    Button {
                        viewModel.inspectingHistoryItem = item
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(item.outputKind == .gif ? Color.accentColor.opacity(0.14) : Color.purple.opacity(0.14))
                                Image(systemName: item.outputKind == .gif ? "sparkles.rectangle.stack" : "film")
                                    .foregroundStyle(item.outputKind == .gif ? Color.accentColor : .purple)
                            }
                            .frame(width: 46, height: 46)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(item.outputKind.displayLabel)
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.secondary.opacity(0.14), in: Capsule())

                                    Text(item.authorName)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                }

                                Text(item.tweetText.isEmpty ? item.fileName : item.tweetText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)

                                Text("\(item.formattedDimensions) · \(item.formattedFileSize)")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }

                            Spacer()

                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(12)
                        .background(cardBackground)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var emptyTipsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("三种快捷使用方式", systemImage: "lightbulb.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)

            tipRow(num: "1", text: "复制 X 链接后打开本 App，自动填入输入框，选好档位点“解析并保存”")
            tipRow(num: "2", text: "在 X 中点“分享” → 选择 X2GIF，无需切换 App 直接保存")
            tipRow(num: "3", text: "在系统“快捷指令”中搜索“保存 X 动图/视频到相册”自由编排")
        }
        .padding(16)
        .background(cardBackground)
    }

    private func tipRow(num: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(num)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Color.accentColor, in: Circle())
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(.background)
            .shadow(color: .black.opacity(0.05), radius: 10, x: 0, y: 3)
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 1)
            )
    }
}

// MARK: - History Detail Sheet

private struct HistoryDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    let item: SavedHistoryItem
    let onSaveAgain: () -> Void
    let onReconvert: (GIFExportPreset) -> Void
    let onDelete: () -> Void

    var body: some View {
        let fileURL = HistoryStore.shared.fileURL(for: item.fileName)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Group {
                        switch item.outputKind {
                        case .gif:
                            AnimatedGIFView(url: fileURL)
                        case .video:
                            LoopingVideoPreview(url: fileURL)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 220, maxHeight: 360)
                    .background(Color.secondary.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.authorName)
                            .font(.headline)
                        if !item.tweetText.isEmpty {
                            Text(item.tweetText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Text("\(item.outputKind.displayLabel) · \(item.formattedDimensions) · \(item.formattedFileSize)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 10) {
                        ShareLink(item: fileURL) {
                            Label("转发 / 微信", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            onSaveAgain()
                        } label: {
                            Label("再存相册", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.bordered)
                    }

                    if item.sourceVideoFileName != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("切换微信档位重新生成 GIF")
                                .font(.subheadline.weight(.semibold))
                            HStack(spacing: 8) {
                                ForEach(GIFExportPreset.allCases) { preset in
                                    Button("\(preset.title) \(preset.badgeText)") {
                                        onReconvert(preset)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .navigationTitle("历史详情")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .destructiveAction) {
                    Button("删除", role: .destructive) {
                        onDelete()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 540)
        #endif
    }
}

// MARK: - Settings Sheet

private struct SettingsSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: X2GIFViewModel

    var body: some View {
        NavigationStack {
            Form {
                Section("自动化") {
                    Toggle("打开 App 自动填入剪贴板 X 链接", isOn: $viewModel.autoDetectClipboard)
                    #if os(iOS)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("关闭“是否允许粘贴”弹窗")
                            .font(.subheadline.weight(.medium))
                        Text("受 iOS 隐私机制限制，请在系统“设置 → X2GIF → 从其他 App 粘贴”中选择“允许”，即可永久免弹窗自动识别。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("前往系统设置开启“允许粘贴”") {
                            viewModel.openSystemSettings()
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .padding(.vertical, 2)
                    #endif
                    Picker("默认 GIF 微信压缩档位", selection: $viewModel.selectedPreset) {
                        ForEach(GIFExportPreset.allCases) { preset in
                            Text("\(preset.title) (\(preset.badgeText))").tag(preset)
                        }
                    }
                }

                Section("快捷指令与 URL Scheme") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("苹果“快捷指令”")
                            .font(.subheadline.weight(.semibold))
                        Text("打开系统“快捷指令”App，搜索“X2GIF”即可添加“保存 X 动图/视频到相册”动作，支持一键接收分享链接。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("URL Scheme 调用")
                            .font(.subheadline.weight(.semibold))
                        Text("x2gif://save?url=<已编码的X链接>")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                Section("X 账号（可选）") {
                    HStack {
                        Text("登录状态")
                        Spacer()
                        Text(viewModel.isXSignedIn ? "已登录" : "未登录（免登录模式）")
                            .foregroundStyle(viewModel.isXSignedIn ? .green : .secondary)
                    }
                    Button(viewModel.isXSignedIn ? "管理 X 登录状态" : "登录 X 账号以解析私密推文") {
                        dismiss()
                        viewModel.showLoginSheet = true
                    }
                }
            }
            .navigationTitle("设置")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 460)
        #endif
    }
}
