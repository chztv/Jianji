#!/bin/zsh
# Build 笺记 (Jianji) as a universal macOS 13+ app bundle.
set -euo pipefail

ROOT="${0:A:h}"
SRC="$ROOT/Sources"
APP="$ROOT/笺记.app"
DIST="$ROOT/dist"

echo "==> Building 笺记.app (universal: arm64 + x86_64, macOS 13+)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

TMP_ARM="$(mktemp)"
TMP_X86="$(mktemp)"
trap 'rm -f "$TMP_ARM" "$TMP_X86"' EXIT

FILES=("$SRC/main.swift" "$SRC/Engine.swift" "$SRC/Views.swift" "$SRC/JianjiApp.swift")
swiftc -O -target arm64-apple-macosx13.0  "${FILES[@]}" -o "$TMP_ARM"
swiftc -O -target x86_64-apple-macosx13.0 "${FILES[@]}" -o "$TMP_X86"
lipo -create -output "$APP/Contents/MacOS/Jianji" "$TMP_ARM" "$TMP_X86"
chmod +x "$APP/Contents/MacOS/Jianji"

cp "$SRC/App-Info.plist" "$APP/Contents/Info.plist"
cp "$SRC/Jianji.icns" "$APP/Contents/Resources/Jianji.icns"
cp "$ROOT/Engine/shiori_md.py" "$APP/Contents/Resources/shiori_md.py"

# Fixed ad-hoc identity so macOS TCC remembers Automation grants across launches.
codesign --force --deep --sign - --identifier "local.jianji.app" "$APP"

mkdir -p "$DIST"
rm -f "$DIST/Jianji.zip"
(cd "$ROOT" && zip -qyr "$DIST/Jianji.zip" "笺记.app")

echo "==> Done: $APP"
echo "==> Release zip: $DIST/Jianji.zip"
lipo -info "$APP/Contents/MacOS/Jianji"
codesign -dv "$APP" 2>&1 | grep -E "Identifier|Signature"
