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
    if [[ -n "${VERSION:-}" && "$#" == 1 ]]; then
        dmg="dist/SilkDesk-$VERSION-${ARCH:-arm64}.dmg"
    else
        dmg="dist/SilkDesk-Permissions-$GITHUB_RUN_NUMBER-$label-${ARCH:-arm64}.dmg"
    fi
    hdiutil create -volname "SilkDesk ${VERSION:-$GITHUB_RUN_NUMBER-$label}" -srcfolder "$src" -format UDZO "$dmg"
    hdiutil verify "$dmg"
    mount="$RUNNER_TEMP/verify-image-$label"
    hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$dmg"
    mounts+=("$mount")
    [[ $(readlink "$mount/Applications") == /Applications ]] || exit 1
    app="$mount/SilkDesk.app"
    plist="$app/Contents/Info.plist"
    if [[ "${CHANNEL:-}" == stable && "$#" == 1 ]]; then
        [[ $(/usr/libexec/PlistBuddy -c 'Print :SilkDeskVersion' "$plist") == "$VERSION" ]] || exit 1
        [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist") == "1.$GITHUB_RUN_NUMBER.1" ]] || exit 1
        if /usr/libexec/PlistBuddy -c 'Print :SilkDeskPreview' "$plist" &>/dev/null; then exit 1; fi
    else
        [[ $(/usr/libexec/PlistBuddy -c 'Print :SilkDeskPreview' "$plist") == "$GITHUB_RUN_NUMBER$label" ]] || exit 1
    fi
    installed+=("$app")
    (cd dist && shasum -a 256 "${dmg##*/}") | tee "$dmg.sha256" | tee -a "$GITHUB_STEP_SUMMARY"
done
bash macos/preview-verify.sh "$pin" "${installed[@]}"
