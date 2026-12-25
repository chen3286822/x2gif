import Foundation

struct XTweetService: Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetchTweet(for parsed: ParsedXLink) async throws -> ResolvedTweet {
        var lastError: Error?

        // Primary: FxTwitter API
        do {
            let tweet = try await fetchFromFxTwitter(parsed: parsed)
            if !tweet.mediaItems.isEmpty {
                return tweet
            }
            lastError = X2GIFError.noAnimatedMedia
        } catch {
            lastError = error
        }

        // Fallback: VxTwitter API
        do {
            let tweet = try await fetchFromVxTwitter(parsed: parsed)
            if !tweet.mediaItems.isEmpty {
                return tweet
            }
            throw X2GIFError.noAnimatedMedia
        } catch let error as X2GIFError {
            if case .noAnimatedMedia = error {
                throw error
            }
            if let xError = lastError as? X2GIFError {
                throw xError
            }
            throw error
        } catch {
            if let xError = lastError as? X2GIFError {
                throw xError
            }
            throw X2GIFError.networkFailure(error.localizedDescription)
        }
    }

    func downloadVideo(
        from url: URL,
        tweetID: String,
        mediaID: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("X2GIFDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let destinationURL = cacheDir.appendingPathComponent("video_\(tweetID)_\(mediaID).mp4")
        if FileManager.default.fileExists(atPath: destinationURL.path),
           let attrs = try? FileManager.default.attributesOfItem(atPath: destinationURL.path),
           let size = attrs[.size] as? Int64,
           size > 0 {
            progress(1.0)
            return destinationURL
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")

        do {
            let (asyncBytes, response) = try await session.bytes(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw X2GIFError.downloadFailed("无效的服务器响应")
            }
            guard (200...299).contains(httpResponse.statusCode) else {
                throw X2GIFError.downloadFailed("HTTP \(httpResponse.statusCode)")
            }

            let expectedLength = httpResponse.expectedContentLength
            let tempFile = cacheDir.appendingPathComponent("tmp_\(UUID().uuidString).mp4")
            FileManager.default.createFile(atPath: tempFile.path, contents: nil)
            let fileHandle = try FileHandle(forWritingTo: tempFile)

            var buffer = Data()
            buffer.reserveCapacity(65_536)
            var totalReceived: Int64 = 0

            do {
                for try await byte in asyncBytes {
                    try Task.checkCancellation()
                    buffer.append(byte)
                    if buffer.count >= 32_768 {
                        try fileHandle.write(contentsOf: buffer)
                        totalReceived += Int64(buffer.count)
                        buffer.removeAll(keepingCapacity: true)
                        if expectedLength > 0 {
                            progress(min(0.99, Double(totalReceived) / Double(expectedLength)))
                        }
                    }
                }
                if !buffer.isEmpty {
                    try fileHandle.write(contentsOf: buffer)
                    totalReceived += Int64(buffer.count)
                }
                try fileHandle.close()
            } catch {
                try? fileHandle.close()
                try? FileManager.default.removeItem(at: tempFile)
                throw error
            }

            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try? FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tempFile, to: destinationURL)
            progress(1.0)
            return destinationURL
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as X2GIFError {
            throw error
        } catch {
            throw X2GIFError.downloadFailed(error.localizedDescription)
        }
    }

    // MARK: - FxTwitter

    private func fetchFromFxTwitter(parsed: ParsedXLink) async throws -> ResolvedTweet {
        let path: String
        if let username = parsed.username {
            path = "https://api.fxtwitter.com/\(username)/status/\(parsed.tweetID)"
        } else {
            path = "https://api.fxtwitter.com/status/\(parsed.tweetID)"
        }
        guard let url = URL(string: path) else { throw X2GIFError.invalidURL }

        let data = try await fetchJSON(from: url)
        let decoded = try JSONDecoder().decode(FxTwitterResponse.self, from: data)
        guard decoded.code == 200, let tweet = decoded.tweet else {
            throw X2GIFError.tweetNotFound
        }

        return Self.mapFxTweet(tweet, fallbackCanonicalURL: parsed.canonicalURL, preferredIndex: parsed.preferredMediaIndex)
    }

    static func decodeFxTwitter(data: Data, fallbackCanonicalURL: URL, preferredIndex: Int = 0) throws -> ResolvedTweet {
        let decoded = try JSONDecoder().decode(FxTwitterResponse.self, from: data)
        guard decoded.code == 200, let tweet = decoded.tweet else {
            throw X2GIFError.tweetNotFound
        }
        return mapFxTweet(tweet, fallbackCanonicalURL: fallbackCanonicalURL, preferredIndex: preferredIndex)
    }

    private static func mapFxTweet(
        _ tweet: FxTweet,
        fallbackCanonicalURL: URL,
        preferredIndex: Int
    ) -> ResolvedTweet {
        var mediaItems = extractFxMedia(from: tweet.media)
        if mediaItems.isEmpty, let quoted = tweet.quote {
            mediaItems = extractFxMedia(from: quoted.media)
        }

        let safeIndex = mediaItems.isEmpty ? 0 : min(preferredIndex, mediaItems.count - 1)
        return ResolvedTweet(
            id: tweet.id,
            url: URL(string: tweet.url) ?? fallbackCanonicalURL,
            authorName: tweet.author.name,
            authorHandle: tweet.author.screenName,
            authorAvatarURL: tweet.author.avatarURL.flatMap(URL.init(string:)),
            text: tweet.text,
            mediaItems: mediaItems,
            preferredMediaIndex: safeIndex
        )
    }

    private static func extractFxMedia(from container: FxMediaContainer?) -> [TweetMediaItem] {
        guard let container else { return [] }
        let candidates = container.all ?? container.videos ?? []
        var items: [TweetMediaItem] = []
        var seenIDs: Set<String> = []

        for (index, item) in candidates.enumerated() {
            let lowerType = (item.type ?? "").lowercased()
            let isGIF = lowerType == "gif" || lowerType == "animated_gif"
            let isVideo = lowerType == "video"
            guard isGIF || isVideo else { continue }

            let chosenURL = selectBestMP4URL(directURL: item.url, variants: item.variants, formats: item.formats)
            guard let videoURL = chosenURL else { continue }

            let itemID = item.id ?? "\(index)-\(videoURL.lastPathComponent)"
            guard !seenIDs.contains(itemID) else { continue }
            seenIDs.insert(itemID)

            items.append(
                TweetMediaItem(
                    id: itemID,
                    kind: isGIF ? .gif : .video,
                    videoURL: videoURL,
                    thumbnailURL: item.thumbnailURL.flatMap(URL.init(string:)),
                    width: item.width ?? 480,
                    height: item.height ?? 480,
                    durationSeconds: (item.duration ?? 0) > 0 ? item.duration : nil
                )
            )
        }
        return items
    }

    private static func selectBestMP4URL(
        directURL: String?,
        variants: [FxVideoVariant]?,
        formats: [FxVideoFormat]?
    ) -> URL? {
        var mp4Candidates: [(url: URL, bitrate: Int)] = []

        if let variants {
            for v in variants where (v.contentType ?? "").lowercased().contains("mp4") {
                if let url = URL(string: v.url) {
                    mp4Candidates.append((url, v.bitrate ?? 0))
                }
            }
        }
        if let formats {
            for f in formats where (f.container ?? "").lowercased() == "mp4" {
                if let url = URL(string: f.url) {
                    mp4Candidates.append((url, f.bitrate ?? 0))
                }
            }
        }

        if !mp4Candidates.isEmpty {
            // Pick highest quality MP4 variant (X GIFs have a single variant; videos get full HD)
            let sorted = mp4Candidates.sorted { $0.bitrate < $1.bitrate }
            return sorted.last?.url
        }

        if let directURL, let url = URL(string: directURL) {
            return url
        }
        return nil
    }

    // MARK: - VxTwitter

    private func fetchFromVxTwitter(parsed: ParsedXLink) async throws -> ResolvedTweet {
        let path: String
        if let username = parsed.username {
            path = "https://api.vxtwitter.com/\(username)/status/\(parsed.tweetID)"
        } else {
            path = "https://api.vxtwitter.com/Twitter/status/\(parsed.tweetID)"
        }
        guard let url = URL(string: path) else { throw X2GIFError.invalidURL }

        let data = try await fetchJSON(from: url)
        return try Self.decodeVxTwitter(
            data: data,
            fallbackCanonicalURL: parsed.canonicalURL,
            preferredIndex: parsed.preferredMediaIndex
        )
    }

    static func decodeVxTwitter(data: Data, fallbackCanonicalURL: URL, preferredIndex: Int = 0) throws -> ResolvedTweet {
        let decoded = try JSONDecoder().decode(VxTwitterResponse.self, from: data)
        var mediaItems = extractVxMedia(from: decoded.mediaExtended)
        if mediaItems.isEmpty, let qrt = decoded.qrt {
            mediaItems = extractVxMedia(from: qrt.mediaExtended)
        }
        let safeIndex = mediaItems.isEmpty ? 0 : min(preferredIndex, mediaItems.count - 1)
        return ResolvedTweet(
            id: decoded.tweetID,
            url: URL(string: decoded.tweetURL) ?? fallbackCanonicalURL,
            authorName: decoded.userName,
            authorHandle: decoded.userScreenName,
            authorAvatarURL: decoded.userProfileImageURL.flatMap(URL.init(string:)),
            text: decoded.text,
            mediaItems: mediaItems,
            preferredMediaIndex: safeIndex
        )
    }

    private static func extractVxMedia(from list: [VxMediaItem]?) -> [TweetMediaItem] {
        guard let list else { return [] }
        return list.enumerated().compactMap { index, item in
            let lowerType = item.type.lowercased()
            let isGIF = lowerType == "gif" || lowerType == "animated_gif"
            let isVideo = lowerType == "video"
            guard isGIF || isVideo, let videoURL = URL(string: item.url) else { return nil }

            let durationSeconds: Double? = item.durationMillis.flatMap { $0 > 0 ? Double($0) / 1000.0 : nil }
            return TweetMediaItem(
                id: item.idStr ?? "\(index)-\(videoURL.lastPathComponent)",
                kind: isGIF ? .gif : .video,
                videoURL: videoURL,
                thumbnailURL: item.thumbnailURL.flatMap(URL.init(string:)),
                width: item.size?.width ?? 480,
                height: item.size?.height ?? 480,
                durationSeconds: durationSeconds
            )
        }
    }

    private func fetchJSON(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("X2GIF/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw X2GIFError.networkFailure("无效的响应")
            }
            if http.statusCode == 404 {
                throw X2GIFError.tweetNotFound
            }
            guard (200...299).contains(http.statusCode) else {
                throw X2GIFError.networkFailure("HTTP \(http.statusCode)")
            }
            return data
        } catch let error as X2GIFError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw X2GIFError.networkFailure(error.localizedDescription)
        }
    }
}

