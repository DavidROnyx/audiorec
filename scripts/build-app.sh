#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
cd "$project_dir"

if [[ ! -x /opt/homebrew/bin/lame && ! -x /usr/local/bin/lame && ! -x /usr/bin/lame ]]; then
    print -u2 "The LAME MP3 encoder is required. Install it with: brew install lame"
    exit 1
fi

swift build -c release

app_dir="$project_dir/dist/AudioRec.app"
mkdir -p "$app_dir/Contents/MacOS"
mkdir -p "$app_dir/Contents/Resources"
cp "$project_dir/.build/release/AudioRec" "$app_dir/Contents/MacOS/AudioRec"
cp "$project_dir/Info.plist" "$app_dir/Contents/Info.plist"
cp "$project_dir/Assets/AppIcon.icns" "$app_dir/Contents/Resources/AudioRecIcon.icns"
cp "$project_dir/Assets/AppIcon.png" "$app_dir/Contents/Resources/AudioRecIcon.png"
codesign \
    --force \
    --deep \
    --sign - \
    --identifier "fr.audiorec.app" \
    --requirements '=designated => identifier "fr.audiorec.app"' \
    "$app_dir"

print "Application created at: $app_dir"
