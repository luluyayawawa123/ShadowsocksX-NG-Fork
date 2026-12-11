#!/bin/bash
# The user quits the app; this script removes the app and its residual files.
set -euo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
APP_ID='com.qiuyuzhou.ShadowsocksX-NG'
LOGIN_ID="$APP_ID.LaunchHelper"
SYSTEM_DIR='/Library/Application Support/ShadowsocksX-NG'
HELPER="$SYSTEM_DIR/proxy_conf_helper"
TASK_UID=$(id -u)
TASK_HOME="$HOME"
ERRORS=0
remove_path() {
    local scope="$1" target="$2"
    if [[ ! -e "$target" && ! -L "$target" ]]; then
        printf '[不存在，跳过] %s\n' "$target"
        return 0
    fi
    printf '\n删除明细（目录包含全部内容）：%s\n' "$target"
    if { if [[ "$scope" == system ]]; then sudo rm -rfv -- "$target"; else rm -rfv -- "$target"; fi; }; then
        printf '[已删除] %s\n' "$target"
    else
        printf '[删除失败，可能仅删除了部分内容] %s\n' "$target" >&2
        ERRORS=$((ERRORS + 1))
    fi
}
PAUSE=0
[[ $# -eq 0 && -t 0 ]] && PAUSE=1
finish() {
    local result="$1"
    trap - EXIT
    if [[ $result -ne 0 ]]; then printf '\n清理未完成，请查看上面的错误。\n' >&2; fi
    if [[ $PAUSE -eq 1 ]]; then read -r -p '按回车关闭窗口…' _ || true; fi
    exit "$result"
}
trap 'finish "$?"' EXIT
fail() { printf '错误：%s\n' "$*" >&2; exit 1; }
preferences_remain() {
    local contents
    contents=$(defaults "$@" 2>/dev/null) || return 1
    contents=$(printf '%s' "$contents" | tr -d '[:space:]')
    [[ -n "$contents" && "$contents" != '{}' ]]
}
[[ $(uname -s) == Darwin ]] || fail '仅适用于 macOS。'
[[ "$TASK_UID" -ne 0 ]] || fail '直接双击运行，不要对整个脚本使用 sudo。'
[[ -d "$TASK_HOME" && "$TASK_HOME" != / && "$TASK_HOME" != /Users ]] || fail '用户目录无效。'
[[ $(stat -f '%u' "$TASK_HOME") == "$TASK_UID" ]] || fail '用户目录不属于当前用户。'
case "${1:-}" in
    --dry-run)
        printf '仅预览：将删除应用，以及本软件的节点、规则、偏好设置、缓存、日志、后台服务和管理员辅助程序。\n'
        printf '应用：/Applications/ShadowsocksX-NG.app、%s/Applications/ShadowsocksX-NG.app\n' "$TASK_HOME"
        printf '用户数据：%s/.ShadowsocksX-NG、%s/Library/Application Support/ShadowsocksX-NG\n' "$TASK_HOME" "$TASK_HOME"
        printf '系统辅助程序：%s\n未停止程序、未修改网络、未删除文件。\n' "$SYSTEM_DIR"
        exit 0 ;;
    '') ;;
    *) fail '支持的参数只有 --dry-run（仅预览）。' ;;
esac
# Never force-quit the app. Check again after confirmation before deleting anything.
if pgrep -x ShadowsocksX-NG >/dev/null; then fail '请先自己退出 ShadowsocksX-NG，再运行本脚本。'; fi
printf '\nShadowsocksX-NG 完全卸载\n'
printf '将永久删除“应用程序”中的 APP，以及节点、密码配置、自定义规则、设置和辅助程序。\n'
printf '下方会逐项列出删除结果；源码和 DMG/ZIP 安装包保留。\n'
read -r -p '确认卸载？[Y/N]：' answer
case "$answer" in Y|y) ;; *) printf '已取消，未删除文件。\n'; exit 0 ;; esac
printf '需要管理员密码，输入时不会显示字符。\n'
sudo -v
if pgrep -x ShadowsocksX-NG >/dev/null; then fail '软件正在运行，请正常退出后重新运行脚本。尚未删除文件。'; fi
for app_path in /Applications/ShadowsocksX-NG.app "$TASK_HOME/Applications/ShadowsocksX-NG.app"; do
    if [[ -e "$app_path" ]]; then
        bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_path/Contents/Info.plist") || fail "无法确认应用身份：$app_path，尚未删除文件。"
        [[ "$bundle_id" == "$APP_ID" ]] || fail "应用标识不符，尚未删除文件：$app_path"
    fi
