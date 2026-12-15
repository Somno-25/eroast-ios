import XCTest
@testable import ERoast

final class HubSyncTests: XCTestCase {

    func testNormalizedBaseAddsHTTPSAndTrimsTrailingSlashes() {
        XCTAssertEqual(HubSync.normalizedBase("  coffee-hub.example.workers.dev/// "), "https://coffee-hub.example.workers.dev")
        XCTAssertEqual(HubSync.normalizedBase("https://hub.example.com/"), "https://hub.example.com")
        XCTAssertEqual(HubSync.normalizedBase("http://localhost:8787/"), "http://localhost:8787")
        XCTAssertEqual(HubSync.normalizedBase("   "), "")
    }

    func testEndpointURLRejectsPublicHTTPWithTokenButAllowsLocalHTTPAndHTTPS() throws {
        // 公网 HTTP + Token：必须拒绝，防止明文泄漏 Bearer Token
        XCTAssertThrowsError(try HubSync.endpointURL(baseURL: "http://hub.example.com", path: "/api/roasts", token: "secret")) { error in
            XCTAssertEqual(error as? HubSync.SyncError, .insecureHTTP)
        }

        // 本机与局域网调试允许 HTTP
        let localURL = try HubSync.endpointURL(baseURL: "http://192.168.1.10:8787", path: "/api/roasts", token: "secret")
        XCTAssertEqual(localURL.absoluteString, "http://192.168.1.10:8787/api/roasts")

        let localhostURL = try HubSync.endpointURL(baseURL: "http://localhost:8787", path: "/api/curves", token: "secret")
        XCTAssertEqual(localhostURL.absoluteString, "http://localhost:8787/api/curves")

        // HTTPS 正常放行
        let httpsURL = try HubSync.endpointURL(baseURL: "coffee-hub.example.workers.dev", path: "/api/roasts", token: "secret")
        XCTAssertEqual(httpsURL.absoluteString, "https://coffee-hub.example.workers.dev/api/roasts")

        // 空地址报 notConfigured
        XCTAssertThrowsError(try HubSync.endpointURL(baseURL: "", path: "/api/roasts", token: "")) { error in
            XCTAssertEqual(error as? HubSync.SyncError, .notConfigured)
        }
    }

    func testParseISO8601DateSupportsFractionalAndWholeSeconds() {
        XCTAssertNotNil(HubSync.parseISO8601Date("2026-12-16T05:30:00.123Z"))
        XCTAssertNotNil(HubSync.parseISO8601Date("2026-12-16T05:30:00Z"))
        XCTAssertNil(HubSync.parseISO8601Date("not-a-date"))
    }
}
