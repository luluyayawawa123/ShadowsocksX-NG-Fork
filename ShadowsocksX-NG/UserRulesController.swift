//
//  UserRulesController.swift
//  ShadowsocksX-NG
//
//  Created by 周斌佳 on 16/8/1.
//  Copyright © 2016年 qiuyuzhou. All rights reserved.
//

import Cocoa

class UserRulesController: NSWindowController {

    @IBOutlet var userRulesView: NSTextView!

    override func windowDidLoad() {
        super.windowDidLoad()

        let fileMgr = FileManager.default
        if !fileMgr.fileExists(atPath: PACUserRuleFilePath) {
            let src = Bundle.main.path(forResource: "user-rule", ofType: "txt")
            try! fileMgr.copyItem(atPath: src!, toPath: PACUserRuleFilePath)
        }

        let str = try? String(contentsOfFile: PACUserRuleFilePath, encoding: String.Encoding.utf8)
        userRulesView.string = str!
    }
    
    @IBAction func didCancel(_ sender: AnyObject) {
        window?.performClose(self)
    }

    @IBAction func didOK(_ sender: AnyObject) {
        if let str = userRulesView?.string {
            if usingTUN() {
                do {
                    // Refuse unsupported syntax before replacing the user's file.
                    _ = try TUNRequestBuilder.customRules(str)
                    try Data(str.utf8).write(to: URL(fileURLWithPath: PACUserRuleFilePath), options: .atomic)
                    (NSApp.delegate as? AppDelegate)?.applyRoutingConfiguration(recoverOnFailure: true) { error in
                        guard error == nil else { return } // Routing recovery already explains failures.
                        let active = UserDefaults.standard.bool(forKey: "ShadowsocksOn") && ServerProfileManager.instance.activeProfileId != nil
                        let alert = NSAlert(); alert.messageText = "自定义规则已保存"
                        alert.informativeText = active ? "TUN 已应用新的自定义规则。" : "下次启用 TUN 时应用。"
                        alert.addButton(withTitle: "确定"); alert.runModal()
                    }
                    window?.performClose(self)
                } catch {
                    let alert = NSAlert(); alert.messageText = "自定义规则未保存"
                    alert.informativeText = error.localizedDescription
                    alert.addButton(withTitle: "确定"); alert.runModal()
                }
                return
            }
            do {
                try str.data(using: String.Encoding.utf8)?.write(to: URL(fileURLWithPath: PACUserRuleFilePath), options: .atomic)

                if GeneratePACFile() {
                    // Popup a user notification
                    let notification = NSUserNotification()
                    notification.title = "PAC has been updated by User Rules.".localized
                    NSUserNotificationCenter.default
                        .deliver(notification)
                } else {
                    let notification = NSUserNotification()
                    notification.title = "It's failed to update PAC by User Rules.".localized
                    NSUserNotificationCenter.default
                        .deliver(notification)
                }
            } catch {}
        }
        window?.performClose(self)
    }
}
