#!/bin/bash
set -euo pipefail
pin=$(cat "$RUNNER_TEMP/expected-leaf")
if [[ $GITHUB_REF == refs/heads/main ]]; then
    [[ "$pin" == "$(cat macos/Packaging/PreviewSigning.sha256)" ]] || exit 1
fi
mounts=()
cleanup() {
    for m in "${mounts[@]}"; do hdiutil detach "$m" || true; done
}
trap cleanup EXIT
mkdir -p dist
installed=()
for label in "$@"; do
    [[ $label == A || $label == B ]] || exit 1
    src="$RUNNER_TEMP/preview-$label"
    ln -s /Applications "$src/Applications"
    dmg="dist/TailRemote-Permissions-$GITHUB_RUN_NUMBER-$label-arm64.dmg"
    hdiutil create -volname "TailRemote $GITHUB_RUN_NUMBER-$label" -srcfolder "$src" -format UDZO "$dmg"
    hdiutil verify "$dmg"
    mount="$RUNNER_TEMP/verify-image-$label"
    hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$dmg"
    mounts+=("$mount")
    [[ $(readlink "$mount/Applications") == /Applications ]] || exit 1
    app="$mount/TailRemote.app"
    [[ $(/usr/libexec/PlistBuddy -c 'Print :TailRemotePreview' "$app/Contents/Info.plist") == "$GITHUB_RUN_NUMBER$label" ]] || exit 1
    installed+=("$app")
    (cd dist && shasum -a 256 "${dmg##*/}") | tee "$dmg.sha256" | tee -a "$GITHUB_STEP_SUMMARY"
done
bash macos/preview-verify.sh "$pin" "${installed[@]}"
