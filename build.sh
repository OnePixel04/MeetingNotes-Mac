#!/bin/zsh
set -euo pipefail
cd -- "${0:A:h}"
mkdir -p .build/module-cache
meeting_sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx26.0 -sdk "$meeting_sdk" -module-cache-path .build/module-cache Sources/MeetingNotes/*.swift -o .build/MeetingNotes
app=".build/会议记录.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/MeetingNotes "$app/Contents/MacOS/MeetingNotes"
cp resources/Info.plist "$app/Contents/Info.plist"
meeting_icon=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' resources/Info.plist)
cp "resources/$meeting_icon" "$app/Contents/Resources/$meeting_icon"
mkdir -p "$app/Contents/Resources/Engine"
meeting_engine="Engine"
sample="$app/Contents/Resources/Engine/setup-sample.wav"
/usr/bin/say -v Tingting -o "$sample" --data-format=LEI16@16000 '今天我们测试会议记录，检查语音识别和时间对齐是否正常。'
[[ -s "$sample" && $(stat -f%z "$sample") -gt 32000 ]] || { echo "请安装普通话 Tingting 系统语音并允许本机语音合成"; exit 1; }
for meeting_module in common.py archive.py backend.py worker.py mcp_server.py native_broker.py app_bridge.py lm_summary.py record_lifecycle.py organization.py environment_manager.py environment_smoke.py model-manifest.json environment-manifest.json requirements-lock.txt; do
    cp "$meeting_engine/$meeting_module" "$app/Contents/Resources/Engine/$meeting_module"
done
codesign --force --sign - --timestamp=none "$app"
echo "$PWD/$app"
