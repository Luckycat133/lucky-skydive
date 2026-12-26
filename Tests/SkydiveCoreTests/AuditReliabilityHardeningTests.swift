import Foundation
import XCTest
@testable import SkydiveTransceiver

final class AuditReliabilityHardeningTests: XCTestCase {
    func testRetryDelayMillisecondsUsesClampedNumericRetryAfter() throws {
        let url = try XCTUnwrap(URL(string: "https://api.example.com/v1/chat/completions"))

        let shortResp = try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: 429,
            httpVersion: "HTTP/1.1",
            headerFields: ["Retry-After": "0.2"]
        ))
        XCTAssertEqual(VisionTurnClient.retryDelayMilliseconds(from: shortResp, defaultMs: 1200), 1_000)

        let midResp = try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: 429,
            httpVersion: "HTTP/1.1",
            headerFields: ["Retry-After": "3"]
        ))
        XCTAssertEqual(VisionTurnClient.retryDelayMilliseconds(from: midResp, defaultMs: 1200), 3_000)

        let longResp = try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: 503,
            httpVersion: "HTTP/1.1",
            headerFields: ["Retry-After": "60"]
        ))
        XCTAssertEqual(VisionTurnClient.retryDelayMilliseconds(from: longResp, defaultMs: 1200), 8_000)
    }

    func testRetryDelayMillisecondsFallsBackToDefaultWhenMissingOrInvalid() throws {
        let url = try XCTUnwrap(URL(string: "https://api.example.com/v1/chat/completions"))

        let missingResp = try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: 429,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        ))
        XCTAssertEqual(VisionTurnClient.retryDelayMilliseconds(from: missingResp, defaultMs: 1200), 1_200)

        let dateResp = try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: 429,
            httpVersion: "HTTP/1.1",
            headerFields: ["Retry-After": "Wed, 21 Oct 2015 07:28:00 GMT"]
        ))
        XCTAssertEqual(VisionTurnClient.retryDelayMilliseconds(from: dateResp, defaultMs: 1200), 1_200)
    }

    func testFormatQuotaResetHintUsesCachedFormatterAcrossTimeZones() throws {
        let payload = """
        {
          "error": {
            "metadata": {
              "headers": {
                "X-RateLimit-Reset": "1700003600"
              }
            }
          }
        }
        """.data(using: .utf8)!
        let utc = TimeZone(secondsFromGMT: 0)!
        let hint = ModelCapabilityEmulator.formatQuotaResetHint(from: payload, timeZone: utc)
        let epoch: TimeInterval = 1_700_003_600
        let expectedFormatter = DateFormatter()
        expectedFormatter.locale = Locale(identifier: "en_US_POSIX")
        expectedFormatter.timeZone = utc
        expectedFormatter.dateFormat = "HH:mm"
        let expected = "resets at \(expectedFormatter.string(from: Date(timeIntervalSince1970: epoch)))"
        XCTAssertEqual(hint, expected)
    }
}
