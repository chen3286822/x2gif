import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct VideoToGIFTabView: View {
    @Bindable var viewModel: X2GIFViewModel
    @State private var pickedItem: PhotosPickerItem?
    @State private var isImportingFile: Bool = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                // Preset Selector Card
                VStack(alignment: .leading, spacing: 12) {
                    Label("微信 GIF 体积档位", systemImage: "message.badge.filled.fill")
                        .font(.headline)

                    Picker("GIF 档位", selection: $viewModel.selectedPreset) {
                        ForEach(GIFExportPreset.allCases) { preset in
                            Text("\(preset.title) \(preset.badgeText)").tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(viewModel.selectedPreset.subtitle + " · 超过 10 秒的视频自动截取前 10 秒。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .background(cardBackground)

                // Video Picker Card
                VStack(spacing: 14) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 40))
                        .foregroundStyle(Color.accentColor)

                    Text("选择相册视频，一键转为微信 GIF")
                        .font(.headline)

                    Text("选好视频后将自动转换、压缩适配微信大小，并直接保存到系统相册。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    HStack(spacing: 12) {
                        PhotosPicker(
                            selection: $pickedItem,
                            matching: .videos,
                            photoLibrary: .shared()
                        ) {
                            Label("从相册选择视频", systemImage: "photo.on.rectangle.angled")
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(viewModel.isConvertingLocalVideo)

                        Button {
                            isImportingFile = true
                        } label: {
                            Image(systemName: "folder")
                                .font(.body.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(viewModel.isConvertingLocalVideo)
                        .help("从文件选择视频")
                    }
                }
                .padding(20)
                .background(cardBackground)

                // Progress State
                if viewModel.isConvertingLocalVideo {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            ProgressView()
                                .controlSize(.small)
                            Text(viewModel.localVideoStageText)
                                .font(.subheadline.weight(.medium))
                            Spacer()
                        }
                        ProgressView(value: viewModel.localVideoProgress, total: 1.0)
                            .tint(.accentColor)
                    }
                    .padding(16)
                    .background(cardBackground)
                }

                // Error
                if let error = viewModel.localVideoError {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.subheadline)
                        Spacer()
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.orange.opacity(0.12))
                    )
                }

                // Result Card
                if let result = viewModel.localVideoResult {
                    MediaResultCard(
                        result: result,
                        onSaveAgain: {
                            viewModel.saveAgainToPhotos(result)
                        },
                        onReconvert: { preset in
                            viewModel.reconvertLocalVideoResult(to: preset)
                        }
                    )
                }
            }
            .padding(16)
        }
        .onChange(of: pickedItem) { _, newItem in
            guard let newItem else { return }
            loadPickedVideo(from: newItem)
        }
        .fileImporter(
            isPresented: $isImportingFile,
            allowedContentTypes: [.movie, .mpeg4Movie, .quickTimeMovie],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                handleImportedFile(url: url)
            case .failure(let error):
                viewModel.localVideoError = error.localizedDescription
            }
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

    private func loadPickedVideo(from item: PhotosPickerItem) {
        viewModel.isConvertingLocalVideo = true
        viewModel.localVideoError = nil
        viewModel.localVideoStageText = "正在从相册加载视频…"
        viewModel.localVideoProgress = 0.05

        Task {
            do {
                guard let movie = try await item.loadTransferable(type: PickedMovieTransferable.self) else {
                    viewModel.isConvertingLocalVideo = false
                    viewModel.localVideoError = "无法读取所选视频文件。"
                    return
                }
                pickedItem = nil
                viewModel.convertPickedLocalVideo(at: movie.url, displayName: "相册视频")
            } catch {
                pickedItem = nil
                viewModel.isConvertingLocalVideo = false
                viewModel.localVideoError = "读取相册视频失败：\(error.localizedDescription)"
            }
        }
    }

    private func handleImportedFile(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        let tempCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("picked_\(UUID().uuidString)_\(url.lastPathComponent)")
        do {
            try FileManager.default.copyItem(at: url, to: tempCopy)
            viewModel.convertPickedLocalVideo(at: tempCopy, displayName: url.deletingPathExtension().lastPathComponent)
        } catch {
            viewModel.localVideoError = "无法读取文件：\(error.localizedDescription)"
        }
    }
}

private struct PickedMovieTransferable: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("photos_video_\(UUID().uuidString).\(ext)")
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: received.file, to: dest)
            return Self(url: dest)
        }
    }
}
