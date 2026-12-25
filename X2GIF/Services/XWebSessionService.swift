import Foundation
import WebKit

/// Manages optional built-in WebKit X login and authenticated tweet extraction for protected / age-restricted posts.
@MainActor
final class XWebSessionService: NSObject {
    static let shared = XWebSessionService()

    private var activeFetcher: HiddenTweetWebFetcher?

    func isSignedIn() async -> Bool {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return cookies.contains { cookie in
            let domain = cookie.domain.lowercased()
            let isXDomain = domain.contains("x.com") || domain.contains("twitter.com")
            return isXDomain && cookie.name == "auth_token" && !cookie.value.isEmpty
        }
    }

    func signOut() async {
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let xRecords = records.filter {
            let name = $0.displayName.lowercased()
            return name.contains("x.com") || name.contains("twitter.com") || name.contains("twimg.com")
        }
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: xRecords)
    }

    func fetchTweetViaAuthenticatedWebView(parsed: ParsedXLink) async throws -> ResolvedTweet {
        guard await isSignedIn() else {
            throw X2GIFError.tweetRequiresLogin
        }
        let fetcher = HiddenTweetWebFetcher(parsed: parsed)
        self.activeFetcher = fetcher
        defer { self.activeFetcher = nil }
        return try await fetcher.fetch(timeoutSeconds: 15)
    }
}

// MARK: - Hidden WKWebView GraphQL Interceptor

@MainActor
private final class HiddenTweetWebFetcher: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private let parsed: ParsedXLink
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<ResolvedTweet, Error>?
    private var timeoutTask: Task<Void, Never>?

    init(parsed: ParsedXLink) {
        self.parsed = parsed
        super.init()
    }

    func fetch(timeoutSeconds: UInt64) async throws -> ResolvedTweet {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation

            let controller = WKUserContentController()
            controller.add(self, name: "x2gifGraphQL")
            controller.addUserScript(WKUserScript(
                source: Self.interceptorScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))

            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            config.userContentController = controller

            let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
            webView.navigationDelegate = self
            webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
            self.webView = webView

            let request = URLRequest(url: parsed.canonicalURL)
            webView.load(request)

            timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
                self?.finish(with: .failure(X2GIFError.tweetNotFound))
            }
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? String,
              let data = body.data(using: .utf8) else { return }

        if let tweet = XGraphQLTweetParser.parse(
            jsonData: data,
            targetTweetID: parsed.tweetID,
            fallbackURL: parsed.canonicalURL,
            preferredIndex: parsed.preferredMediaIndex
        ) {
            finish(with: .success(tweet))
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        finish(with: .failure(X2GIFError.networkFailure(error.localizedDescription)))
    }

    private func finish(with result: Result<ResolvedTweet, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "x2gifGraphQL")
        webView = nil
        continuation.resume(with: result)
    }

    private static let interceptorScript = """
    (function() {
        const post = (text) => {
            try {
                if (typeof text === 'string' && (text.includes('video_info') || text.includes('extended_entities'))) {
                    window.webkit.messageHandlers.x2gifGraphQL.postMessage(text);
                }
            } catch (e) {}
        };

        const origFetch = window.fetch;
        if (origFetch) {
            window.fetch = function() {
                return origFetch.apply(this, arguments).then(function(response) {
                    try {
                        const url = response.url || '';
                        if (url.includes('/graphql/') && (url.includes('TweetDetail') || url.includes('TweetResultByRestId'))) {
                            response.clone().text().then(post).catch(() => {});
                        }
                    } catch (e) {}
                    return response;
                });
            };
        }

        const origOpen = XMLHttpRequest.prototype.open;
        const origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function(method, url) {
            this._x2gifUrl = url || '';
            return origOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function() {
            this.addEventListener('load', function() {
                try {
                    const url = this._x2gifUrl || '';
                    if (url.includes('/graphql/') && (url.includes('TweetDetail') || url.includes('TweetResultByRestId'))) {
                        post(this.responseText);
                    }
                } catch (e) {}
            });
            return origSend.apply(this, arguments);
        };
    })();
    """
}

