import Foundation
import ImageIO
import XCTest
@testable import X2GIF

final class X2GIFTests: XCTestCase {
    func testParseUserExampleLink() throws {
        let input = "https://x.com/maoexplorer/status/2136291647227060473/video/1?5F=HYRuvSg0nJSn4UYtg3c&s=12"
        let parsed = try XCTUnwrap(XLinkParser.parse(input))
        XCTAssertEqual(parsed.tweetID, "2136291647227060473")
        XCTAssertEqual(parsed.username, "maoexplorer")
        XCTAssertEqual(parsed.preferredMediaIndex, 0)
        XCTAssertEqual(parsed.canonicalURL.absoluteString, "https://x.com/maoexplorer/status/2136291647227060473")
    }

    func testParseMixedShareTextAndMultipleMediaIndex() throws {
        let shared = "切记，开会的时候永远不要跟同事对眼 https://mobile.twitter.com/MaoExplorer/status/2136291647227060473/video/2?s=20"
        let parsed = try XCTUnwrap(XLinkParser.parse(shared))
        XCTAssertEqual(parsed.tweetID, "2136291647227060473")
        XCTAssertEqual(parsed.username, "MaoExplorer")
        XCTAssertEqual(parsed.preferredMediaIndex, 1)
    }

    func testParseBareLinkWithoutScheme() throws {
        let parsed = try XCTUnwrap(XLinkParser.parse("x.com/i/status/1234567890"))
        XCTAssertEqual(parsed.tweetID, "1234567890")
        XCTAssertNil(parsed.username)
        XCTAssertEqual(parsed.canonicalURL.absoluteString, "https://x.com/i/status/1234567890")
    }

    func testRejectNonXLinks() {
        XCTAssertNil(XLinkParser.parse("https://example.com/status/123456"))
        XCTAssertNil(XLinkParser.parse("just some text"))
        XCTAssertNil(XLinkParser.parse("https://x.com/home"))
    }

    func testDecodeFxTwitterDistinguishesGIFAndVideoInMultiMediaTweet() throws {
        let json = """
        {
          "code": 200,
          "message": "OK",
          "tweet": {
            "id": "999",
            "url": "https://x.com/demo/status/999",
            "text": "Multi media tweet",
            "author": {
              "name": "Demo",
              "screen_name": "demo"
            },
            "media": {
              "all": [
                {
                  "id": "m1",
                  "type": "gif",
                  "url": "https://video.twimg.com/tweet_video/gif1.mp4",
                  "width": 320,
                  "height": 240
                },
                {
                  "id": "m2",
                  "type": "video",
                  "url": "https://video.twimg.com/ext_tw_video/vid1_low.mp4",
                  "width": 1280,
                  "height": 720,
                  "duration": 8.5,
                  "variants": [
                    { "url": "https://video.twimg.com/ext_tw_video/vid1_low.mp4", "bitrate": 432000, "content_type": "video/mp4" },
                    { "url": "https://video.twimg.com/ext_tw_video/vid1_hd.mp4", "bitrate": 2176000, "content_type": "video/mp4" }
                  ]
                },
                {
                  "id": "m3",
                  "type": "photo",
                  "url": "https://pbs.twimg.com/media/static.jpg",
                  "width": 1000,
                  "height": 1000
                }
              ]
            }
          }
        }
        """

        let tweet = try XTweetService.decodeFxTwitter(
            data: Data(json.utf8),
            fallbackCanonicalURL: URL(string: "https://x.com/demo/status/999")!
        )

        XCTAssertEqual(tweet.mediaItems.count, 2)
        XCTAssertEqual(tweet.mediaItems[0].kind, .gif)
        XCTAssertEqual(tweet.mediaItems[0].videoURL.absoluteString, "https://video.twimg.com/tweet_video/gif1.mp4")
        XCTAssertEqual(tweet.mediaItems[1].kind, .video)
        XCTAssertEqual(tweet.mediaItems[1].videoURL.absoluteString, "https://video.twimg.com/ext_tw_video/vid1_hd.mp4")
    }

    func testGraphQLParserExtractsAnimatedGIF() throws {
        let graphQLJSON = """
        {
          "data": {
            "tweetResult": {
              "result": {
                "legacy": {
                  "id_str": "2136291647227060473",
                  "full_text": "Protected GIF tweet",
                  "extended_entities": {
                    "media": [
                      {
                        "id_str": "2136291632228290560",
                        "type": "animated_gif",
                        "media_url_https": "https://pbs.twimg.com/tweet_video_thumb/abc.jpg",
                        "original_info": { "width": 320, "height": 240 },
                        "video_info": {
                          "variants": [
                            { "bitrate": 0, "content_type": "video/mp4", "url": "https://video.twimg.com/tweet_video/abc.mp4" }
                          ]
                        }
                      }
                    ]
                  }
                }
              }
            }
          }
        }
        """

        let tweet = try XCTUnwrap(XGraphQLTweetParser.parse(
            jsonData: Data(graphQLJSON.utf8),
            targetTweetID: "2136291647227060473",
            fallbackURL: URL(string: "https://x.com/i/status/2136291647227060473")!
        ))

        XCTAssertEqual(tweet.mediaItems.count, 1)
        XCTAssertEqual(tweet.mediaItems[0].kind, .gif)
        XCTAssertEqual(tweet.mediaItems[0].width, 320)
        XCTAssertEqual(tweet.mediaItems[0].height, 240)
    }

    func testEndToEndRealTweetFetchAndWeChatGIFConversion() async throws {
        let input = "https://x.com/maoexplorer/status/2136291647227060473/video/1?5F=HYRuvSg0nJSn4UYtg3c&s=12"
        let parsed = try await XLinkParser.resolveIfNeeded(input)
        let service = XTweetService()
        let tweet = try await service.fetchTweet(for: parsed)

        XCTAssertFalse(tweet.mediaItems.isEmpty, "Tweet should contain media")
        let firstMedia = try XCTUnwrap(tweet.mediaItems.first)
        XCTAssertEqual(firstMedia.kind, .gif, "Example tweet media should be identified as GIF")

        let videoURL = try await service.downloadVideo(
            from: firstMedia.videoURL,
            tweetID: tweet.id,
            mediaID: firstMedia.id,
            progress: { _ in }
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: videoURL.path))

        let outputGIF = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_e2e_\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: outputGIF) }

        let converter = VideoToGIFConverter()
        let result = try await converter.convert(
            videoURL: videoURL,
            preset: .wechatSticker,
            maxDurationSeconds: 15.0,
            outputURL: outputGIF,
            progress: { _ in }
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: outputGIF.path))
        XCTAssertGreaterThan(result.frameCount, 1, "GIF must have multiple frames")
        XCTAssertLessThanOrEqual(result.fileSizeBytes, 1_024 * 1_024, "WeChat sticker preset must fit under 1 MB")

        let headerBytes = try Data(contentsOf: outputGIF).prefix(6)
        let headerString = String(data: headerBytes, encoding: .ascii)
        XCTAssertTrue(headerString == "GIF89a" || headerString == "GIF87a", "File must have valid GIF magic header")

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(outputGIF as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), result.frameCount)
    }
}
