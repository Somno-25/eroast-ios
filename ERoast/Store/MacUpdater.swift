import Foundation
#if os(macOS)
import AppKit
#endif

/// 版本号比较纯逻辑（支持 `0.9.1.97` / `v0.9.1.97` 与 `(version, build)` 对比，跨平台可单测）。
enum AppVersionComparator {
    struct Parsed: Equatable, Comparable {
        let major: Int
        let minor: Int
        let patch: Int
        let build: Int

        static func < (lhs: Parsed, rhs: Parsed) -> Bool {
            if lhs.major != rhs.major { return lhs.major < rhs.major }
            if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
            if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
            return lhs.build < rhs.build
        }
    }

    static func parse(tag: String) -> Parsed? {
        let cleaned = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
        let parts = cleaned.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 3 else { return nil }
        return Parsed(
            major: parts[0],
            minor: parts[1],
            patch: parts[2],
            build: parts.count >= 4 ? parts[3] : 0
        )
    }

    static func parse(version: String, build: String) -> Parsed? {
        let parts = version.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".")
            .compactMap { Int($0) }
        guard parts.count >= 3 else { return nil }
        return Parsed(
            major: parts[0],
            minor: parts[1],
            patch: parts[2],
            build: Int(build.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        )
    }

    static func isRemoteNewer(remoteTag: String, currentVersion: String, currentBuild: String) -> Bool {
        guard let remote = parse(tag: remoteTag),
              let current = parse(version: currentVersion, build: currentBuild) else { return false }
        return remote > current
    }
}

#if os(macOS)
/// macOS 原生应用内更新器：
/// - 查询 GitHub Releases 最新含 `-macOS-arm64.zip` 资产的版本；
/// - 支持一键下载、解压、去除隔离属性并原子替换当前 `.app` 后自动重启；
/// - 烘焙记录进行中自动阻止重启安装，避免中断蓝牙连接与记录。
@MainActor
final class MacUpdater: ObservableObject {
    static let shared = MacUpdater()

    struct ReleaseInfo: Equatable {
        let tag: String
        let title: String
        let notes: String
        let downloadURL: URL
        let htmlURL: URL
        let sizeBytes: Int
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate(String)
        case available(ReleaseInfo)
        case downloading(ReleaseInfo)
        case installing
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    private let repoSlug = "Somno-25/eroast-ios"
    private var hasAutoChecked = false

    private init() {}

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    var currentBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    }

    var availableRelease: ReleaseInfo? {
        if case .available(let info) = state { return info }
        if case .downloading(let info) = state { return info }
        return nil
    }

    /// 启动后静默检查一次（仅检查一次，网络失败不打扰用户）。
    func autoCheckOnLaunchIfNeeded() {
        guard !hasAutoChecked, Demo.screen == nil else { return }
        hasAutoChecked = true
        Task {
            try? await Task.sleep(for: .seconds(3))
            await checkForUpdates(silentIfUpToDate: true)
        }
    }

