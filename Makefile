VERSION ?= 0.0.0
BUILD_NUMBER ?= 1

.PHONY: all
all: debug

.PHONY: debug
debug: deps/dist/.ipv4-built network-assets set-version
	xcodebuild -workspace ShadowsocksX-NG.xcworkspace -scheme ShadowsocksX-NG -configuration Debug ARCHS="x86_64 arm64" ONLY_ACTIVE_ARCH=NO CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) SYMROOT=$${PWD}/build

.PHONY: release
release: deps/dist/.ipv4-built network-assets set-version
	xcodebuild -workspace ShadowsocksX-NG.xcworkspace -scheme ShadowsocksX-NG -configuration Release ARCHS="x86_64 arm64" ONLY_ACTIVE_ARCH=NO CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) SYMROOT=$${PWD}/build

.PHONY: debug-dmg release-dmg
debug-dmg release-dmg: TARGET = $(subst -dmg,,$@)
debug-dmg release-dmg:
	t="$(TARGET)" && t="`tr '[:lower:]' '[:upper:]' <<< $${t:0:1}`$${t:1}" \
	  && rm -rf build/$${t}/ShadowsocksX-NG/ \
	  && mkdir build/$${t}/ShadowsocksX-NG \
	  && ditto build/$${t}/ShadowsocksX-NG.app build/$${t}/ShadowsocksX-NG/ShadowsocksX-NG.app \
	  && codesign --verify --deep --strict build/$${t}/ShadowsocksX-NG/ShadowsocksX-NG.app \
	  && ln -s /Applications build/$${t}/ShadowsocksX-NG/Applications \
	  && hdiutil create build/$${t}/ShadowsocksX-NG.dmg -ov -volname "ShadowsocksX-NG" -fs HFS+ -srcfolder build/$${t}/ShadowsocksX-NG/ \
          && rm -rf build/$${t}/ShadowsocksX-NG/

.PHONY: set-version
set-version:
	agvtool new-marketing-version $(VERSION)

deps/dist/.ipv4-built: deps/patch/shadowsocks-libev/ipv4-only.patch deps/Makefile
	$(MAKE) -C deps
	touch $@

.PHONY: clean
clean:
	$(MAKE) -C deps clean

.PHONY: network-assets
network-assets:
	python3 scripts/prepare-network-assets.py --core
