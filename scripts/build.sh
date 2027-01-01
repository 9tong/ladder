#!/bin/zsh
# 编译并打包成 build/Ladder.app
set -euo pipefail
cd "$(dirname "$0")/.."
# 标明实际使用的 SDK 版本。SwiftPM 会把它写成最低系统版本，系统就会按旧外观绘制窗口，看不到 Liquid Glass。
SDK=$(xcrun --sdk macosx --show-sdk-version)
swift build -c release -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$SDK"
OUT=build/Ladder.app
# 在临时目录里组装和签名：“文稿”文件夹可能会给文件加上扩展属性，破坏签名校验。
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
APP="$TMP/Ladder.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Ladder "$APP/Contents/MacOS/Ladder"
# 去掉调试符号，里面带有本机的文件夹路径。
strip -S -x "$APP/Contents/MacOS/Ladder"
cp -R Resources/en.lproj Resources/zh-Hans.lproj "$APP/Contents/Resources/"
# 图标是 Icon Composer 文档，编译出带 Liquid Glass 效果的 Assets.car，以及旧系统用的 icns。
xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$APP/Contents/Resources" --app-icon AppIcon --platform macosx \
  --minimum-deployment-target 14.0 --output-partial-info-plist "$TMP/icon.plist" >/dev/null
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.ladder.app</string>
<key>CFBundleName</key><string>Ladder</string>
<key>CFBundleExecutable</key><string>Ladder</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.9.1</string>
<key>CFBundleVersion</key><string>15</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
# 用登录钥匙串里的「Ladder Local Signing」自签名证书：签名身份不变，更新后系统授权仍然有效。
# 没有这张证书时退回临时签名，那样每次重新编译都要重新授权。
CERT="Ladder Local Signing"
if [[ -z "${SIGN_ID:-}" ]] && security find-certificate -c "$CERT" >/dev/null 2>&1; then SIGN_ID="$CERT"; fi
xattr -cr "$APP"
codesign --force --sign "${SIGN_ID:--}" --identifier local.ladder.app "$APP"
codesign --verify --strict "$APP"
mkdir -p build
rm -rf "$OUT"
ditto --noextattr --norsrc "$APP" "$OUT"
echo "已生成 $PWD/$OUT"
if [[ "${1:-}" == "--install" ]]; then
  rm -rf /Applications/Ladder.app
  ditto --noextattr --norsrc "$APP" /Applications/Ladder.app
  echo "已安装 /Applications/Ladder.app"
fi
