#!/bin/bash
set -euo pipefail
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(uname -m)" = arm64
root=$(mktemp -d "$RUNNER_TEMP/login-test.XXXXXXXX")
app=/Applications/SilkDeskProbe.app
test ! -e "$app" && test ! -L "$app" || exit 1
cd "$root"
cat > probe.swift <<'SWIFT'
import Foundation
import ServiceManagement
let login = SMAppService.mainApp
let daemon = SMAppService.daemon(plistName: "org.eu.doufei.silkdeskprobe.service.plist")
if CommandLine.arguments.contains("--daemon") { exit(0) }
print("before",login.status.rawValue,daemon.status.rawValue)
if CommandLine.arguments.contains("register") {
    do { try login.register() } catch { print("login err",(error as NSError).code) }
    // Login-only trial separates admin approval from the login record.
}
sleep(2)
print("login", login.status.rawValue, "enabled", login.status == .enabled, "daemon", daemon.status.rawValue)
SWIFT
swiftc probe.swift -o Probe
cat >swap.c <<'C'
#include <stdio.h>
int main(int argc, char **v) {
 if (argc != 3 || renamex_np(v[1], v[2], RENAME_SWAP)) { perror("swap"); return 1; }
 return 0;
}
C
clang swap.c -o swap
openssl="$(brew --prefix openssl@3)/bin/openssl"
"$openssl" req -new -x509 -nodes -newkey rsa:2048 -days 1 -subj '/CN=SilkDesk ephemeral login test' -addext 'extendedKeyUsage=codeSigning' -addext 'keyUsage=critical,digitalSignature' -keyout private.pem -out public.pem >/dev/null 2>&1
"$openssl" pkcs12 -export -out fixture.p12 -in public.pem -inkey private.pem -legacy -passout pass:local-test
security create-keychain -p local-test "$root/fixture.keychain"
security unlock-keychain -p local-test "$root/fixture.keychain"
security list-keychains -s "$root/fixture.keychain"
security import fixture.p12 -k "$root/fixture.keychain" -P local-test -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -s -k local-test "$root/fixture.keychain" >/dev/null
for n in 1 2; do
  f="$root/$n/SilkDeskProbe.app"
  mkdir -p "$f/Contents/MacOS" "$f/Contents/Library/LaunchDaemons"
  cp Probe "$f/Contents/MacOS/Probe"
  cat >"$f/Contents/Info.plist" <<END
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Probe</string>
<key>CFBundleIdentifier</key><string>org.eu.doufei.silkdeskprobe</string>
<key>CFBundleName</key><string>SilkDeskProbe</string>
<key>CFBundleVersion</key><string>$n</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
END
  cat >"$f/Contents/Library/LaunchDaemons/org.eu.doufei.silkdeskprobe.service.plist" <<END
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>org.eu.doufei.silkdeskprobe.service</string>
<key>BundleProgram</key><string>Contents/MacOS/Probe</string>
<key>ProgramArguments</key><array><string>Contents/MacOS/Probe</string><string>--daemon</string></array>
</dict></plist>
END
  codesign --force -s 'SilkDesk ephemeral login test' --timestamp=none "$f"
done
report() {
  "$app/Contents/MacOS/Probe" "$1"
  sudo -n /usr/bin/sfltool dumpbtm | grep -i -C 3 'silkdeskprobe' || true
}
ditto 1/SilkDeskProbe.app "$app"
report register
if [[ $MODE == online ]]; then
  temp=$(mktemp -d /Applications/.SilkDeskProbe.XXXXXXXX)
  ditto 2/SilkDeskProbe.app "$temp/version.app"
  mv "$app" "$temp/old"
  mv "$temp/version.app" "$app"
  mv "$temp/old" "$root/previous"
else
  temp=$(mktemp -d /Applications/.SilkDeskProbe.XXXXXXXX)
  ditto 2/SilkDeskProbe.app/Contents "$temp/Contents"
  ./swap "$app/Contents" "$temp/Contents"
fi
codesign --verify --strict --deep "$app"
report after
sleep 5
report settled