    func checkForUpdates(silentIfUpToDate: Bool = false) async {
        if case .downloading = state { return }
        if case .installing = state { return }
        if !silentIfUpToDate { state = .checking }

        guard let url = URL(string: "https://api.github.com/repos/\(repoSlug)/releases?per_page=10") else {
            if !silentIfUpToDate { state = .failed("更新地址无效") }
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ERoast-macOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                if !silentIfUpToDate { state = .failed("检查更新失败（HTTP \(http.statusCode)）") }
                return
            }
            let decoded = try JSONDecoder().decode([GitHubRelease].self, from: data)
            let candidate = decoded.first { release in
                !release.draft && !release.prerelease && release.macAsset != nil
            }
            guard let release = candidate,
                  let asset = release.macAsset,
                  let downloadURL = URL(string: asset.browserDownloadURL),
                  let htmlURL = URL(string: release.htmlURL) else {
                if !silentIfUpToDate { state = .upToDate("当前已是最新版本（\(currentVersion)）") }
                return
            }

            if AppVersionComparator.isRemoteNewer(
                remoteTag: release.tagName,
                currentVersion: currentVersion,
                currentBuild: currentBuild
            ) {
                state = .available(ReleaseInfo(
                    tag: release.tagName,
                    title: release.name.isEmpty ? release.tagName : release.name,
                    notes: release.body,
                    downloadURL: downloadURL,
                    htmlURL: htmlURL,
                    sizeBytes: asset.size
                ))
            } else if !silentIfUpToDate {
                state = .upToDate("当前已是最新版本（\(currentVersion) · build \(currentBuild)）")
            }
        } catch {
            if !silentIfUpToDate {
                state = .failed("检查更新失败：\(error.localizedDescription)")
            }
        }
    }

    /// 下载并原子替换当前 `.app` 后自动重启。
    func downloadAndInstall(_ info: ReleaseInfo) async {
        guard !ERoastCentral.shared.isRecording else {
            state = .failed("正在烘焙记录中，请等本锅出豆后再更新重启。")
            return
        }
        state = .downloading(info)

        do {
            var request = URLRequest(url: info.downloadURL)
            request.timeoutInterval = 120
            let (tmpZip, response) = try await URLSession.shared.download(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                state = .failed("下载安装包失败（HTTP \(http.statusCode)）")
                return
            }

            state = .installing
            let workDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("ERoastUpdate-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

            let zipPath = workDir.appendingPathComponent("update.zip")
            try? FileManager.default.removeItem(at: zipPath)
            try FileManager.default.moveItem(at: tmpZip, to: zipPath)

            let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-x", "-k", zipPath.path, extractDir.path]
            try ditto.run()
            ditto.waitUntilExit()
            guard ditto.terminationStatus == 0 else {
                state = .failed("解压更新包失败")
                return
            }

            let items = try FileManager.default.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)
            guard let newAppURL = items.first(where: { $0.pathExtension == "app" }) else {
                state = .failed("更新包里未找到 ERoast.app")
                return
            }

            let targetAppURL = Bundle.main.bundleURL
            let parentWritable = FileManager.default.isWritableFile(atPath: targetAppURL.deletingLastPathComponent().path)
            guard targetAppURL.pathExtension == "app", parentWritable else {
                NSWorkspace.shared.activateFileViewerSelecting([newAppURL])
                state = .failed("当前应用目录不可写，已在 Finder 中为你打开新版 ERoast.app，手动拖入「应用程序」覆盖即可。")
                return
            }

            // 脱离当前进程等待退出后原子替换并重新拉起
            let pid = ProcessInfo.processInfo.processIdentifier
            let script = """
            #!/bin/sh
            while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
            rm -rf \(shellQuote(targetAppURL.path))
            mv \(shellQuote(newAppURL.path)) \(shellQuote(targetAppURL.path))
            /usr/bin/xattr -cr \(shellQuote(targetAppURL.path)) 2>/dev/null || true
            /usr/bin/open \(shellQuote(targetAppURL.path))
            rm -rf \(shellQuote(workDir.path))
            """
            let scriptURL = workDir.appendingPathComponent("apply_update.sh")
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)

            let launcher = Process()
            launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
            launcher.arguments = [scriptURL.path]
            try launcher.run()

            NSApplication.shared.terminate(nil)
        } catch {
            state = .failed("更新失败：\(error.localizedDescription)")
        }
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private struct GitHubRelease: Decodable {
        let tagName: String
        let name: String
        let body: String
        let draft: Bool
        let prerelease: Bool
        let htmlURL: String
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let size: Int
            let browserDownloadURL: String

            enum CodingKeys: String, CodingKey {
                case name, size
                case browserDownloadURL = "browser_download_url"
            }
        }

        enum CodingKeys: String, CodingKey {
            case name, body, draft, prerelease, assets
            case tagName = "tag_name"
            case htmlURL = "html_url"
        }

        var macAsset: Asset? {
            assets.first {
                let lower = $0.name.lowercased()
                return lower.contains("macos") && lower.hasSuffix(".zip")
            }
        }
    }
}
#endif
