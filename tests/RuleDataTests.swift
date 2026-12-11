import Cocoa

func check(_ condition: Bool) { precondition(condition) }

@main struct RuleDataTests {
    static func main() throws {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let store = RuleStore(bundleURL: source)
        try FileManager.default.createDirectory(atPath: OldErrorPACRulesDirPath, withIntermediateDirectories: true, attributes: nil)
        try Data("||legacy.example\n".utf8).write(to: URL(fileURLWithPath: OldErrorPACRulesDirPath + "user-rule.txt"))
        try Data("personal settings".utf8).write(to: URL(fileURLWithPath: OldErrorPACRulesDirPath + "other-settings.txt"))
        try store.installBundled()
        check(try String(contentsOfFile: PACRulesDirPath + "user-rule.txt", encoding: .utf8) == "||legacy.example\n")
        check(try String(contentsOfFile: PACRulesDirPath + "other-settings.txt", encoding: .utf8) == "personal settings")
        let mainlandDomains = try store.values(.mainlandDomains)
        check(mainlandDomains.contains("baidu.com"))
        let packed = ["packed": compactPACDomains(mainlandDomains)]
        let packedData = try JSONSerialization.data(withJSONObject: packed)
        check(packedData.count < 900_000)
        try packedData.write(to: URL(fileURLWithPath: testRoot + "/packed-domains.json"))
        check(try store.values(.mainlandIP).contains(where: { $0.contains(":") }))
        let good = try Data(contentsOf: source.appendingPathComponent("gfwlist.txt"))
        try store.validate(good, kind: .gfwlist)
        for kind in RuleKind.allCases {
            do { try store.validate(Data("<html>error</html>".utf8), kind: kind); fatalError("Invalid data accepted") }
            catch { }
        }
        check(RuleKind.gfwlist.applies(capture: "system", policy: "auto"))
        check(!RuleKind.gfwlist.applies(capture: "tun", policy: "mainland"))
        check(!RuleKind.mainlandIP.applies(capture: "system", policy: "mainland"))
        check(RuleKind.mainlandIP.applies(capture: "tun", policy: "mainland"))
        check(!RuleKind.mainlandDomains.applies(capture: "tun", policy: "global"))
        let old = RuleVersion(revision: "old", sourceDate: "2026-12-01T00:00:00Z", sha256: "a", source: "test")
        var incoming = old
        check(old.replacement(for: incoming) == .same)
        incoming.sha256 = "b"; precondition(old.replacement(for: incoming) == .unknown)
        incoming.sourceDate = "2026-11-01T00:00:00Z"; precondition(old.replacement(for: incoming) == .older)
        incoming.sourceDate = "2026-12-02T00:00:00Z"; precondition(old.replacement(for: incoming) == .replace)
        incoming.sourceDate = ""; precondition(old.replacement(for: incoming) == .unknown)
        check(Data("abc".utf8).rulesSHA256 == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let original = try Data(contentsOf: RuleKind.mainlandDomains.url)
        let customURL = URL(fileURLWithPath: PACRulesDirPath + "user-rule.txt")
        try Data("||custom.example\n".utf8).write(to: customURL)
        try good.write(to: RuleKind.gfwlist.url)
        try Data("original PAC".utf8).write(to: URL(fileURLWithPath: PACFilePath))
        try store.snapshot()
        try Data("damaged".utf8).write(to: RuleKind.mainlandDomains.url)
        try Data("new PAC".utf8).write(to: URL(fileURLWithPath: PACFilePath))
        try store.rollback()
        check(try Data(contentsOf: RuleKind.mainlandDomains.url) == original)
        check(try String(contentsOfFile: PACFilePath, encoding: .utf8) == "original PAC")
        check(try String(contentsOf: customURL, encoding: .utf8) == "||custom.example\n")
        // A newer online snapshot must survive reinstalling an older bundled snapshot.
        var manifest = try JSONDecoder().decode([String: RuleVersion].self, from: Data(contentsOf: store.metadataURL))
        let futureData = original + Data("future.example\n".utf8)
        manifest[RuleKind.mainlandDomains.rawValue]!.sourceDate = "2099-01-01T00:00:00Z"
        manifest[RuleKind.mainlandDomains.rawValue]!.sha256 = futureData.rulesSHA256
        try futureData.write(to: RuleKind.mainlandDomains.url)
        try JSONEncoder().encode(manifest).write(to: store.metadataURL)
        try store.installBundled()
        check(try Data(contentsOf: RuleKind.mainlandDomains.url) == futureData)
        let custom = try TUNRequestBuilder.customRules("||proxy.example\n@@||direct.example\n")
        check(custom.count == 2 && custom.first?["outbound"] as? String == "direct")
        do { _ = try TUNRequestBuilder.customRules("|https://example.com/private"); fatalError("Unsupported URL rule silently accepted") }
        catch { }
        print("PASS: source versions, no downgrade, validation, SHA-256, transaction rollback, custom-rule preservation")
    }
}
