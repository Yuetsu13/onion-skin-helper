#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP="build/洋葱皮助手.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/module-cache
if [[ "${1:-}" == "--test" ]]; then
  xcrun swiftc -Onone OnionSkin.swift -module-cache-path build/module-cache -o build/OnionSkin-tests
  build/OnionSkin-tests --self-test
  exit 0
fi
xcrun swiftc -O OnionSkin.swift -module-cache-path build/module-cache -o "$APP/Contents/MacOS/OnionSkin"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/OnionIcon.icns"
cp AppIcon.png "$APP/Contents/Resources/OnionIcon.png"
codesign --force --sign - "$APP"
printf '已构建：%s\n' "$PWD/$APP"
