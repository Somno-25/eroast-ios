import XCTest
@testable import ERoast

final class MacUpdaterAndHubTests: XCTestCase {

    func testSelectLatestReleaseHandlesNullFieldsAndPicksHighestSemVer() throws {
        let json = """
        [
          {
            "tag_name": "v0.9.5",
            "name": null,
            "body": null,
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/Somno-25/eroast-ios/releases/tag/v0.9.5",
            "assets": [
              {
                "name": "ERoast-v0.9.5-macOS-arm64.dmg",
                "size": 1024,
                "browser_download_url": "https://example.com/v0.9.5.dmg"
              }
            ]
          },
          {
            "tag_name": "v0.9.7",
            "name": null,
            "body": null,
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/Somno-25/eroast-ios/releases/tag/v0.9.7",
            "assets": [
              {
                "name": "ERoast-v0.9.7-macOS-arm64.dmg",
                "size": 2048,
                "browser_download_url": "https://example.com/v0.9.7.dmg"
              }
            ]
          },
          {
            "tag_name": "v0.9.9",
            "name": "Beta",
            "body": "prerelease",
            "draft": false,
            "prerelease": true,
            "html_url": "https://github.com/Somno-25/eroast-ios/releases/tag/v0.9.9",
            "assets": [
              {
                "name": "ERoast-v0.9.9-macOS-arm64.dmg",
                "size": 3072,
                "browser_download_url": "https://example.com/v0.9.9.dmg"
              }
            ]
          }
        ]
        """

        let selected = try XCTUnwrap(MacUpdaterLogic.selectLatestRelease(from: Data(json.utf8)))
        XCTAssertEqual(selected.tag, "v0.9.7")
        XCTAssertEqual(selected.title, "v0.9.7")
        XCTAssertEqual(selected.notes, "")
        XCTAssertEqual(selected.assetName, "ERoast-v0.9.7-macOS-arm64.dmg")
    }

    func testBuildReplaceScriptIncludesBackupDittoAndRollback() {
        let script = MacUpdaterLogic.buildReplaceScript(
            pid: 4242,
            targetAppPath: "/Applications/烘豆 ERoast.app",
            newAppPath: "/tmp/ERoastUpdate/烘豆 ERoast.app",
            workDirPath: "/tmp/ERoastUpdate"
        )
        XCTAssertTrue(script.contains("kill -0 4242"))
        XCTAssertTrue(script.contains(".eroast-backup"))
        XCTAssertTrue(script.contains("/usr/bin/ditto \"$NEW_APP\" \"$TARGET\""))
        XCTAssertTrue(script.contains("mv \"$BACKUP\" \"$TARGET\""))
    }

    func testHubSyncMarkdownSummaryHandlesDuplicateSecondsWithoutCrashing() {
        let record = RoastRecord(
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            deviceName: "E-Meter",
            beanName: "重复秒测试",
            samples: [
                RoastSample(second: 0, beanTemp: 150),
                RoastSample(second: 15, beanTemp: 165),
                RoastSample(second: 15, beanTemp: 166),
                RoastSample(second: 30, beanTemp: 180),
            ]
        )
        let markdown = HubSync.markdownSummary(for: record, intervalSeconds: 15)
        XCTAssertTrue(markdown.contains("重复秒测试"))
        XCTAssertTrue(markdown.contains("0:30"))
    }
}