// MARK: - API DTOs

private struct FxTwitterResponse: Decodable {
    let code: Int
    let message: String?
    let tweet: FxTweet?
}

private final class FxTweet: Decodable {
    let id: String
    let url: String
    let text: String
    let author: FxAuthor
    let media: FxMediaContainer?
    let quote: FxTweet?
}

private struct FxAuthor: Decodable {
    let name: String
    let screenName: String
    let avatarURL: String?

    enum CodingKeys: String, CodingKey {
        case name
        case screenName = "screen_name"
        case avatarURL = "avatar_url"
    }
}

private struct FxMediaContainer: Decodable {
    let all: [FxMediaItem]?
    let videos: [FxMediaItem]?
}

private struct FxMediaItem: Decodable {
    let id: String?
    let type: String?
    let url: String?
    let thumbnailURL: String?
    let width: Int?
    let height: Int?
    let duration: Double?
    let variants: [FxVideoVariant]?
    let formats: [FxVideoFormat]?

    enum CodingKeys: String, CodingKey {
        case id, type, url, width, height, duration, variants, formats
        case thumbnailURL = "thumbnail_url"
    }
}

private struct FxVideoVariant: Decodable {
    let url: String
    let bitrate: Int?
    let contentType: String?

    enum CodingKeys: String, CodingKey {
        case url, bitrate
        case contentType = "content_type"
    }
}

private struct FxVideoFormat: Decodable {
    let url: String
    let bitrate: Int?
    let container: String?
}

private final class VxTwitterResponse: Decodable {
    let tweetID: String
    let tweetURL: String
    let text: String
    let userName: String
    let userScreenName: String
    let userProfileImageURL: String?
    let mediaExtended: [VxMediaItem]?
    let qrt: VxTwitterResponse?

    enum CodingKeys: String, CodingKey {
        case tweetID, tweetURL, text, qrt
        case userName = "user_name"
        case userScreenName = "user_screen_name"
        case userProfileImageURL = "user_profile_image_url"
        case mediaExtended = "media_extended"
    }
}

private struct VxMediaItem: Decodable {
    let idStr: String?
    let type: String
    let url: String
    let thumbnailURL: String?
    let durationMillis: Int?
    let size: VxMediaSize?

    enum CodingKeys: String, CodingKey {
        case type, url, size
        case idStr = "id_str"
        case thumbnailURL = "thumbnail_url"
        case durationMillis = "duration_millis"
    }
}

private struct VxMediaSize: Decodable {
    let width: Int
    let height: Int
}
