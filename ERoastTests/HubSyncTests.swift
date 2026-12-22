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

    func testMarkdownSummaryIncludesGreenBeanNameWhenPresent() {
        let withGreenBean = RoastRecord(
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            deviceName: "E-Meter",
            beanName: "水洗耶加",
            greenBeanId: "gb-1",
            greenBeanName: "埃塞 耶加雪菲 沃卡生豆",
            samples: [RoastSample(second: 0, beanTemp: 150), RoastSample(second: 240, beanTemp: 196)]
        )
        let mdWith = HubSync.markdownSummary(for: withGreenBean)
        XCTAssertTrue(mdWith.contains("- 来源生豆：埃塞 耶加雪菲 沃卡生豆"))

        let withoutGreenBean = RoastRecord(
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            deviceName: "E-Meter",
            beanName: "水洗耶加",
            samples: [RoastSample(second: 0, beanTemp: 150), RoastSample(second: 240, beanTemp: 196)]
        )
        let mdWithout = HubSync.markdownSummary(for: withoutGreenBean)
        XCTAssertFalse(mdWithout.contains("来源生豆"))
    }

    func testHubGreenBeanDecodesWithOptionalFieldsMissing() throws {
        let json = """
        {
          "id": "gb-001",
          "name": "肯尼亚 AA",
          "origin": "Kenya",
          "remainingGrams": 450.5
        }
        """
        let bean = try JSONDecoder().decode(HubSync.HubGreenBean.self, from: Data(json.utf8))
        XCTAssertEqual(bean.id, "gb-001")
        XCTAssertEqual(bean.name, "肯尼亚 AA")
        XCTAssertEqual(bean.origin, "Kenya")
        XCTAssertEqual(bean.remainingGrams, 450.5)
        XCTAssertNil(bean.process)
        XCTAssertNil(bean.variety)
        XCTAssertNil(bean.notes)
    }
}
