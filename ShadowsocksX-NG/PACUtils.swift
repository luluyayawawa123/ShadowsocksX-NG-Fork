//
//  PACUtils.swift
//  ShadowsocksX-NG
//
//  Created by 邱宇舟 on 16/6/9.
//  Copyright © 2016年 qiuyuzhou. All rights reserved.
//

import Cocoa
import Alamofire

let OldErrorPACRulesDirPath = NSHomeDirectory() + "/.ShadowsocksX-NE/"

let PACRulesDirPath = NSHomeDirectory() + "/.ShadowsocksX-NG/"
let PACUserRuleFilePath = PACRulesDirPath + "user-rule.txt"
let PACFilePath = PACRulesDirPath + "gfwlist.js"
let GFWListFilePath = PACRulesDirPath + "gfwlist.txt"

func shouldInstallBundledGFWList() -> Bool {
    if !FileManager.default.fileExists(atPath: GFWListFilePath) {
        return true
    }
    guard let bundledPath = Bundle.main.path(forResource: "gfwlist", ofType: "txt"),
        let bundledDate = gfwListModifiedDate(at: bundledPath) else {
        return false
    }
    guard let localDate = gfwListModifiedDate(at: GFWListFilePath) else {
        return true
    }
    return bundledDate > localDate
}


// Use the active proxy endpoint consistently when regenerating PAC rules.
private func pacProxyDirective() -> String? {
    let defaults = UserDefaults.standard
    let useHTTP = defaults.bool(forKey: "LocalHTTPOn")
    let prefix = useHTTP ? "LocalHTTP" : "LocalSocks5"
    guard let address = defaults.string(forKey: "\(prefix).ListenAddress") else {
        return nil
    }
    let port = defaults.integer(forKey: "\(prefix).ListenPort")
    var sin6 = sockaddr_in6()
    let host = address.withCString { inet_pton(AF_INET6, $0, &sin6.sin6_addr) } == 1 ? "[\(address)]" : address
    let endpoint = "\(host):\(port)"
    let fallback = !usingTUN() && routingPolicy() == "mainland" ? "" : " DIRECT;"
    return useHTTP ? "PROXY \(endpoint);\(fallback)" : "SOCKS5 \(endpoint); SOCKS \(endpoint);\(fallback)"
}

func SyncPac() {
    let defaults = UserDefaults.standard
    guard let proxy = pacProxyDirective() else { return }
    // The version also refreshes existing PAC files with the loopback bypass.
    let signature = "2|\(routingPolicy())|\(proxy)"
    if defaults.string(forKey: "PAC.ProxySignature") != signature ||
        !FileManager.default.fileExists(atPath: PACFilePath) || shouldInstallBundledGFWList() {
        if !GeneratePACFile() {
            NSLog("GeneratePACFile failed!")
        }
    }
}

private(set) var PACGenerationError: String?