done

# Keep this safeguard: never delete a TUN DNS recovery record before restoring it.
if [[ -x "$HELPER" ]]; then
    version=$("$HELPER" -v) || fail '无法读取辅助程序版本，尚未删除文件。'
    major=${version%%.*}
    case "$major" in ''|*[!0-9]*) fail '辅助程序版本无效，尚未删除文件。';; esac
    if [[ $major -ge 2 ]]; then
        "$HELPER" --tun-stop || fail '本软件的 TUN/DNS 恢复失败，已保留辅助程序和恢复记录。'
    fi
fi
[[ ! -e "$SYSTEM_DIR/tun-state/session.json" ]] || fail 'TUN/DNS 仍有待恢复记录，先保留文件。请安装同版软件，正常退出后重试。'

printf '\n── 应用程序 ──\n'
remove_path system /Applications/ShadowsocksX-NG.app
remove_path user "$TASK_HOME/Applications/ShadowsocksX-NG.app"
printf '\n── 后台服务和辅助程序 ──\n'
LABELS=(com.qiuyuzhou.shadowsocksX-NG.local com.qiuyuzhou.shadowsocksX-NG.http com.qiuyuzhou.shadowsocksX-NG.kcptun "$LOGIN_ID")
for label in "${LABELS[@]}"; do
    launchctl bootout "gui/$TASK_UID/$label" >/dev/null 2>&1 || true
    launchctl bootout "user/$TASK_UID/$label" >/dev/null 2>&1 || true
    sudo launchctl bootout "system/$label" >/dev/null 2>&1 || true
    remove_path user "$TASK_HOME/Library/LaunchAgents/$label.plist"
    remove_path system "/Library/LaunchAgents/$label.plist"
    remove_path system "/Library/LaunchDaemons/$label.plist"
done
sudo launchctl bootout system/com.shadowsocksx-ng.tun-recovery >/dev/null 2>&1 || true
remove_path system /Library/LaunchDaemons/com.shadowsocksx-ng.tun-recovery.plist
remove_path system "$SYSTEM_DIR"

printf '\n── 用户配置和日志 ──\n'
for target in "$TASK_HOME/.ShadowsocksX-NG" "$TASK_HOME/.ShadowsocksX-NE" \
    "$TASK_HOME/Library/Application Support/ShadowsocksX-NG" \
    "$TASK_HOME/Library/Logs/ss-local.log" "$TASK_HOME/Library/Logs/privoxy.log"; do
    remove_path user "$target"
done
shopt -s nullglob
for identifier in "$APP_ID" "$LOGIN_ID"; do
    if defaults delete "$identifier" >/dev/null 2>&1; then printf '[已清除偏好设置] %s\n' "$identifier"; fi
    if defaults -currentHost delete "$identifier" >/dev/null 2>&1; then printf '[已清除本机偏好设置] %s\n' "$identifier"; fi
    for target in "$TASK_HOME/Library/Preferences/$identifier.plist" \
        "$TASK_HOME/Library/Caches/$identifier" \
        "$TASK_HOME/Library/Application Support/$identifier" \
        "$TASK_HOME/Library/Saved Application State/$identifier.savedState" \
        "$TASK_HOME/Library/HTTPStorages/$identifier" \
        "$TASK_HOME/Library/HTTPStorages/$identifier.binarycookies" \
        "$TASK_HOME/Library/WebKit/$identifier" \
        "$TASK_HOME/Library/Application Scripts/$identifier" \
        "$TASK_HOME/Library/Preferences/ByHost/$identifier."*.plist \
        "$TASK_HOME/Library/Containers/$identifier"; do
        remove_path user "$target"
    done
    # Verify through the preferences service too, so a cached domain cannot
    # silently survive a successful filesystem deletion.
    if preferences_remain read "$identifier" || preferences_remain -currentHost read "$identifier"; then
        printf '[清理失败，仍有偏好设置] %s\n' "$identifier" >&2
        ERRORS=$((ERRORS + 1))
    else
        printf '[已确认无旧偏好设置] %s\n' "$identifier"
    fi
done
for target in "$TASK_HOME/Library/Logs/DiagnosticReports/"ShadowsocksX-NG*.ips \
    "$TASK_HOME/Library/Logs/DiagnosticReports/"ShadowsocksX-NG*.crash; do
    remove_path user "$target"
done
[[ "$ERRORS" -eq 0 ]] || fail "有 $ERRORS 项未能完全删除，请查看上面的具体路径和错误。"
printf '\n卸载完成：应用及上述配置、辅助文件已清理。下次安装将使用默认设置。\n'
