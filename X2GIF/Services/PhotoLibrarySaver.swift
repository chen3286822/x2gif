import Foundation
import Photos
import UniformTypeIdentifiers

struct PhotoLibrarySaver: Sendable {
    func saveGIF(at fileURL: URL, fileName: String) async throws {
        let status = await ensureAddOnlyAuthorization()
        guard status == .authorized || status == .limited else {
            throw X2GIFError.photoPermissionDenied
        }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.uniformTypeIdentifier = UTType.gif.identifier
                options.originalFilename = fileName.hasSuffix(".gif") ? fileName : "\(fileName).gif"
                request.addResource(with: .photo, fileURL: fileURL, options: options)
            }
        } catch {
            throw X2GIFError.photoSaveFailed(error.localizedDescription)
        }
    }

    func saveVideo(at fileURL: URL, fileName: String) async throws {
        let status = await ensureAddOnlyAuthorization()
        guard status == .authorized || status == .limited else {
            throw X2GIFError.photoPermissionDenied
        }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.uniformTypeIdentifier = UTType.mpeg4Movie.identifier
                options.originalFilename = fileName.hasSuffix(".mp4") ? fileName : "\(fileName).mp4"
                request.addResource(with: .video, fileURL: fileURL, options: options)
            }
        } catch {
            throw X2GIFError.photoSaveFailed(error.localizedDescription)
        }
    }

    private func ensureAddOnlyAuthorization() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if current == .notDetermined {
            return await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        return current
    }
}
