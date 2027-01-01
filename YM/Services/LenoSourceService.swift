import Foundation
import Combine

@MainActor
final class LenoSourceService: ObservableObject {
    static let shared = LenoSourceService()

    @Published private(set) var isReady = false
    @Published private(set) var sources: [SongSourceInfo] = []
    @Published private(set) var pluginVersion: String = "0.0.0"
    @Published private(set) var pluginABI: Int = 0
    @Published private(set) var statusMessage: String = "正在初始化音源引擎…"
    @Published private(set) var lastError: String?
    @Published private(set) var isCheckingUpdate = false
    @Published private(set) var updateAvailableVersion: String?
    @Published private(set) var updateNotice: String?
    @Published var pendingSearchKeyword: String?
    @Published private(set) var lastSearchDiag: String = ""
    @Published private(set) var searchProgressText: String = ""

    private let bridgeQueue = DispatchQueue(label: "ym.leno.bridge", qos: .userInitiated)
    private let remoteBases = [
        "https://gitee.com/cheng8214/LenoMusicSources/raw/main/",
        "https://raw.githubusercontent.com/cheng8214/LenoMusicSources/main/"
    ]

    private var pluginsDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("plugins", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var localBinURL: URL { pluginsDir.appendingPathComponent("sources.bin") }
    private var backupBinURL: URL { pluginsDir.appendingPathComponent("sources.bin.bak") }
    private var localManifestURL: URL { pluginsDir.appendingPathComponent("sources-manifest.json") }

    private var bundledBinURL: URL? {
        Bundle.main.url(forResource: "sources", withExtension: "bin", subdirectory: "plugins")
            ?? Bundle.main.url(forResource: "sources", withExtension: "bin")
    }

    var activeBinURL: URL? {
        if FileManager.default.fileExists(atPath: localBinURL.path) { return localBinURL }
        return bundledBinURL
    }

    var hasBackup: Bool {
        FileManager.default.fileExists(atPath: backupBinURL.path)
    }

    private init() {}

    // MARK: - Boot

    func bootstrap() async {
        let caPath = Bundle.main.path(forResource: "cacert", ofType: "pem") ?? ""
        let resPath = Bundle.main.resourcePath ?? ""
        let candidatePath = activeBinURL?.path ?? ""
        let fallbackPath = bundledBinURL?.path ?? ""

        let result: (Bool, String, Int, [SongSourceInfo], String) = await withCheckedContinuation { cont in
            bridgeQueue.async {
                if !caPath.isEmpty {
                    ym_bridge_set_ca_bundle(caPath)
                }
                if !resPath.isEmpty {
                    ym_bridge_set_res_dir(resPath)
                }
                var ok = ym_bridge_init(candidatePath) == 1
                var err = ok ? "" : String(cString: ym_bridge_last_error())

                // If hot-updated bin fails, automatically fall back to bundled sources.bin
                if !ok && !fallbackPath.isEmpty && candidatePath != fallbackPath {
                    ok = ym_bridge_init(fallbackPath) == 1
                    err = ok ? "热更新音源加载失败，已回退到内置版本" : String(cString: ym_bridge_last_error())
                }

                guard ok else {
                    cont.resume(returning: (false, "0.0.0", 0, [], err))
                    return
                }
                let ver = Self.readOwnedString(ym_bridge_version())
                let abi = Int(ym_bridge_abi())
                let list = Self.decodeSources(Self.readOwnedString(ym_bridge_sources_json()))
                cont.resume(returning: (true, ver, abi, list, err))
            }
        }

        self.isReady = result.0
        self.pluginVersion = result.1
        self.pluginABI = result.2
        self.sources = result.3
        if result.0 {
            self.lastError = result.4.isEmpty ? nil : result.4
            self.statusMessage = "已就绪 · \(result.3.filter(\.available).count) 个音源 · v\(result.1)"
        } else {
            self.lastError = result.4
            self.statusMessage = "音源加载失败"
        }
    }

    // MARK: - Search / Resolve / Lyric

    func search(keyword: String, sourceIDs: [String]? = nil, limitPerSource: Int = 25) async -> [Song] {
        var collected: [Song] = []
        await searchIncremental(keyword: keyword, sourceIDs: sourceIDs, limitPerSource: limitPerSource) { batch in
            collected.append(contentsOf: batch)
        }
        return collected
    }

    /// Streams results source-by-source so the first results appear in ~0.4s instead of waiting for all 5 sources.
    func searchIncremental(
        keyword: String,
        sourceIDs: [String]? = nil,
        limitPerSource: Int = 25,
        onBatch: @MainActor ([Song]) -> Void
    ) async {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isReady else { return }

        let targetSources = (sourceIDs?.isEmpty == false)
            ? sourceIDs!
            : sources.filter(\.available).map(\.id)

        let sourceNames = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.name) })
        var seen = Set<String>()
        var diags: [String] = []

        for src in targetSources {
            guard !Task.isCancelled else { break }
            self.searchProgressText = "正在搜索 \(sourceNames[src] ?? src)…"
            let (rows, diag): ([[String]], String) = await withCheckedContinuation { cont in
                bridgeQueue.async {
                    let raw = Self.readOwnedString(ym_bridge_search_json(src, trimmed, Int32(limitPerSource)))
                    let d = String(cString: ym_bridge_last_diag())
                    cont.resume(returning: (Self.decodeStringMatrix(raw), d))
                }
            }
            guard !Task.isCancelled else { break }
            if !rows.isEmpty {
                var batch: [Song] = []
                for row in rows {
                    if let song = Song.from(row: row, fallbackSource: src), !seen.contains(song.uid) {
                        seen.insert(song.uid)
                        batch.append(song)
                    }
                }
                if !batch.isEmpty {
                    onBatch(batch)
                }
            } else if !diag.isEmpty {
                diags.append("\(sourceNames[src] ?? src): \(diag)")
            }
        }
        self.searchProgressText = ""
        self.lastSearchDiag = diags.joined(separator: "\n")
    }

    func runDiagnostic() async -> String {
        guard isReady else { return "音源未就绪：\(lastError ?? "未知原因")" }
        let found = await search(keyword: "晴天", sourceIDs: ["kuwo"], limitPerSource: 3)
        if !found.isEmpty {
            return "酷我搜索正常，返回 \(found.count) 条结果（示例：\(found[0].name) - \(found[0].artist)）"
        }
        return lastSearchDiag.isEmpty ? "返回 0 条且无诊断信息" : lastSearchDiag
    }

    func cancelSearch() {
        ym_bridge_cancel_search()
    }

    func headers(for source: String) async -> [String: String] {
        guard isReady else { return ["User-Agent": "LenoMusic/1.0"] }
        return await withCheckedContinuation { cont in
            bridgeQueue.async {
                let raw = Self.readOwnedString(ym_bridge_headers_json(source))
                let arr = Self.decodeStringArray(raw)
                var dict: [String: String] = [:]
                for (i, item) in arr.enumerated() {
                    if i == 0 && !item.contains(":") {
                        dict["User-Agent"] = item
                    } else if let colon = item.firstIndex(of: ":") {
                        let k = item[..<colon].trimmingCharacters(in: .whitespaces)
                        let v = item[item.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                        if !k.isEmpty { dict[k] = v }
                    }
                }
                if dict["User-Agent"] == nil {
                    dict["User-Agent"] = "LenoMusic/1.0"
                }
                cont.resume(returning: dict)
            }
        }
    }

    func resolveDirectURL(for song: Song) async -> URL? {
        if !song.directURLHint.isEmpty, let u = URL(string: song.directURLHint) {
            return u
        }
        guard isReady else { return nil }
        let urlStr: String = await withCheckedContinuation { cont in
            bridgeQueue.async {
                cont.resume(returning: Self.readOwnedString(ym_bridge_direct_url(song.source, song.id)))
            }
        }
        let cleaned = urlStr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return URL(string: cleaned)
    }

    func resolveCoverURL(for song: Song) async -> URL? {
        if !song.coverURL.isEmpty, let u = URL(string: song.coverURL) {
            return u
        }
        guard isReady else { return nil }
        let urlStr: String = await withCheckedContinuation { cont in
            bridgeQueue.async {
                cont.resume(returning: Self.readOwnedString(ym_bridge_cover_url(song.source, song.id)))
            }
        }
        return URL(string: urlStr.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func fetchLyrics(for song: Song, mode: LyricMode = .both) async -> [LyricLine] {
        guard isReady else { return [] }
        let tempDir = FileManager.default.temporaryDirectory
        let baseOut = tempDir.appendingPathComponent("ym_lrc_\(UUID().uuidString).lrc")
        let rowJSON = song.rowJSON

        let content: String = await withCheckedContinuation { cont in
            bridgeQueue.async {
                _ = ym_bridge_save_lyric(song.source, song.id, baseOut.path, mode.rawValue, rowJSON)
                // Prefer word-by-word `.lrcx` sidecar if generated by plugin
                let lrcxURL = baseOut.deletingPathExtension().appendingPathExtension("lrcx")
                let text = (try? String(contentsOf: lrcxURL, encoding: .utf8))
                    ?? (try? String(contentsOf: baseOut, encoding: .utf8))
                    ?? ""
                try? FileManager.default.removeItem(at: baseOut)
                try? FileManager.default.removeItem(at: lrcxURL)
                cont.resume(returning: text)
            }
        }

        guard !content.isEmpty else { return [] }
        return LyricParser.parse(content)
    }

    func saveLyricFile(for song: Song, destinationBase: URL, mode: LyricMode = .both) async -> String? {
        guard isReady else { return nil }
        let rowJSON = song.rowJSON
        return await withCheckedContinuation { cont in
            bridgeQueue.async {
                let bytes = ym_bridge_save_lyric(song.source, song.id, destinationBase.path, mode.rawValue, rowJSON)
                let lrcx = destinationBase.deletingPathExtension().appendingPathExtension("lrcx")
                if FileManager.default.fileExists(atPath: lrcx.path) {
                    cont.resume(returning: lrcx.lastPathComponent)
                } else if bytes > 0 && FileManager.default.fileExists(atPath: destinationBase.path) {
                    cont.resume(returning: destinationBase.lastPathComponent)
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    // MARK: - Hot Update (Gitee + GitHub)

    struct SourceManifest: Codable {
        let version: String
        let protocolVersion: String?
        let file: String?
        let note: String?

        enum CodingKeys: String, CodingKey {
            case version
            case protocolVersion = "protocol"
            case file
            case note
        }
    }

    func checkForUpdates(autoInstall: Bool = false) async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        updateNotice = nil
        defer { isCheckingUpdate = false }

        guard let (baseURL, manifestData, manifest) = await fetchManifest() else {
            if !autoInstall { updateNotice = "暂时无法连接上游音源仓库" }
            return
        }

        let cmp = compareVersions(manifest.version, pluginVersion)
        if cmp <= 0 {
            updateAvailableVersion = nil
            if !autoInstall { updateNotice = "当前已是最新音源 v\(pluginVersion)" }
            return
        }

        updateAvailableVersion = manifest.version
        if autoInstall {
            await installUpdate(baseURL: baseURL, manifest: manifest, manifestData: manifestData)
        } else {
            updateNotice = "发现新音源 v\(manifest.version)（当前 v\(pluginVersion)）"
        }
    }

    func performUpdateNow() async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        updateNotice = "正在拉取最新音源…"
        defer { isCheckingUpdate = false }

        guard let (baseURL, manifestData, manifest) = await fetchManifest() else {
            updateNotice = "拉取音源清单失败，请检查网络"
            return
        }
        await installUpdate(baseURL: baseURL, manifest: manifest, manifestData: manifestData)
    }

    func rollbackToBackup() async {
        guard hasBackup else {
            updateNotice = "没有可回滚的备份版本"
            return
        }
        let fm = FileManager.default
        let tmp = pluginsDir.appendingPathComponent("sources.bin.restore")
        do {
            try? fm.removeItem(at: tmp)
            try fm.copyItem(at: backupBinURL, to: tmp)
            let ok = await reloadBin(at: tmp.path)
            if ok {
                try? fm.removeItem(at: localBinURL)
                try fm.moveItem(at: tmp, to: localBinURL)
                updateAvailableVersion = nil
                updateNotice = "已回滚到 v\(pluginVersion)"
            } else {
                try? fm.removeItem(at: tmp)
                updateNotice = "回滚失败：备份文件不可用"
            }
        } catch {
            updateNotice = "回滚失败：\(error.localizedDescription)"
        }
    }

    private func fetchManifest() async -> (String, Data, SourceManifest)? {
        for base in remoteBases {
            guard let url = URL(string: base + "plugins/sources-manifest.json") else { continue }
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let manifest = try? JSONDecoder().decode(SourceManifest.self, from: data) {
                return (base, data, manifest)
            }
        }
        return nil
    }

    private func installUpdate(baseURL: String, manifest: SourceManifest, manifestData: Data) async {
        let filename = manifest.file ?? "sources.bin"
        guard let binURL = URL(string: baseURL + "plugins/" + filename) else {
            updateNotice = "音源下载地址无效"
            return
        }
        do {
            var req = URLRequest(url: binURL, timeoutInterval: 25)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200, data.count > 1024 else {
                updateNotice = "下载音源包失败"
                return
            }

            let tempURL = pluginsDir.appendingPathComponent("sources.bin.new")
            try? FileManager.default.removeItem(at: tempURL)
            try data.write(to: tempURL, options: .atomic)

            // Verify decryption + bytecode + ABI == 2 before touching live plugin
            let verifyResult: (Bool, String) = await withCheckedContinuation { cont in
                bridgeQueue.async {
                    var buf = [CChar](repeating: 0, count: 512)
                    let ok = ym_bridge_verify_bin(tempURL.path, &buf, Int32(buf.count)) == 1
                    cont.resume(returning: (ok, String(cString: buf)))
                }
            }
            guard verifyResult.0 else {
                try? FileManager.default.removeItem(at: tempURL)
                updateNotice = "校验未通过：\(verifyResult.1)"
                return
            }

            // Atomic backup + swap
            let fm = FileManager.default
            if let current = activeBinURL, fm.fileExists(atPath: current.path) {
                try? fm.removeItem(at: backupBinURL)
                try? fm.copyItem(at: current, to: backupBinURL)
            }
            try? fm.removeItem(at: localBinURL)
            try fm.moveItem(at: tempURL, to: localBinURL)
            try manifestData.write(to: localManifestURL, options: .atomic)

            if await reloadBin(at: localBinURL.path) {
                updateAvailableVersion = nil
                updateNotice = "音源已热更新至 v\(pluginVersion)"
            } else {
                updateNotice = "热更新重载失败，请重启或回滚"
            }
        } catch {
            updateNotice = "更新失败：\(error.localizedDescription)"
        }
    }

    private func reloadBin(at path: String) async -> Bool {
        let prevVer = self.pluginVersion
        let prevABI = self.pluginABI
        let prevSources = self.sources
        let result: (Bool, String, Int, [SongSourceInfo]) = await withCheckedContinuation { cont in
            bridgeQueue.async {
                let ok = ym_bridge_reload(path) == 1
                guard ok else {
                    cont.resume(returning: (false, prevVer, prevABI, prevSources))
                    return
                }
                let ver = Self.readOwnedString(ym_bridge_version())
                let abi = Int(ym_bridge_abi())
                let list = Self.decodeSources(Self.readOwnedString(ym_bridge_sources_json()))
                cont.resume(returning: (true, ver, abi, list))
            }
        }
        if result.0 {
            self.pluginVersion = result.1
            self.pluginABI = result.2
            self.sources = result.3
            self.isReady = true
            self.statusMessage = "已就绪 · \(result.3.filter(\.available).count) 个音源 · v\(result.1)"
        }
        return result.0
    }

    private func compareVersions(_ a: String, _ b: String) -> Int {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let va = pa[safe: i] ?? 0
            let vb = pb[safe: i] ?? 0
            if va != vb { return va < vb ? -1 : 1 }
        }
        return 0
    }

    // MARK: - C String Helpers

    nonisolated private static func readOwnedString(_ ptr: UnsafeMutablePointer<CChar>?) -> String {
        guard let ptr else { return "" }
        let str = String(cString: ptr)
        ym_bridge_free_string(ptr)
        return str
    }

    nonisolated private static func decodeStringArray(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            return []
        }
        return arr.map { "\($0)" }
    }

    nonisolated private static func decodeStringMatrix(_ json: String) -> [[String]] {
        guard let data = json.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[Any]] else {
            return []
        }
        return arr.map { row in row.map { $0 is NSNull ? "" : "\($0)" } }
    }

    nonisolated private static func decodeSources(_ json: String) -> [SongSourceInfo] {
        decodeStringMatrix(json).compactMap { row in
            guard row.count >= 4 else { return nil }
            return SongSourceInfo(id: row[0], name: row[1], available: row[2] == "1", note: row[3])
        }
    }
}
