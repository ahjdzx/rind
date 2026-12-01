#!/bin/sh
# 把桌面应用打成可分发的 Rind.app，再封成 DMG。
#
# 用法：scripts/package-dmg.sh [输出目录]     （默认 target/dmg）
#       RIND_UNIVERSAL=1 scripts/package-dmg.sh   打通用包（arm64 + x86_64），发布流水线用这个
# 依赖：macOS（hdiutil / codesign / sips / iconutil / lipo）、Rust 工具链；版本号取自工作区 Cargo.toml。
# 架构：默认只打本机架构。通用包先按本机架构构建，再交叉编译另一个架构，用 lipo 合成一个
# 二进制；另一个架构的目标要先装好：rustup target add x86_64-apple-darwin（Intel 机器上是
# aarch64-apple-darwin）。
# 图标来自 assets/AppIcon-1024.png（scripts/make-brand-images.py 生成），这里转成 AppIcon.icns。
# 产物：<输出目录>/Rind-v<版本>.dmg（内含 Rind.app 与 /Applications 快捷方式）。
#
# 注意：这里只做 ad-hoc 签名（codesign --sign -）。没有 Developer ID，下载后首次
# 打开需要右键 →「打开」。Developer ID 签名与公证是 ROADMAP M4 剩下的部分。
set -eu

cd "$(dirname "$0")/.."

OUT="${1:-target/dmg}"
VERSION="$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml | head -1)"
if [ -z "$VERSION" ]; then
  echo "package-dmg: 从 Cargo.toml 读不到工作区版本号" >&2
  exit 1
fi

echo "==> 构建 rind-app ${VERSION}（--release）"
cargo build --release -p rind-app

TARGET_DIR="${CARGO_TARGET_DIR:-target}"
BIN="$TARGET_DIR/release/rind-app"
if [ ! -x "$BIN" ]; then
  echo "package-dmg: 找不到构建产物 $BIN" >&2
  exit 1
fi

if [ "${RIND_UNIVERSAL:-0}" = 1 ]; then
  # 本机架构已经在上面构建过，这里只补另一个，省一遍完整的 release 编译。
  case "$(lipo -archs "$BIN")" in
    arm64) OTHER="x86_64-apple-darwin" ;;
    x86_64) OTHER="aarch64-apple-darwin" ;;
    *)
      echo "package-dmg: 认不出 $BIN 的架构：$(lipo -archs "$BIN")" >&2
      exit 1
      ;;
  esac
  # 变量名后面紧跟全角字符时必须加花括号：macOS 的 /bin/sh 会把那几个字节算进变量名。
  echo "==> 构建另一个架构（${OTHER}）"
  cargo build --release -p rind-app --target "$OTHER"
  UNIVERSAL="$TARGET_DIR/release/rind-app-universal"
  lipo -create -output "$UNIVERSAL" "$BIN" "$TARGET_DIR/$OTHER/release/rind-app"
  # 一次只核对一个架构：新版 lipo 的 -verify_arch 不再接受多个架构名。
  for arch in arm64 x86_64; do
    lipo "$UNIVERSAL" -verify_arch "$arch"
  done
  BIN="$UNIVERSAL"
fi
echo "==> 架构：$(lipo -archs "$BIN")"

APP="$OUT/Rind.app"
STAGE="$OUT/stage"
rm -rf "$APP" "$STAGE"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$STAGE"
cp "$BIN" "$APP/Contents/MacOS/rind-app"

echo "==> 生成图标"
ICON_SRC="assets/AppIcon-1024.png"
ICONSET="$OUT/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$ICON_SRC" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" "$ICON_SRC" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil --convert icns "$ICONSET" --output "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>rind-app</string>
	<key>CFBundleIdentifier</key><string>dev.rind.Rind</string>
	<key>CFBundleName</key><string>Rind</string>
	<key>CFBundleDisplayName</key><string>Rind</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$VERSION</string>
	<key>CFBundleVersion</key><string>$VERSION</string>
	<key>LSMinimumSystemVersion</key><string>14.0</string>
	<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
	<key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

echo "==> ad-hoc 签名"
codesign --force --sign - "$APP"
codesign --verify --verbose=1 "$APP"

echo "==> 组装 DMG"
cp -R "$APP" "$STAGE/Rind.app"
ln -sf /Applications "$STAGE/Applications"
DMG="$OUT/Rind-v${VERSION}.dmg"
hdiutil create -volname "Rind" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
echo "==> 完成：$DMG"
shasum -a 256 "$DMG"