func GeneratePACFile() -> Bool {
    PACGenerationError = nil
    let fileMgr = FileManager.default
    // Maker the dir if rulesDirPath is not exesited.
    if !fileMgr.fileExists(atPath: PACRulesDirPath) {
        do {
            if fileMgr.fileExists(atPath: OldErrorPACRulesDirPath) {
                try fileMgr.moveItem(atPath: OldErrorPACRulesDirPath, toPath: PACRulesDirPath)
            } else {
                try fileMgr.createDirectory(atPath: PACRulesDirPath
                    , withIntermediateDirectories: true, attributes: nil)
            }
        } catch {
            NSLog("Create PAC rules directory failed: \(error)")
            return false
        }
    }
    
    // Install the bundled list only when it is newer than the local list.
    if shouldInstallBundledGFWList() {
        do {
            guard let src = Bundle.main.url(forResource: "gfwlist", withExtension: "txt") else {
                return false
            }
            try Data(contentsOf: src).write(to: URL(fileURLWithPath: GFWListFilePath), options: .atomic)
        } catch {
            NSLog("Install bundled GFWList failed: \(error)")
            return false
        }
    }
    
    // If user-rule.txt is not exsited, copy from bundle
    if !fileMgr.fileExists(atPath: PACUserRuleFilePath) {
        guard let src = Bundle.main.path(forResource: "user-rule", ofType: "txt") else {
            return false
        }
        do {
            try fileMgr.copyItem(atPath: src, toPath: PACUserRuleFilePath)
        } catch {
            NSLog("Install user-rule.txt failed: \(error)")
            return false
        }
    }
    
    guard let proxy = pacProxyDirective() else {
        return false
    }

    do {
        let gfwlist = try String(contentsOfFile: GFWListFilePath, encoding: String.Encoding.utf8)
        if let data = Data(base64Encoded: gfwlist, options: .ignoreUnknownCharacters) {
            guard let str = String(data: data, encoding: .utf8), str.hasPrefix("[AutoProxy") else {
                return false
            }
            var lines = str.components(separatedBy: CharacterSet.newlines)
            var userRules: [String] = []
            
            do {
                let userRuleStr = try String(contentsOfFile: PACUserRuleFilePath, encoding: String.Encoding.utf8)
                let userRuleLines = userRuleStr.components(separatedBy: CharacterSet.newlines)
                userRules = userRuleLines.filter { !$0.isEmpty && !$0.hasPrefix("!") && !$0.hasPrefix("[") }
                
                lines = userRuleLines + lines.filter { (line) in
                    // ignore the rule from gwf if user provide same rule for the same url
                    var i = line.startIndex
                    while i < line.endIndex {
                        if line[i] == "@" || line[i] == "|" {
                            i = line.index(after: i)
                            continue
                        }
                        break
                    }
                    if i == line.startIndex {
                        return !userRuleLines.contains(line)
                    }
                    return !userRuleLines.contains(String(line[i...]))
                }
            } catch {
                NSLog("Read user-rule.txt failed: \(error)")
                return false
            }
            
            // Filter empty and comment lines
            lines = lines.filter({ (s: String) -> Bool in
                if s.isEmpty {
                    return false
                }
                let c = s[s.startIndex]
                if c == "!" || c == "[" {
                    return false
                }
                return true
            })
            
            do {
                // rule lines to json array
                let mainland = !usingTUN() && routingPolicy() == "mainland"
                let rulesJsonData: Data
                    = try JSONSerialization.data(withJSONObject: mainland ? [] : lines, options: .prettyPrinted)
                guard let rulesJsonStr = String(data: rulesJsonData, encoding: .utf8),
                    let jsPath = Bundle.main.url(forResource: "abp", withExtension: "js"),
                    let jsStr = try? String(contentsOf: jsPath, encoding: .utf8) else {
                    return false
                }
                
                // Get raw pac js
                var updatedJS = jsStr
                
                let userData = try JSONSerialization.data(withJSONObject: userRules, options: [])
                updatedJS = updatedJS.replacingOccurrences(of: "__USER_RULES__", with: String(data: userData, encoding: .utf8)!)
                // Replace rules placeholder in pac js
                updatedJS = updatedJS.replacingOccurrences(of: "__RULES__"
                    , with: rulesJsonStr)
                updatedJS = updatedJS.replacingOccurrences(of: "__PROXY__", with: proxy)

                let domains = mainland ? try RuleStore.shared.values(.mainlandDomains) : []
                let domainData = try JSONSerialization.data(withJSONObject: ["packed": compactPACDomains(domains)], options: [])
                updatedJS = updatedJS.replacingOccurrences(of: "__MAINLAND__", with: mainland ? "true" : "false")
                updatedJS = updatedJS.replacingOccurrences(of: "__DIRECT_DOMAINS__", with: String(data: domainData, encoding: .utf8)!)
                // Write the pac js to file.
                guard let pacData = updatedJS.data(using: .utf8) else {
                    return false
                }
                guard pacData.count < 1_048_576 else {
                    PACGenerationError = "生成的 PAC 超过浏览器的 1 MB 限制，未应用新规则。请减少自定义规则，或使用 TUN 模式。"
                    NSLog("%@", PACGenerationError!)
                    return false
                }
                try pacData.write(to: URL(fileURLWithPath: PACFilePath), options: .atomic)
                UserDefaults.standard.set("2|\(routingPolicy())|\(proxy)", forKey: "PAC.ProxySignature")
                
                return true
            } catch {
                NSLog("Generate PAC file failed: \(error)")
            }
        }
        
    } catch {
        NSLog("Not found gfwlist.txt")
    }
    return false
}

// Kept as an entry point for the existing menu action.
func UpdatePACFromGFWList() {
    (NSApp.delegate as? AppDelegate)?.updateRoutingRules()
}
