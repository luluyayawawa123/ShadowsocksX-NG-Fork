import Cocoa
let testRoot = ProcessInfo.processInfo.environment["SS_RULE_TEST_DIR"]!
let OldErrorPACRulesDirPath = testRoot + "/legacy/"
let PACRulesDirPath = testRoot + "/storage/"
let PACFilePath = PACRulesDirPath + "gfwlist.js"
let GFWListFilePath = PACRulesDirPath + "gfwlist.txt"
final class ServerProfileManager {
    static let instance = ServerProfileManager()
    var activeProfileId: String? = nil
}
