#!/bin/bash
# Exercise the actual keychain and image tools without production credentials.
set -euo pipefail
[[ $GITHUB_REF == refs/heads/lan-https && -z ${PREVIEW_P12:-} && -z ${PREVIEW_P12_PASSWORD:-} ]] || exit 1
dir=$(mktemp -d "$RUNNER_TEMP/fixture.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
export RUNNER_TEMP="$dir"
revision=0
for label in A B; do
    revision=$((revision+1))
    app="$dir/preview-$label/TailRemote.app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers"
    plist="$app/Contents/Info.plist"
    cp macos/Packaging/Info.plist "$plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 240.$GITHUB_RUN_NUMBER.$revision" "$plist"
    /usr/libexec/PlistBuddy -c "Add :TailRemotePreview string $GITHUB_RUN_NUMBER$label" "$plist"
    printf 'int main(void) { return %d; }\n' "$revision" | xcrun clang -x c - -arch arm64 -o "$app/Contents/MacOS/TailRemote"
    for helper in TailRemoteShield TailRemoteGateway; do
        cp "$app/Contents/MacOS/TailRemote" "$app/Contents/Helpers/$helper"
    done
done
a="$dir/preview-A/TailRemote.app"
b="$dir/preview-B/TailRemote.app"
bash macos/preview-sign.sh "$a" "$b"
pin=$(cat "$dir/expected-leaf")
bash macos/preview-verify.sh "$pin" "$a" "$b"
if bash macos/preview-verify.sh "$pin" "$a" "$a"; then exit 1; fi
if bash macos/preview-verify.sh "$(printf '%064d' 0)" "$a"; then exit 1; fi
bash macos/preview-package.sh A B
rm -f "dist/TailRemote-Permissions-$GITHUB_RUN_NUMBER-"{A,B}-arm64.dmg*
codesign --force -s - "$a"
if bash macos/preview-verify.sh "$pin" "$a"; then exit 1; fi
echo "Refused duplicate build, wrong pin and ad hoc signature"
