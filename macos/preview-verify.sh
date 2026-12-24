#!/bin/bash
# Check signed bundles directly and again from the mounted disk images.
set -euo pipefail
fail() { echo "Preview verification failed: $*" >&2; exit 1; }
[[ $# -ge 2 && $# -le 3 ]] || fail "expected pin and one or two apps"
pin=$1
shift
[[ $pin =~ ^[0-9a-f]{64}$ ]] || fail "invalid certificate pin"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
index=0
for app in "$@"; do
    index=$((index+1))
    plist="$app/Contents/Info.plist"
    [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist") == org.eu.doufei.silkdesk ]] || fail "bundle identifier"
    build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
    [[ -n "$build" ]] || fail "missing build"
    echo "Verifying $build"
    codesign --verify --deep --strict --verbose=2 "$app"
    for component in app shield gateway; do
        case "$component" in
            app) target=$app; binary="$app/Contents/MacOS/SilkDesk"; id=org.eu.doufei.silkdesk ;;
            shield) target="$app/Contents/Helpers/SilkDeskShield"; binary=$target; id=org.eu.doufei.silkdesk.shield ;;
            gateway) target="$app/Contents/Helpers/SilkDeskGateway"; binary=$target; id=org.eu.doufei.silkdesk.gateway ;;
        esac
        [[ -x "$binary" && $(xcrun lipo -archs "$binary") == "${ARCH:-arm64}" ]] || fail "expected ${ARCH:-arm64} executable"
        prefix="$dir/$index-$component"
        codesign --verify --strict "$target"
        codesign -d --extract-certificates="$prefix-cert" "$target"
        [[ $(shasum -a 256 "$prefix-cert0" | awk '{print $1}') == "$pin" ]] || fail "unexpected signing certificate"
        meta=$(codesign --display --verbose=4 "$target" 2>&1)
        grep -Fxq "Identifier=$id" <<< "$meta"
        ! grep -Fq 'Signature=adhoc' <<< "$meta" || exit 1
        hash=$(awk -F= '/^CDHash=/{print $2}' <<< "$meta")
        [[ -n "$hash" ]] || fail "missing CDHash"
        echo "$component $id CDHash $hash"
        codesign --display -r "$prefix.raw" "$target"
        sed 's/^designated => //' "$prefix.raw" > "$prefix.req"
        grep -Eq 'anchor |certificate ' "$prefix.req"
        if grep -qi cdhash "$prefix.req"; then echo "Build-specific requirement"; exit 1; fi
        if [[ $index == 1 ]]; then
            printf '%s' "$target" > "$dir/$component.path"
            printf '%s' "$hash" > "$dir/$component.hash"
        else
            if [[ "$component" == app ]]; then
                if [[ "$build" == "$first" || "$hash" == "$(cat "$dir/$component.hash")" ]]; then
                    fail "duplicate build or identical signed code"
                fi
            fi
            codesign --verify -vv -R "$dir/1-$component.req" "$target"
            codesign --verify -vv -R "$prefix.req" "$(cat "$dir/$component.path")"
            echo "$component designated requirements compatible in both directions"
        fi
    done
    first=$build
done
