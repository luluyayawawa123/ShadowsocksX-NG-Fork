import Cocoa

private func decodedGFWList(_ encoded: Data) -> String? {
    guard let decoded = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
        let text = String(data: decoded, encoding: .utf8),
        text.hasPrefix("[AutoProxy") else {
        return nil
    }
    return text
}

func gfwListModifiedDate(in text: String) -> Date? {
    guard let header = text.components(separatedBy: .newlines).first(where: { $0.hasPrefix("! Last Modified: ") }) else {
        return nil
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
    return formatter.date(from: String(header.dropFirst("! Last Modified: ".count)))
}

func gfwListModifiedDate(at path: String) -> Date? {
    guard let encoded = try? Data(contentsOf: URL(fileURLWithPath: path)),
        let text = decodedGFWList(encoded) else {
        return nil
    }
    return gfwListModifiedDate(in: text)
}



// Rule data is separate from user-rule.txt and server preferences.
enum RuleKind: String, CaseIterable {
    case gfwlist, mainlandDomains = "mainland-domains", mainlandIP = "mainland-ip"
    var title: String {
        switch self {
        case .gfwlist: return "GFWList"
        case .mainlandDomains: return "大陆域名白名单"
        case .mainlandIP: return "大陆 IP 规则（IPv4 / IPv6）"
        }
    }
    func applies(capture: String, policy: String) -> Bool {
        switch self {
        case .gfwlist: return capture == "system" && policy == "auto"
        case .mainlandDomains: return policy == "mainland"
        case .mainlandIP: return capture == "tun" && policy == "mainland"
        }
    }
    var sourcePath: String { return self == .mainlandDomains ? "direct.txt" : "cncidr.txt" }
    var url: URL {
        return URL(fileURLWithPath: self == .gfwlist ? GFWListFilePath : PACRulesDirPath + "rules/" + rawValue + ".txt")
    }
}

// Lossless front coding keeps the full mainland list below browser PAC size limits.
// Reverse domains so shared suffixes become shared prefixes; encode prefix length in hex.
func compactPACDomains(_ domains: [String]) -> String {
    let reversed = domains.map { String($0.reversed()) }.sorted()
    var previous: [UInt8] = []; var records: [String] = []
    for domain in reversed {
        let bytes = Array(domain.utf8)
        var common = 0
        while common < min(previous.count, bytes.count) && previous[common] == bytes[common] { common += 1 }
        let tail = String(decoding: bytes.dropFirst(common), as: UTF8.self)
        records.append(String(common, radix: 16) + "." + tail)
        previous = bytes
    }
    return records.joined(separator: "|")
}

enum RuleReplacement { case same, older, unknown, replace }

struct RuleVersion: Codable {
    var revision: String
    var sourceDate: String
    var sha256: String
    var source: String
    var date: Date? { return ISO8601DateFormatter().date(from: sourceDate) }
    func replacement(for incoming: RuleVersion) -> RuleReplacement {
        if sha256 == incoming.sha256 { return .same }
        guard let before = date, let after = incoming.date else { return .unknown }
        if after < before { return .older }
        if after == before { return .unknown }
        return .replace
    }
    var description: String {
        if let date = date {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd HH:mm 'UTC'"
            if source == "gfwlist" { return "规则日期：" + f.string(from: date) }
            return "源版本：\(revision.prefix(12))\n来源提交日期：\(f.string(from: date))"
        }
        return "源版本：" + (revision.isEmpty ? "未标注" : String(revision.prefix(12)))
    }
}

extension Data {
    var rulesSHA256: String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        withUnsafeBytes { bytes in _ = CC_SHA256(bytes.baseAddress, CC_LONG(count), &digest) }
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

struct RuleUpdateResult {
    let kind: RuleKind
    var old: RuleVersion?
    var new: RuleVersion?
    var state: String
    var reason: String
    var changed: Bool { return state == "已下载" }
    var text: String {
        var parts = [kind.title + " · " + state]
        if let old = old { parts.append("更新前：" + old.description) }
        else { parts.append("更新前：无可用规则") }
        if let new = new { parts.append((state.hasPrefix("已更新") ? "更新后：" : "下载版本：") + new.description) }
        parts.append(reason)
        return parts.joined(separator: "\n")
    }
}

final class RuleStore {
    static let shared = RuleStore()
    let metadataURL = URL(fileURLWithPath: PACRulesDirPath + "rules/manifest.json")
    private let journalURL = URL(fileURLWithPath: PACRulesDirPath + "rules/update-rollback.json")
    var onUpdateStateChanged: ((Bool) -> Void)?
    private(set) var updating = false { didSet { onUpdateStateChanged?(updating) } }
    private let queue = DispatchQueue(label: "rules.update", qos: .utility)
    private let bundleRoot: URL?
    init(bundleURL: URL? = Bundle.main.resourceURL) { bundleRoot = bundleURL }

    static func failure(_ message: String) -> NSError { return NSError(domain: "RoutingRules", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    private func metadata() -> [String: RuleVersion] {
        guard let data = try? Data(contentsOf: metadataURL), let result = try? JSONDecoder().decode([String: RuleVersion].self, from: data) else { return [:] }
        return result
    }
    func version(_ kind: RuleKind) -> RuleVersion? {
        guard let data = try? Data(contentsOf: kind.url), (try? validate(data, kind: kind)) != nil else { return nil }
        if kind == .gfwlist, let date = gfwListModifiedDate(at: kind.url.path) {
            return RuleVersion(revision: "", sourceDate: ISO8601DateFormatter().string(from: date), sha256: data.rulesSHA256, source: "gfwlist")
        }
        guard let value = metadata()[kind.rawValue], value.sha256 == data.rulesSHA256 else { return nil }
        return value
    }
    func validate(_ data: Data, kind: RuleKind) throws {
        guard data.count < 20_000_000, let text = String(data: data, encoding: .utf8) else { throw Self.failure("规则文件过大或编码无效。") }
        if kind == .gfwlist {
            guard let decoded = Data(base64Encoded: data, options: .ignoreUnknownCharacters),
                let content = String(data: decoded, encoding: .utf8), content.hasPrefix("[AutoProxy"),
                content.contains("! Last Modified:"), content.split(separator: "\n").count > 100 else { throw Self.failure("下载内容不是有效的 GFWList。") }
            return
        }
        let lines = text.split(whereSeparator: { $0.isNewline }).map(String.init)
        guard lines.count > 100 else { throw Self.failure("规则条目过少，文件可能不完整。") }
        for value in lines {
            if kind == .mainlandDomains {
                guard value.count <= 253, !value.hasPrefix("."),
                    value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_").contains($0) }) else { throw Self.failure("域名规则格式校验失败。") }
            } else {
                let pair = value.split(separator: "/")
                guard pair.count == 2, let prefix = Int(pair[1]), prefix > 0 else { throw Self.failure("IP 网段格式校验失败。") }
                var address = in6_addr(); var v4 = in_addr()
                let valid = String(pair[0]).withCString { p in inet_pton(AF_INET, p, &v4) == 1 ? prefix <= 32 : (inet_pton(AF_INET6, p, &address) == 1 && prefix <= 128) }
                guard valid else { throw Self.failure("IP 网段格式校验失败。") }
            }
        }
        if kind == .mainlandIP && !lines.contains(where: { $0.contains(":") }) { throw Self.failure("IP 规则缺少 IPv6 网段。") }
    }
    func values(_ kind: RuleKind) throws -> [String] {
        guard version(kind) != nil else { throw Self.failure("\(kind.title)没有可用副本，请先更新分流规则。") }
        return try String(contentsOf: kind.url, encoding: .utf8).split(whereSeparator: { $0.isNewline }).map(String.init)
    }
    private func save(_ kind: RuleKind, data: Data, version: RuleVersion) throws {
        try validate(data, kind: kind)
        guard data.rulesSHA256 == version.sha256 else { throw Self.failure("内容散列校验失败，已丢弃下载文件。") }
        var records = metadata(); records[kind.rawValue] = version
        let oldData = try? Data(contentsOf: kind.url)
        let oldMetadata = try? Data(contentsOf: metadataURL)
        do {
            try data.write(to: kind.url, options: .atomic)
            try JSONEncoder().encode(records).write(to: metadataURL, options: .atomic)
        } catch {
            if let oldData = oldData { try oldData.write(to: kind.url, options: .atomic) }
            else if FileManager.default.fileExists(atPath: kind.url.path) { try FileManager.default.removeItem(at: kind.url) }
            if let oldMetadata = oldMetadata { try oldMetadata.write(to: metadataURL, options: .atomic) }
            throw error
        }
    }
    func installBundled() throws {
        // Preserve the original migration before creating the new rules directory.
        let manager = FileManager.default
        if !manager.fileExists(atPath: PACRulesDirPath) && manager.fileExists(atPath: OldErrorPACRulesDirPath) {
            try manager.moveItem(atPath: OldErrorPACRulesDirPath, toPath: PACRulesDirPath)
        }
        try FileManager.default.createDirectory(at: metadataURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: nil)
        if FileManager.default.fileExists(atPath: journalURL.path) { try rollback() }
        guard let root = bundleRoot?.appendingPathComponent("rules"),
            let data = try? Data(contentsOf: root.appendingPathComponent("manifest.json")),
            let records = try? JSONDecoder().decode([String: RuleVersion].self, from: data) else { throw Self.failure("安装包缺少内置大陆规则。") }
        for kind in [RuleKind.mainlandDomains, .mainlandIP] {
            guard let incoming = records[kind.rawValue], let incomingDate = incoming.date else { throw Self.failure("内置规则版本信息无效。") }
            if let current = version(kind) {
                guard let currentDate = current.date, incomingDate > currentDate else { continue }
            }
            let content = try Data(contentsOf: root.appendingPathComponent(kind.rawValue + ".txt"))
            try save(kind, data: content, version: incoming)
        }
    }
    func snapshot() throws {
        var files: [String: Data] = [:]
        for url in RuleKind.allCases.map({ $0.url }) + [metadataURL, URL(fileURLWithPath: PACFilePath)] {
            files[url.path] = (try? Data(contentsOf: url)) ?? Data()
        }
        try JSONEncoder().encode(files).write(to: journalURL, options: .atomic)
    }
    func rollback() throws {
        let files = try JSONDecoder().decode([String: Data].self, from: Data(contentsOf: journalURL))
        let allowed = Set((RuleKind.allCases.map({ $0.url }) + [metadataURL, URL(fileURLWithPath: PACFilePath)]).map { $0.path })
        for (path, data) in files {
            guard allowed.contains(path) else { throw Self.failure("规则恢复记录包含无效路径。") }
            if data.isEmpty { if FileManager.default.fileExists(atPath: path) { try FileManager.default.removeItem(atPath: path) } }
            else { try data.write(to: URL(fileURLWithPath: path), options: .atomic) }
        }
        try FileManager.default.removeItem(at: journalURL)
    }
    private func request(_ url: URL) throws -> Data {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Data?; var failure: Error?
        var request = URLRequest(url: url); request.timeoutInterval = 20
        request.setValue("ShadowsocksX-NG-Rules", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error { failure = error }
            else if let response = response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
                failure = Self.failure("下载服务器返回 HTTP \(response.statusCode)。")
            } else { result = data }
            semaphore.signal()
        }.resume()
        guard semaphore.wait(timeout: .now() + 25) == .success else { throw Self.failure("下载超时，请检查网络后重试。") }
        if let error = failure { throw error }
        guard let data = result else { throw Self.failure("下载服务器未返回有效内容。") }
        return data
    }
    private func download(_ kind: RuleKind) throws -> (Data, RuleVersion) {
        if kind == .gfwlist {
            guard let address = UserDefaults.standard.string(forKey: "GFWListURL"), let url = URL(string: address), url.scheme == "https" || url.scheme == "http" else { throw Self.failure("GFWList 下载地址无效。") }
            let data = try request(url); try validate(data, kind: kind)
            guard let decoded = Data(base64Encoded: data, options: .ignoreUnknownCharacters), let text = String(data: decoded, encoding: .utf8), let date = gfwListModifiedDate(in: text) else { throw Self.failure("GFWList 未提供有效的规则日期，未替换现有规则。") }
            return (data, RuleVersion(revision: "", sourceDate: ISO8601DateFormatter().string(from: date), sha256: data.rulesSHA256, source: "gfwlist"))
        }
        let repo = "Loyalsoldier/clash-rules"
        let api = URL(string: "https://api.github.com/repos/\(repo)/commits?sha=release&path=\(kind.sourcePath)&per_page=1")!
        guard let commits = try JSONSerialization.jsonObject(with: request(api)) as? [[String: Any]], let first = commits.first,
            let revision = first["sha"] as? String, revision.count == 40, revision.allSatisfy({ $0.isHexDigit }),
            let commit = first["commit"] as? [String: Any], let committer = commit["committer"] as? [String: Any],
            let date = committer["date"] as? String, ISO8601DateFormatter().date(from: date) != nil else { throw Self.failure("下载源未提供可信的版本信息，未替换现有规则。") }
        let fileInfoURL = URL(string: "https://api.github.com/repos/\(repo)/contents/\(kind.sourcePath)?ref=\(revision)")!
        guard let fileInfo = try JSONSerialization.jsonObject(with: request(fileInfoURL)) as? [String: Any],
            let expectedBlob = fileInfo["sha"] as? String, expectedBlob.count == 40 else { throw Self.failure("下载源未提供内容校验信息，未替换现有规则。") }
        let raw = URL(string: "https://raw.githubusercontent.com/\(repo)/\(revision)/\(kind.sourcePath)")!
        let downloaded: Data
        do { downloaded = try request(raw) }
        catch { downloaded = try request(URL(string: "https://cdn.jsdelivr.net/gh/\(repo)@\(revision)/\(kind.sourcePath)")!) }
        let blob = Data("blob \(downloaded.count)\0".utf8) + downloaded
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        blob.withUnsafeBytes { bytes in _ = CC_SHA1(bytes.baseAddress, CC_LONG(blob.count), &digest) }
        guard digest.map({ String(format: "%02x", $0) }).joined() == expectedBlob else { throw Self.failure("下载内容与来源提交的校验值不一致，已丢弃该文件。") }
        guard let text = String(data: downloaded, encoding: .utf8), text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("payload:") else { throw Self.failure("下载内容不是有效的规则文件。") }
        var values = Set<String>()
        for line in text.components(separatedBy: .newlines) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line == "payload:" { continue }
            guard line.hasPrefix("- ") else { throw Self.failure("规则文件格式校验失败。") }
            var value = String(line.dropFirst(2)).trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
            if kind == .mainlandDomains {
                if value.hasPrefix("+.") { value = String(value.dropFirst(2)) }
                else if value.hasPrefix(".") { value = String(value.dropFirst()) }
            }
            values.insert(value)
        }
        let data = Data((values.sorted().joined(separator: "\n") + "\n").utf8)
        try validate(data, kind: kind)
        return (data, RuleVersion(revision: revision, sourceDate: date, sha256: data.rulesSHA256, source: repo))
    }
    func update(apply: @escaping (@escaping (Error?) -> Void) -> Void) {
        guard !updating else { return }; updating = true
        queue.async {
            var results: [RuleUpdateResult] = []
            do { try self.snapshot() }
            catch { DispatchQueue.main.async { self.updating = false; self.present("规则更新失败", summary: "无法建立恢复副本，未替换任何规则。", detail: error.localizedDescription) }; return }
            for kind in RuleKind.allCases {
                let old = self.version(kind)
                var item = RuleUpdateResult(kind: kind, old: old, new: nil, state: "更新失败", reason: "")
                do {
                    let (data, incoming) = try self.download(kind); item.new = incoming
                    switch old?.replacement(for: incoming) ?? .replace {
                    case .same: item.state = "已是最新"; item.reason = "与下载源一致，未替换现有规则。"
                    case .older: item.state = "保留较新版本"; item.reason = "下载版本更旧，已跳过，避免降级。"
                    case .unknown: item.state = "未替换"; item.reason = "内容不同，但无法确认下载版本更新；已保留当前规则。"
                    case .replace:
                        try self.save(kind, data: data, version: incoming); item.state = "已下载"; item.reason = "等待应用。"
                    }
                } catch {
                    let retained = old != nil && self.version(kind)?.sha256 == old?.sha256
                    item.reason = error.localizedDescription + (retained ? "\n未替换，继续使用更新前版本。" : "\n当前没有已确认可用的本地副本；运行配置尚未切换。")
                }
                results.append(item)
            }
            DispatchQueue.main.async {
                let downloaded = results.contains(where: { $0.changed })
                guard downloaded else {
                    try? FileManager.default.removeItem(at: self.journalURL); self.updating = false
                    let failures = results.filter { $0.state == "更新失败" }.count
                    self.present(failures == 0 ? "无需更新" : "规则更新未完成", summary: "本次未替换任何规则。\(failures == 0 ? "当前规则继续生效。" : "可用的原有规则继续使用。")", detail: results.map { $0.text }.joined(separator: "\n\n")); return
                }
                apply { error in
                    if let error = error {
                        do { try self.rollback() }
                        catch {
                            self.updating = false
                            self.present("规则恢复失败", summary: "新规则未确认生效，恢复旧文件也失败。请检查磁盘空间和权限。", detail: error.localizedDescription); return
                        }
                        apply { recoveryError in
                            self.updating = false
                            let summary = recoveryError == nil ? "新规则未能生效，已恢复更新前规则并重新应用。" : "旧规则文件已恢复，但运行配置恢复失败。请关闭代理后重新启用。"
                            self.present("新规则未能生效", summary: summary, detail: "应用失败原因：\(error.localizedDescription)\n\n" + results.map { item in item.kind.title + "\n继续保留：" + (item.old?.description ?? "无可用旧规则") }.joined(separator: "\n\n"))
                        }
                    } else {
                        try? FileManager.default.removeItem(at: self.journalURL); self.updating = false
                        let active = UserDefaults.standard.bool(forKey: "ShadowsocksOn") && ServerProfileManager.instance.activeProfileId != nil
                        for index in results.indices where results[index].changed {
                            let applies = active && results[index].kind.applies(capture: usingTUN() ? "tun" : "system", policy: routingPolicy())
                            results[index].state = applies ? "已更新并应用" : "已更新并保存"
                            let installed = results[index].old == nil ? "已安装可用规则" : "已替换旧规则"
                            results[index].reason = applies ? installed + "，当前运行规则已刷新。" : installed + (active ? "；当前策略不使用此项，切换到对应策略时应用。" : "；代理当前未运行，下次启用对应策略时应用。")
                        }
                        let failures = results.filter { $0.state == "更新失败" }.count
                        self.present(failures == 0 ? "分流规则已更新" : "部分规则更新成功", summary: failures == 0 ? "规则文件已保存，自定义规则和个人配置已保留。" : "成功项已更新，失败项保留原有可用规则。", detail: results.map { $0.text }.joined(separator: "\n\n"))
                    }
                }
            }
        }
    }
    func present(_ title: String, summary: String, detail: String) {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = summary
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 510, height: 300))
        scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        let text = NSTextView(frame: scroll.bounds); text.isEditable = false; text.isSelectable = true
        text.font = NSFont.systemFont(ofSize: 12); text.textContainerInset = NSSize(width: 10, height: 10)
        text.isVerticallyResizable = true; text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]; text.textContainer?.widthTracksTextView = true; text.string = detail
        scroll.documentView = text; alert.accessoryView = scroll; alert.addButton(withTitle: "确定")
        NSApp.activate(ignoringOtherApps: true); alert.runModal()
    }
}
