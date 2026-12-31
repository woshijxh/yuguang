import AppKit
import Combine
import CryptoKit
import Foundation

// MARK: - 在线更新模型

struct UpdateRelease: Codable, Equatable {
    let version: String
    let build: Int
    let url: String
    let sha256: String
    let size: Int?
    let notes: String?
    let publishedAt: String?
}

struct UpdateDelta: Codable, Equatable {
    let fromVersion: String
    let fromBuild: Int
    let toVersion: String
    let toBuild: Int
    let url: String
    let sha256: String
    let size: Int?
}

struct UpdateManifest: Codable {
    let schema: Int
    let latest: UpdateRelease
    let deltas: [UpdateDelta]?
}

struct DeltaPatchFile: Codable {
    let path: String
    let patch: String
    let mode: Int?
}

struct DeltaOutputFile: Codable {
    let path: String
    let sha256: String
    let size: Int
    let mode: Int?
}

struct DeltaPackage: Codable {
    let schema: Int
    let app: String?
    let bundleIdentifier: String?
    let fromVersion: String
    let fromBuild: Int
    let toVersion: String
    let toBuild: Int
    let files: [DeltaPatchFile]
    let deletes: [String]
    let outputs: [DeltaOutputFile]
}

enum UpdatePhase: Equatable {
    case idle
    case checking
    case upToDate
    case available
    case downloading
    case ready
    case error
}

enum UpdateError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

// MARK: - 增量补丁解码器（GLDP）

/// 补丁格式：magic "GLDP" + UInt32 op 数 + 重复的 op：
/// - copy(0)：UInt64 旧文件偏移 + UInt64 长度
/// - literal(1)：UInt64 长度 + 原始字节
enum DeltaPatcher {
    static let magic: [UInt8] = [0x47, 0x4C, 0x44, 0x50]   // "GLDP"

    static func apply(old: Data, patch: Data) throws -> Data {
        guard patch.count >= 8, Array(patch.prefix(4)) == magic else {
            throw UpdateError.message("增量补丁格式无效（缺少 GLDP 文件头）")
        }
        var offset = 4
        func readUInt32() throws -> UInt32 {
            guard offset + 4 <= patch.count else { throw UpdateError.message("增量补丁被截断") }
            var v: UInt32 = 0
            for i in 0..<4 { v |= UInt32(patch[offset + i]) << (8 * UInt32(i)) }
            offset += 4
            return v
        }
        func readUInt64() throws -> UInt64 {
            guard offset + 8 <= patch.count else { throw UpdateError.message("增量补丁被截断") }
            var v: UInt64 = 0
            for i in 0..<8 { v |= UInt64(patch[offset + i]) << (8 * UInt64(i)) }
            offset += 8
            return v
        }
        let opCount = Int(try readUInt32())
        guard opCount <= 10_000_000 else { throw UpdateError.message("增量补丁操作数异常") }
        var out = Data()
        for _ in 0..<opCount {
            guard offset < patch.count else { throw UpdateError.message("增量补丁被截断") }
            let type = patch[offset]
            offset += 1
            switch type {
            case 0:
                let src = Int(try readUInt64())
                let len = Int(try readUInt64())
                guard src >= 0, len >= 0, src <= old.count, len <= old.count - src else {
                    throw UpdateError.message("增量补丁引用了无效的旧文件区段")
                }
                out.append(old.subdata(in: src..<(src + len)))
            case 1:
                let len = Int(try readUInt64())
                guard len >= 0, offset <= patch.count, len <= patch.count - offset else {
                    throw UpdateError.message("增量补丁字面量被截断")
                }
                out.append(patch.subdata(in: offset..<(offset + len)))
                offset += len
            default:
                throw UpdateError.message("增量补丁包含未知操作码")
            }
        }
        guard offset == patch.count else { throw UpdateError.message("增量补丁末尾存在多余数据") }
        return out
    }
}

// MARK: - 更新管理器

