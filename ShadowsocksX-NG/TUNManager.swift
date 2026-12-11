import Cocoa

func usingTUN() -> Bool { return UserDefaults.standard.string(forKey: "TrafficCaptureMode") == "tun" }
func routingPolicy() -> String {
    return UserDefaults.standard.string(forKey: usingTUN() ? "TUNPolicy" : "ShadowsocksRunningMode") ?? (usingTUN() ? "mainland" : "auto")
}

struct TUNRequestBuilder {
    static func customRules(_ text: String) throws -> [[String: Any]] {
        var direct: [[String: Any]] = []; var proxy: [[String: Any]] = []
        for (index, raw) in text.components(separatedBy: .newlines).enumerated() {
            var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") { continue }
            let isDirect = line.hasPrefix("@@")
            if isDirect { line = String(line.dropFirst(2)) }
            if line.hasPrefix("||") { line = String(line.dropFirst(2)) }
            if line.hasSuffix("^") { line.removeLast() }
            if line.hasPrefix("*.") { line = String(line.dropFirst(2)) }
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
            guard !line.isEmpty, !line.hasPrefix("."), line.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
                throw RuleStore.failure("自定义规则第 \(index + 1) 行包含路径、通配符或其他无法直接用于 TUN 的语法。\n原文件已保留；请使用 ||example.com 或 @@||example.com 形式的域名规则。")
            }
            var v4 = in_addr(); var v6 = in6_addr()
            let isV4 = line.withCString { inet_pton(AF_INET, $0, &v4) == 1 }
            let isV6 = line.withCString { inet_pton(AF_INET6, $0, &v6) == 1 }
            let match = isV4 || isV6 ? "ip_cidr" : "domain_suffix"
            let value = isV4 ? line + "/32" : (isV6 ? line + "/128" : line.lowercased())
            let rule: [String: Any] = [match: [value], "outbound": isDirect ? "direct" : "proxy"]
            if isDirect { direct.append(rule) } else { proxy.append(rule) }
        }
        return direct + proxy
    }
    @available(macOS 11.0, *)
    static func make(policy: String, socksAddress: String, port: Int, nodeHost: String, userRules: String,
                     domains: [String], cidrs: [String]) throws -> Data {
        guard ["mainland", "global"].contains(policy) else { throw RuleStore.failure("TUN 仅支持大陆白名单和全局模式。") }
        guard ["127.0.0.1", "::1", "localhost", "0.0.0.0", "::"].contains(socksAddress) else {
            throw RuleStore.failure("TUN 需要本地 SOCKS5 服务。请把监听地址设为 127.0.0.1、::1 或本机通配地址。")
        }
        let request: [String: Any] = ["mode": policy, "socksAddress": socksAddress, "socksPort": port,
            "bootstrapDomains": nodeHost.contains(":") ? [] : [nodeHost], "domains": domains, "cidrs": cidrs,
            "customRules": try customRules(userRules)]
        return try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])
    }
}

final class TUNManager {
    static let shared = TUNManager()
    private let queue = DispatchQueue(label: "tun.lifecycle", qos: .userInitiated)
    private var manifest: Data?
    private let helper = "/Library/Application Support/ShadowsocksX-NG/proxy_conf_helper"
    private var monitor: Timer?
    var onUnexpectedStop: (() -> Void)?

    private func run(_ arguments: [String]) throws -> String {
        let task = Process(); task.launchPath = helper; task.arguments = arguments
        let output = Pipe(); let errors = Pipe(); task.standardOutput = output; task.standardError = errors
        if #available(macOS 10.13, *) { try task.run() } else { task.launch() }
        let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let detail = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw RuleStore.failure(detail.isEmpty ? "TUN 辅助程序执行失败，请检查管理员授权。" : detail) }
        return text
    }
    func configure(_ data: Data, completion: @escaping (Error?) -> Void) {
        queue.async {
            do {
                if self.manifest == data && (try? self.run(["--tun-status"])) == "running" {
                    DispatchQueue.main.async { completion(nil) }; return
                }
                let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ss-ng-tun-\(UUID().uuidString).json")
                try data.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                defer { try? FileManager.default.removeItem(at: url) }
                UserDefaults.standard.set(true, forKey: "TUN.NeedsRecovery")
                _ = try self.run(["--tun-start", String(ProcessInfo.processInfo.processIdentifier), url.path])
                self.manifest = data
                UserDefaults.standard.set(true, forKey: "TUN.NeedsRecovery")
                DispatchQueue.main.async {
                    self.monitor?.invalidate()
                    self.monitor = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in self.checkHealth() }
                    completion(nil)
                }
            } catch {
                self.manifest = nil
                do { _ = try self.run(["--tun-stop"]); UserDefaults.standard.set(false, forKey: "TUN.NeedsRecovery") }
                catch { /* Keep recovery flag so the next stop/start retries cleanup. */ }
                DispatchQueue.main.async { completion(error) }
            }
        }
    }
    private func checkHealth() {
        queue.async {
            guard self.manifest != nil else { return }
            let running = (try? self.run(["--tun-status"])) == "running"
            if !running {
                self.manifest = nil
                DispatchQueue.main.async { self.monitor?.invalidate(); self.onUnexpectedStop?() }
            }
        }
    }
    func stop(completion: @escaping (Error?) -> Void) {
        monitor?.invalidate(); monitor = nil
        queue.async {
            do {
                if self.manifest != nil || UserDefaults.standard.bool(forKey: "TUN.NeedsRecovery") {
                    _ = try self.run(["--tun-stop"])
                    self.manifest = nil; UserDefaults.standard.set(false, forKey: "TUN.NeedsRecovery")
                }
                DispatchQueue.main.async { completion(nil) }
            } catch { DispatchQueue.main.async { completion(error) } }
        }
    }
    func stopForTermination() {
        // The privileged supervisor also watches this app's PID as a crash safeguard.
        monitor?.invalidate()
        if UserDefaults.standard.bool(forKey: "TUN.NeedsRecovery") { _ = try? run(["--tun-stop"]) }
    }
}
