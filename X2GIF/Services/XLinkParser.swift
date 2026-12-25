import Foundation

struct ParsedXLink: Sendable, Equatable {
    let tweetID: String
    let username: String?
    /// 0-based index when URL contains `/video/N` or `/photo/N`
    let preferredMediaIndex: Int
    let canonicalURL: URL
}

enum XLinkParser {
    private static let supportedHosts: Set<String> = [
        "x.com",
        "www.x.com",
        "mobile.x.com",
        "twitter.com",
        "www.twitter.com",
        "mobile.twitter.com",
        "fxtwitter.com",
        "www.fxtwitter.com",
        "vxtwitter.com",
        "www.vxtwitter.com",
        "fixupx.com",
        "www.fixupx.com",
        "fixvx.com",
        "www.fixvx.com",
        "nitter.net"
    ]

    private static let shortHosts: Set<String> = [
        "t.co",
        "www.t.co"
    ]

    /// Extracts the first relevant URL from arbitrary pasted text (including X share sheets).
    static func extractCandidateURL(from rawText: String) -> URL? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // First try NSDataDetector to extract URLs from mixed Chinese/English share text
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            let matches = detector.matches(in: trimmed, options: [], range: range)
            let urls = matches.compactMap(\.url)
            if let direct = urls.first(where: { isSupportedHost($0.host) }) {
                return direct
            }
            if let short = urls.first(where: { isShortLink($0) }) {
                return short
            }
        }

        // Fallback if user pasted bare URL without scheme like "x.com/user/status/123"
        let tokens = trimmed.components(separatedBy: .whitespacesAndNewlines)
        for token in tokens {
            let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'()[]{}.,;!?"))
            if let url = normalizeURL(cleaned), isSupportedHost(url.host) || isShortLink(url) {
                return url
            }
        }

        return nil
    }

    static func parse(_ rawText: String) -> ParsedXLink? {
        guard let url = extractCandidateURL(from: rawText) else {
            return nil
        }
        return parse(url: url)
    }

    static func parse(url: URL) -> ParsedXLink? {
        guard isSupportedHost(url.host) else { return nil }

        let pathComponents = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard let statusIndex = pathComponents.firstIndex(where: {
            let lower = $0.lowercased()
            return lower == "status" || lower == "statuses"
        }) else {
            return nil
        }

        let idIndex = statusIndex + 1
        guard idIndex < pathComponents.count else { return nil }

        let rawID = pathComponents[idIndex]
        guard !rawID.isEmpty, rawID.allSatisfy(\.isNumber) else { return nil }

        var username: String?
        if statusIndex >= 1 {
            let candidateUser = pathComponents[statusIndex - 1]
            let lowerUser = candidateUser.lowercased()
            if lowerUser != "i" && lowerUser != "web" {
                username = candidateUser
            }
        }

        var preferredIndex = 0
        if idIndex + 2 < pathComponents.count {
            let mediaSegment = pathComponents[idIndex + 1].lowercased()
            if (mediaSegment == "video" || mediaSegment == "photo"),
               let oneBased = Int(pathComponents[idIndex + 2]),
               oneBased >= 1 {
                preferredIndex = oneBased - 1
            }
        }

        let canonicalString: String
        if let username {
            canonicalString = "https://x.com/\(username)/status/\(rawID)"
        } else {
            canonicalString = "https://x.com/i/status/\(rawID)"
        }
        guard let canonicalURL = URL(string: canonicalString) else { return nil }

        return ParsedXLink(
            tweetID: rawID,
            username: username,
            preferredMediaIndex: preferredIndex,
            canonicalURL: canonicalURL
        )
    }

    static func isShortLink(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return shortHosts.contains(host)
    }

    static func resolveIfNeeded(_ rawText: String, session: URLSession = .shared) async throws -> ParsedXLink {
        if let parsed = parse(rawText) {
            return parsed
        }

        guard let candidate = extractCandidateURL(from: rawText), isShortLink(candidate) else {
            throw X2GIFError.invalidURL
        }

        var request = URLRequest(url: candidate)
        request.httpMethod = "GET"
        request.timeoutInterval = 15

        do {
            let (_, response) = try await session.data(for: request)
            if let finalURL = response.url, let parsed = parse(url: finalURL) {
                return parsed
            }
            throw X2GIFError.shortLinkResolutionFailed
        } catch let error as X2GIFError {
            throw error
        } catch {
            throw X2GIFError.shortLinkResolutionFailed
        }
    }

    private static func isSupportedHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return supportedHosts.contains(host)
    }

    private static func normalizeURL(_ string: String) -> URL? {
        guard !string.isEmpty else { return nil }
        if string.hasPrefix("http://") || string.hasPrefix("https://") {
            return URL(string: string)
        }
        return URL(string: "https://\(string)")
    }
}