// MARK: - GraphQL Tweet JSON Parser (Testable)

enum XGraphQLTweetParser {
    static func parse(
        jsonData: Data,
        targetTweetID: String,
        fallbackURL: URL,
        preferredIndex: Int = 0
    ) -> ResolvedTweet? {
        guard let root = try? JSONSerialization.jsonObject(with: jsonData) else {
            return nil
        }

        var legacyTweets: [[String: Any]] = []
        collectLegacyTweetDicts(in: root, targetID: targetTweetID, into: &legacyTweets)

        // Prefer exact tweet ID match, else first tweet with extended_entities media
        let chosen = legacyTweets.first(where: { ($0["id_str"] as? String) == targetTweetID && !extractMedia(from: $0).isEmpty })
            ?? legacyTweets.first(where: { !extractMedia(from: $0).isEmpty })

        guard let legacy = chosen else { return nil }
        let mediaItems = extractMedia(from: legacy)
        guard !mediaItems.isEmpty else { return nil }

        let text = (legacy["full_text"] as? String) ?? ""
        let tweetID = (legacy["id_str"] as? String) ?? targetTweetID
        let safeIndex = min(preferredIndex, mediaItems.count - 1)

        return ResolvedTweet(
            id: tweetID,
            url: fallbackURL,
            authorName: "X 用户",
            authorHandle: "x",
            authorAvatarURL: nil,
            text: text,
            mediaItems: mediaItems,
            preferredMediaIndex: safeIndex
        )
    }

    private static func collectLegacyTweetDicts(in node: Any, targetID: String, into result: inout [[String: Any]]) {
        if let dict = node as? [String: Any] {
            if let legacy = dict["legacy"] as? [String: Any],
               legacy["full_text"] != nil || legacy["extended_entities"] != nil {
                result.append(legacy)
            }
            for (_, value) in dict {
                collectLegacyTweetDicts(in: value, targetID: targetID, into: &result)
            }
        } else if let array = node as? [Any] {
            for item in array {
                collectLegacyTweetDicts(in: item, targetID: targetID, into: &result)
            }
        }
    }

    private static func extractMedia(from legacy: [String: Any]) -> [TweetMediaItem] {
        guard let extended = legacy["extended_entities"] as? [String: Any],
              let mediaArray = extended["media"] as? [[String: Any]] else {
            return []
        }

        var items: [TweetMediaItem] = []
        for (idx, media) in mediaArray.enumerated() {
            let type = (media["type"] as? String ?? "").lowercased()
            let isGIF = type == "animated_gif" || type == "gif"
            let isVideo = type == "video"
            guard isGIF || isVideo else { continue }

            guard let videoInfo = media["video_info"] as? [String: Any],
                  let variants = videoInfo["variants"] as? [[String: Any]] else { continue }

            let mp4Variants: [(url: URL, bitrate: Int)] = variants.compactMap { v in
                let contentType = (v["content_type"] as? String ?? "").lowercased()
                guard contentType.contains("mp4"),
                      let urlStr = v["url"] as? String,
                      let url = URL(string: urlStr) else { return nil }
                return (url, v["bitrate"] as? Int ?? 0)
            }

            guard let bestURL = mp4Variants.sorted(by: { $0.bitrate < $1.bitrate }).last?.url else {
                continue
            }

            let originalInfo = media["original_info"] as? [String: Any]
            let width = originalInfo?["width"] as? Int ?? 480
            let height = originalInfo?["height"] as? Int ?? 480
            let durationMillis = videoInfo["duration_millis"] as? Int
            let thumb = (media["media_url_https"] as? String).flatMap(URL.init(string:))
            let id = (media["id_str"] as? String) ?? "\(idx)"

            items.append(TweetMediaItem(
                id: id,
                kind: isGIF ? .gif : .video,
                videoURL: bestURL,
                thumbnailURL: thumb,
                width: width,
                height: height,
                durationSeconds: durationMillis.map { Double($0) / 1000.0 }
            ))
        }
        return items
    }
}
