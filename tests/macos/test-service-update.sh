#!/bin/bash
# Disposable GitHub-hosted macOS accounts only. Do not change OS authorization.
set -euo pipefail
[[ "$RUNNER_ENVIRONMENT" == github-hosted && "$GITHUB_ACTIONS" == true ]]
umask 077
root=$(mktemp -d "$RUNNER_TEMP/SilkDesk-Continuity.XXXXXXXX")
keychain="$root/fixture.keychain"
app="$HOME/Applications/SilkDeskContinuityTest.app"
[[ ! -e "$app" && ! -L "$app" ]] || exit 1
mkdir -p "$HOME/Applications"
src="$PWD/macos/Sources/TailRemote"
swiftc tests/macos/ServiceUpdateFixture.swift "$src/UpdateReplacement.swift" \
  "$src/InstalledAppBundle.swift" "$src/Platform/PermissionHistory.swift" -o "$root/probe"
cd "$root"
openssl="$(brew --prefix openssl@3)/bin/openssl"
"$openssl" req -new -x509 -nodes -newkey rsa:2048 -days 1 -subj '/CN=SilkDesk temporary test' \
  -addext 'extendedKeyUsage=codeSigning' -addext 'keyUsage=critical,digitalSignature' \
  -keyout private.pem -out public.pem >/dev/null 2>&1
pass=$("$openssl" rand -hex 24)
export pass
"$openssl" pkcs12 -export -out fixture.p12 -in public.pem -inkey private.pem -legacy -passout env:pass
original=()
while IFS= read -r item; do original+=("$item"); done < <(security list-keychains -d user | sed 's/^[[:space:]]*"//;s/"$//')
security create-keychain -p "$pass" "$keychain"
cleanup() {
  security list-keychains -d user -s "${original[@]}" || true
  security delete-keychain "$keychain" || true
  rm -f private.pem fixture.p12
}
trap cleanup EXIT
security unlock-keychain -p "$pass" "$keychain"
security list-keychains -d user -s "$keychain"
security import fixture.p12 -k "$keychain" -P "$pass" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -s -k "$pass" "$keychain" >/dev/null
unset pass
rm private.pem fixture.p12
id=org.eu.doufei.silkdesk.continuitytest
for n in 1 2; do
  if [[ $n == 1 ]]; then f="$app"; else f="$root/next/SilkDesk.app"; fi
  mkdir -p "$f/Contents/MacOS" "$f/Contents/Library/LaunchDaemons"
  cp probe "$f/Contents/MacOS/SilkDesk"
  cat > "$f/Contents/Info.plist" <<END
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>SilkDesk</string>
<key>CFBundleIdentifier</key><string>$id</string>
<key>CFBundleName</key><string>SilkDeskContinuityTest</string>
<key>CFBundleVersion</key><string>$n</string>
<key>CFBundleShortVersionString</key><string>0.0.$n</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
END
  cat > "$f/Contents/Library/LaunchDaemons/$id.service.plist" <<END
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>$id.service</string>
<key>BundleProgram</key><string>Contents/MacOS/SilkDesk</string>
<key>ProgramArguments</key><array><string>Contents/MacOS/SilkDesk</string><string>--inert</string></array>
</dict></plist>
END
  codesign --force -s 'SilkDesk temporary test' --timestamp=none "$f"
done
records() {
  # Compare the per-identifier multiset, including records in different user
  # scopes. Output only counts for the isolated test identity.
  sudo -n /usr/bin/sfltool dumpbtm | awk -v id="$id" '
    $1 == "UUID:" {uuid=$2}
    $1 == "Identifier:" && index($2,id) {print $2,uuid}' | sort | uniq -c
}
bin="$app/Contents/MacOS/SilkDesk"
"$bin" register
sleep 2
"$bin" status | tee before
if [[ "$TEST_PENDING_DAEMON" == yes ]]; then
  grep -q 'pending=true' before
else
  grep -q 'enabled=true' before
fi
records >old.records
wc -l old.records
test -s old.records
inode=$(stat -f %i "$app")
wait_for_cleanup() {
  local pending
  for n in {1..10}; do
    pending=$(find "$HOME/Applications" -path '*/.silkdesk-*/recovery.json' -print)
    [[ -z $pending ]] && return 0
    sleep 1
  done
  echo 'Recovery journal was not cleared after confirmed startup or rollback.'
  return 1
}
# Make the already signed replacement quit between launch and readiness.
# Recovery must relaunch the original once, preserving records and the inode.
fault="$HOME/Applications/simulate-early-exit"
restored="$HOME/Applications/restored"
test ! -e "$fault" && test ! -e "$restored" || exit 1
touch "$fault"
"$bin" update
for n in {1..40}; do [[ -s "$restored" ]] && break; sleep 1; done
test -s "$restored"
wait_for_cleanup
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")" = 1
test "$(stat -f %i "$app")" = "$inode"
codesign --verify --strict --deep "$app"
test "$(cat "$restored")" = "$(cat before)"
records >restored.records
cmp old.records restored.records
rm "$fault"
echo 'Verified rollback after early exit with unchanged service records.'
marker="$HOME/Applications/restarted"
test ! -e "$marker"
"$bin" update
for n in {1..40}; do [[ -s "$marker" ]] && break; sleep 1; done
test -s "$marker"
wait_for_cleanup
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")" = 2
test "$(stat -f %i "$app")" = "$inode"
codesign --verify --strict --deep "$app"
sleep 4
"$bin" status | tee after
cmp before after
test "$(cat "$marker")" = "$(cat before)"
records >new.records
wc -l new.records
cmp old.records new.records
echo 'Verified signed handoff, stable app directory identity, restart, service flags and record counts.'