final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()

    // 内置开源仓库与默认更新源（无需用户在设置页填写地址）
    static let repositoryURL = URL(string: "https://github.com/woshijxh/yuguang")!
    static let releasesURL = URL(string: "https://github.com/woshijxh/yuguang/releases")!
    static let defaultFeedURL = URL(string: "https://github.com/woshijxh/yuguang/releases/latest/download/update.json")!

    /// 默认走 GitHub Releases；config 里的 updateFeedURL 仅作为开发/自托管覆盖（可留空）
    static func effectiveFeedURL(override: String) -> URL {
        if let custom = validateFeedURL(override) { return custom }
        return defaultFeedURL
    }

    @Published private(set) var phase: UpdatePhase = .idle
    @Published private(set) var statusMessage = "尚未检查更新"
    @Published private(set) var latestRelease: UpdateRelease?
    @Published private(set) var matchedDelta: UpdateDelta?
    @Published private(set) var stagedAppPath: String?
    @Published private(set) var stagedRelease: UpdateRelease?

    let currentVersion: String
    let currentBuild: Int

    private var manifestURL: URL?
    private var busy = false

    private init() {
        let info = Bundle.main.infoDictionary ?? [:]
        currentVersion = (info["CFBundleShortVersionString"] as? String) ?? "?"
        currentBuild = Int((info["CFBundleVersion"] as? String) ?? "") ?? 0
    }

    var isBusy: Bool { phase == .checking || phase == .downloading }

    /// 只接受 https；为了方便本机联调，额外允许 http://localhost / 127.0.0.1 / [::1]
    static func validateFeedURL(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(),
              !host.isEmpty else { return nil }
        if scheme == "https" { return url }
        if scheme == "http", host == "localhost" || host == "127.0.0.1" || host == "::1" { return url }
        return nil
    }

    private func isNewer(_ release: UpdateRelease) -> Bool {
        if release.build != currentBuild { return release.build > currentBuild }
        return release.version.compare(currentVersion, options: .numeric) == .orderedDescending
    }

    private func setError(_ text: String) {
        phase = .error
        statusMessage = text
    }

    /// 未配置或配置了不安全的更新源时给设置页一个明确提示
    func reportInvalidFeedURL() {
        guard !busy else { return }
        setError("更新源地址无效：请填写 https://… 的 update.json 地址（本机联调可用 http://127.0.0.1:端口/update.json）")
    }

    // MARK: 检查更新

    func check(feedURL: URL) {
        guard !busy else { return }
        busy = true
        manifestURL = feedURL
        latestRelease = nil
        matchedDelta = nil
        stagedAppPath = nil
        stagedRelease = nil
        phase = .checking
        statusMessage = "正在检查更新…"

        var req = URLRequest(url: feedURL)
        req.timeoutInterval = 12
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if let error {
                    self.setError("检查更新失败：\(error.localizedDescription)")
                    return
                }
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    self.setError("检查更新失败：服务器返回 HTTP \(http.statusCode)")
                    return
                }
                guard let data, let manifest = try? JSONDecoder().decode(UpdateManifest.self, from: data),
                      manifest.schema == 1 else {
                    self.setError("更新源返回的数据格式无效")
                    return
                }
                let release = manifest.latest
                if self.isNewer(release) {
                    self.latestRelease = release
                    self.matchedDelta = manifest.deltas?.first {
                        $0.fromVersion == self.currentVersion && $0.fromBuild == self.currentBuild
                            && $0.toVersion == release.version && $0.toBuild == release.build
                    }
                    self.phase = .available
                    let extra = self.matchedDelta != nil ? "，可用增量更新" : ""
                    self.statusMessage = "发现新版本 \(release.version)（build \(release.build)）\(extra)"
                } else {
                    self.phase = .upToDate
                    self.statusMessage = "已是最新版本（\(self.currentVersion) build \(self.currentBuild)）"
                }
            }
        }.resume()
    }

    // MARK: 下载并准备

    func downloadAndPrepare() {
        guard !busy, phase == .available, let release = latestRelease, let manifestURL else { return }
        let artifactURLText = matchedDelta?.url ?? release.url
        guard let resolved = URL(string: artifactURLText, relativeTo: manifestURL)?.absoluteURL,
              Self.validateFeedURL(resolved.absoluteString) != nil else {
            setError("更新下载地址无效（只允许 HTTPS，或本机 localhost 联调）")
            return
        }
        let expectedSHA = (matchedDelta?.sha256 ?? release.sha256).lowercased()
        let deltaToUse = matchedDelta
        busy = true
        phase = .downloading
        statusMessage = deltaToUse != nil ? "正在下载增量补丁…" : "正在下载完整安装包…"

        var req = URLRequest(url: resolved)
        req.timeoutInterval = 120
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                DispatchQueue.main.async {
                    self.busy = false
                    self.setError("下载失败：\(error.localizedDescription)")
                }
                return
            }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                DispatchQueue.main.async {
                    self.busy = false
                    self.setError("下载失败：服务器返回 HTTP \(http.statusCode)")
                }
                return
            }
            guard let data else {
                DispatchQueue.main.async {
                    self.busy = false
                    self.setError("下载失败：没有收到数据")
                }
                return
            }
            let actualSHA = Self.sha256Hex(data)
            guard actualSHA == expectedSHA else {
                DispatchQueue.main.async {
                    self.busy = false
                    self.setError("下载包 SHA-256 校验失败，已拒绝更新")
                }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let staged = try self.preparePackage(data: data, release: release, delta: deltaToUse)
                    DispatchQueue.main.async {
                        self.busy = false
                        self.phase = .ready
                        self.stagedAppPath = staged.path
                        self.stagedRelease = release
                        self.statusMessage = "已下载并校验新版本 \(release.version)，点击「重启并更新」完成安装"
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.busy = false
                        self.setError("更新包校验/准备失败：\(error.localizedDescription)")
                    }
                }
            }
        }.resume()
    }

    /// 解包、应用增量补丁、校验版本与代码签名，返回暂存好的 .app 路径
    private func preparePackage(data: Data, release: UpdateRelease, delta: UpdateDelta?) throws -> URL {
        let fm = FileManager.default
        let root = try updateRootURL()
        let token = UUID().uuidString
        let work = root.appendingPathComponent("work-\(token)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        // 清理之前下载但未使用的暂存目录（应用重新下载时旧的没有意义）
        if let old = stagedAppPath { try? fm.removeItem(at: URL(fileURLWithPath: old).deletingLastPathComponent()) }

        let isDMG = delta == nil && (URL(string: release.url)?.pathExtension.lowercased() == "dmg" || release.url.lowercased().hasSuffix(".dmg"))
        if isDMG {
            let dmgURL = work.appendingPathComponent("artifact.dmg")
            try data.write(to: dmgURL, options: .atomic)
            let mountPoint = work.appendingPathComponent("mount", isDirectory: true)
            try fm.createDirectory(at: mountPoint, withIntermediateDirectories: true)
            try runProcess("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-mountpoint", mountPoint.path, dmgURL.path])
            defer {
                let detach = Process()
                detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                detach.arguments = ["detach", mountPoint.path, "-quiet"]
                try? detach.run()
                detach.waitUntilExit()
                if detach.terminationStatus != 0 {
                    let forceDetach = Process()
                    forceDetach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                    forceDetach.arguments = ["detach", mountPoint.path, "-force", "-quiet"]
                    try? forceDetach.run()
                    forceDetach.waitUntilExit()
                }
                try? fm.removeItem(at: work)
            }
            guard let mountedApp = topLevelApp(in: mountPoint) ?? findAppBundle(in: mountPoint) else {
                throw UpdateError.message("更新镜像（.dmg）里没有找到 .app 应用包")
            }
            let stagedRoot = root.appendingPathComponent("stage-\(token)", isDirectory: true)
            try fm.createDirectory(at: stagedRoot, withIntermediateDirectories: true)
            let target = stagedRoot.appendingPathComponent(mountedApp.lastPathComponent, isDirectory: true)
            try runProcess("/usr/bin/ditto", [mountedApp.path, target.path])
            try verifyStagedApp(target, release: release)
            return target
        }

        let zipURL = work.appendingPathComponent("artifact.zip")
        try data.write(to: zipURL, options: .atomic)
        let extract = work.appendingPathComponent("extract", isDirectory: true)
        try fm.createDirectory(at: extract, withIntermediateDirectories: true)
        try runProcess("/usr/bin/ditto", ["-x", "-k", zipURL.path, extract.path])

        let stagedApp: URL
        if let delta {
            let stagedRoot = root.appendingPathComponent("stage-\(token)", isDirectory: true)
            try fm.createDirectory(at: stagedRoot, withIntermediateDirectories: true)
            let pkgURL = extract.appendingPathComponent("delta.json")
            let pkgData = try Data(contentsOf: pkgURL)
            let pkg = try JSONDecoder().decode(DeltaPackage.self, from: pkgData)
            try validateDeltaPackage(pkg, release: release, delta: delta, extract: extract)
            let oldApp = Bundle.main.bundleURL
            let target = stagedRoot.appendingPathComponent(oldApp.lastPathComponent, isDirectory: true)
            try fm.copyItem(at: oldApp, to: target)
            try applyDeltaPackage(pkg, extract: extract, stagedApp: target)
            try verifyDeltaOutputs(pkg, stagedApp: target)
            stagedApp = target
        } else {
            guard let app = findAppBundle(in: extract) ?? topLevelApp(in: extract) else {
                throw UpdateError.message("更新压缩包里没有找到 .app 应用包")
            }
            stagedApp = app
        }

        try verifyStagedApp(stagedApp, release: release)
        return stagedApp
    }

    private func validateDeltaPackage(_ pkg: DeltaPackage, release: UpdateRelease, delta: UpdateDelta, extract: URL) throws {
        guard pkg.schema == 1 else { throw UpdateError.message("增量包 schema 不受支持") }
        if let app = pkg.app, app != "gupiao" { throw UpdateError.message("增量包应用标识不匹配") }
        if let bundleID = pkg.bundleIdentifier, bundleID != Bundle.main.bundleIdentifier {
            throw UpdateError.message("增量包 Bundle ID 与当前应用不匹配")
        }
        guard pkg.fromVersion == currentVersion, pkg.fromBuild == currentBuild,
              pkg.toVersion == release.version, pkg.toBuild == release.build,
              pkg.toVersion == delta.toVersion, pkg.toBuild == delta.toBuild else {
            throw UpdateError.message("增量包与当前版本不匹配，请重新检查更新")
        }
        // 防止路径穿越：所有路径必须是包内相对路径
        for path in pkg.files.map(\.path) + pkg.deletes + pkg.outputs.map(\.path) {
            guard Self.isSafeRelativePath(path) else { throw UpdateError.message("增量包包含不安全的路径：\(path)") }
        }
        for file in pkg.files {
            guard Self.isSafeRelativePath(file.patch) else { throw UpdateError.message("增量包补丁路径不安全") }
            if !FileManager.default.fileExists(atPath: extract.appendingPathComponent(file.patch).path) {
                throw UpdateError.message("增量包缺少补丁文件：\(file.patch)")
            }
        }
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(".."), !parts.contains("."), !parts.contains("") else { return false }
        return true
    }

    private func applyDeltaPackage(_ pkg: DeltaPackage, extract: URL, stagedApp: URL) throws {
        let fm = FileManager.default
        for path in pkg.deletes {
            let url = stagedApp.appendingPathComponent(path)
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        }
        for file in pkg.files {
            let oldURL = stagedApp.appendingPathComponent(file.path)
            let oldData = (try? Data(contentsOf: oldURL)) ?? Data()
            let patchData = try Data(contentsOf: extract.appendingPathComponent(file.patch))
            let newData = try DeltaPatcher.apply(old: oldData, patch: patchData)
            let dst = stagedApp.appendingPathComponent(file.path)
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            // 旧文件只读/可执行权限可能阻止原地原子替换：先清掉再写
            if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
            try newData.write(to: dst, options: .atomic)
            if let mode = file.mode { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: dst.path) }
        }
        // 清理旧包中可能存在但新版本已不需要的非官方文件（Finder .DS_Store 等忽略即可）
        let expected = Set(pkg.outputs.map(\.path))
        for rel in try Self.regularFiles(in: stagedApp) {
            if !expected.contains(rel) {
                try? fm.removeItem(at: stagedApp.appendingPathComponent(rel))
            }
        }
    }

    private func verifyStagedApp(_ app: URL, release: UpdateRelease) throws {
        let infoURL = app.appendingPathComponent("Contents/Info.plist")
        let data = try Data(contentsOf: infoURL)
        guard let info = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw UpdateError.message("新版本 Info.plist 无法解析")
        }
        guard (info["CFBundleIdentifier"] as? String) == Bundle.main.bundleIdentifier else {
            throw UpdateError.message("新版本 Bundle ID 与当前应用不一致")
        }
        guard (info["CFBundleShortVersionString"] as? String) == release.version,
              (Int((info["CFBundleVersion"] as? String) ?? "") ?? 0) == release.build else {
            throw UpdateError.message("新版本号/build 与更新清单不一致")
        }
        // 对重打包/增量还原后的应用做代码签名校验，防止内容被截断或篡改
        try runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
    }

    /// 增量还原后逐文件核对大小与 SHA-256，确保结果与发布端生成的新版本逐字节一致
    private func verifyDeltaOutputs(_ pkg: DeltaPackage, stagedApp: URL) throws {
        let actual = Set(try Self.regularFiles(in: stagedApp))
        let expected = Set(pkg.outputs.map(\.path))
        guard actual == expected else {
            throw UpdateError.message("增量还原后的文件清单与预期不一致")
        }
        for output in pkg.outputs {
            let url = stagedApp.appendingPathComponent(output.path)
            let data = try Data(contentsOf: url)
            guard data.count == output.size, Self.sha256Hex(data) == output.sha256.lowercased() else {
                throw UpdateError.message("增量还原后文件校验失败：\(output.path)")
            }
        }
    }

    private func runProcess(_ path: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch {
            throw UpdateError.message("无法执行系统工具 \(path)：\(error.localizedDescription)")
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw UpdateError.message("\(path) 校验/解包失败：\(out.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    private func updateRootURL() throws -> URL {
        let fm = FileManager.default
        // 测试/便携场景可用环境变量覆盖；正常使用 Application Support，不可写时退回临时目录。
        if let override = ProcessInfo.processInfo.environment["GUPIAO_UPDATE_HOME"], !override.isEmpty {
            let root = URL(fileURLWithPath: override, isDirectory: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            return root
        }
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let preferred = support.appendingPathComponent("Glimpse/Updates", isDirectory: true)
        do {
            try fm.createDirectory(at: preferred, withIntermediateDirectories: true)
            return preferred
        } catch {
            let fallback = fm.temporaryDirectory.appendingPathComponent("Glimpse/Updates", isDirectory: true)
            try fm.createDirectory(at: fallback, withIntermediateDirectories: true)
            return fallback
        }
    }

    private func topLevelApp(in dir: URL) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return items.first { $0.pathExtension == "app" }
    }

    private func findAppBundle(in dir: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                               options: [.skipsHiddenFiles]) else { return nil }
        for case let url as URL in enumerator {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir, url.pathExtension == "app" { return url }
        }
        return nil
    }

    /// 列出应用包内所有常规文件（相对路径），忽略 .DS_Store / AppleDouble 资源文件
    static func regularFiles(in app: URL) throws -> [String] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: app, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                                             options: []) else { return [] }
        var result: [String] = []
        let prefix = app.standardizedFileURL.path
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name == ".DS_Store" || name.hasPrefix("._") {
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            let vals = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if vals.isRegularFile == true {
                let full = url.standardizedFileURL.path
                guard full.hasPrefix(prefix + "/") else { continue }
                result.append(String(full.dropFirst(prefix.count + 1)))
            }
        }
        return result
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: 安装并重启

    /// 启动一个等待当前进程退出后再替换 .app 并重启的辅助脚本。成功后本进程会自行退出。
    @discardableResult
    func installAndRelaunch() -> Bool {
        guard phase == .ready, let stagedPath = stagedAppPath else { return false }
        let fm = FileManager.default
        let target = Bundle.main.bundleURL
        let parent = target.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: parent.path) else {
            statusMessage = "当前应用所在目录不可写（\(parent.path)），无法自动替换。请把应用移到可写位置后重试。"
            phase = .error
            return false
        }
        let root: URL
        do { root = try updateRootURL() } catch {
            statusMessage = "无法创建更新目录：\(error.localizedDescription)"
            phase = .error
            return false
        }
        let scriptURL = root.appendingPathComponent("apply-\(UUID().uuidString).sh")
        let script = """
        #!/bin/sh
        # 由 余光 (Glimpse) 更新器生成：等旧进程退出后，把暂存的新 .app 换入原路径并重启。
        PID="$1"
        TARGET="$2"
        STAGED="$3"
        BACKUP="${TARGET}.glimpse-backup"
        LOG="$4"
        mkdir -p "$(dirname "$LOG")"
        exec >>"$LOG" 2>&1
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] update start pid=$PID target=$TARGET staged=$STAGED"
        i=0
        while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 600 ]; do
          sleep 0.1
          i=$((i + 1))
        done
        if kill -0 "$PID" 2>/dev/null; then
          echo "old process still running, abort"
          exit 1
        fi
        rm -rf "$BACKUP"
        if mv "$TARGET" "$BACKUP"; then
          if mv "$STAGED" "$TARGET"; then
            rm -rf "$BACKUP"
            /usr/bin/open "$TARGET"
            echo "update ok"
          else
            echo "move staged failed, restoring old app"
            mv "$BACKUP" "$TARGET"
            /usr/bin/open "$TARGET"
          fi
        else
          echo "move target failed"
        fi
        """
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        } catch {
            statusMessage = "无法写入更新辅助脚本：\(error.localizedDescription)"
            phase = .error
            return false
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [scriptURL.path, String(getpid()), target.path, stagedPath,
                       root.appendingPathComponent("update.log").path]
        p.standardInput = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            statusMessage = "无法启动更新辅助脚本：\(error.localizedDescription)"
            phase = .error
            return false
        }
        statusMessage = "正在替换应用并重启…"
        // 给辅助脚本一点启动时间，再退出旧进程
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NSApp.terminate(nil)
        }
        return true
    }
}
