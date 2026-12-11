#!/bin/sh

#  install_helper.sh
#  shadowsocks
#
#  Created by clowwindy on 14-3-15.

cd "$(dirname "${BASH_SOURCE[0]}")"

set -e
helper_dir="/Library/Application Support/ShadowsocksX-NG"
sudo install -d -o root -g wheel -m 755 "$helper_dir"
# Install the core before publishing the helper version that can start it.
sudo install -o root -g wheel -m 755 sing-box "$helper_dir/sing-box"
sudo install -o root -g wheel -m 4755 proxy_conf_helper "$helper_dir/proxy_conf_helper"

sudo install -o root -g wheel -m 644 tun-recovery.plist /Library/LaunchDaemons/com.shadowsocksx-ng.tun-recovery.plist
# A one-shot boot recovery also runs once after installation. It only restores
# stale sessions and leaves a live TUN supervisor untouched.
sudo launchctl bootout system/com.shadowsocksx-ng.tun-recovery >/dev/null 2>&1 || true
sudo launchctl bootstrap system /Library/LaunchDaemons/com.shadowsocksx-ng.tun-recovery.plist

echo done
