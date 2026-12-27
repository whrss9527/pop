#!/usr/bin/env bash
# 只构建一个独立测试包。不会安装或启动 Pop，也不使用开发者签名身份。
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
OUT="${1:-$(mktemp -d "$PWD/build/translation-lab.XXXXXXXX")}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
APP="$OUT/Pop Translation Lab.app"
if [[ -e "$APP" ]]; then echo "Output already exists: $APP" >&2; exit 1; fi
xcodegen generate > "$OUT/generate.log"
xcodebuild build -project Pop.xcodeproj -scheme PopTranslationLab -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath "$OUT/DerivedData" -jobs 4 \
  -disableAutomaticPackageResolution -skipPackageUpdates CODE_SIGNING_ALLOWED=NO > "$OUT/build.log" 2>&1
ditto "$OUT/DerivedData/Build/Products/Debug/PopTranslationLab.app" "$APP"
codesign --force --sign - --entitlements Config/PopUIFixture.entitlements "$APP"
codesign --verify --deep --strict "$APP"
echo "$APP"
