#!/bin/bash
# GitHub-hosted runner only. Build steps and dependency installers have finished.
set -euo pipefail
set +x
umask 077
# Do not propagate secrets to child processes via their environment.
export -n PREVIEW_P12 PREVIEW_P12_PASSWORD
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted && "$RUNNER_OS" == macOS ]] || exit 1
[[ $# -ge 1 && $# -le 2 ]] || exit 1
dir=$(mktemp -d "$RUNNER_TEMP/signing.XXXXXXXX")
chain="$dir/preview.keychain-db"
openssl="$PREVIEW_OPENSSL"
trust=no
original=()
while read -r keychain; do
    [[ -z "$keychain" ]] || original+=("$keychain")
done < <(security list-keychains -d user | sed -E 's/^[[:space:]]*"//;s/"$//')
cleanup() {
    echo "Removing temporary signing identity"
    if [[ ${#original[@]} -gt 0 ]]; then
        security list-keychains -d user -s "${original[@]}" || true
    fi
    # Trust-settings updates can block on a UI prompt. Bound them on
    # hosted VMs and remove the signing key before any such operation.
    python3 - "$chain" "$trust" "$dir/leaf.der" <<'PYEND'
import hashlib, pathlib, subprocess, sys
chain, trust, leaf = sys.argv[1:]
commands = [("temporary keychain", ["security", "delete-keychain", chain])]
if trust == "yes":
    fingerprint = hashlib.sha256(pathlib.Path(leaf).read_bytes()).hexdigest().upper()
    commands += [
        ("public certificate trust", ["sudo", "-n", "security", "remove-trusted-cert", "-d", leaf]),
        ("public certificate", ["sudo", "-n", "security", "delete-certificate", "-Z",
                                fingerprint, "/Library/Keychains/System.keychain"]),
    ]
for name, cmd in commands:
    try:
        subprocess.run(cmd, check=True, timeout=12)
        print("Removed " + name)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
        print("::warning::Disposable runner cleanup incomplete for " + name)
PYEND
    rm -rf "$dir"
}
trap cleanup EXIT
# The test branch can never sign as the main branch, or publish test credentials.
if [[ "$GITHUB_REF" == refs/heads/main ]]; then
    expected=$(cat macos/Packaging/PreviewSigning.sha256)
    cn="TailRemote Private Code Signing"
elif [[ "$GITHUB_REF" == refs/heads/lan-https && "$GITHUB_EVENT_NAME" == push ]]; then
    cn="TailRemote CI Fixture"
    "$openssl" req -newkey rsa:3072 -nodes -x509 -sha256 -days 2 -subj '/CN=TailRemote CI Fixture/O=TailRemote Preview' \
        -addext 'basicConstraints=critical,CA:FALSE' -addext 'keyUsage=critical,digitalSignature' \
        -addext 'extendedKeyUsage=critical,codeSigning' -keyout "$dir/test.key" -out "$dir/test.crt"
    expected=$("$openssl" x509 -in "$dir/test.crt" -outform DER | shasum -a 256 | awk '{print $1}')
    PREVIEW_P12_PASSWORD=$("$openssl" rand -hex 40)
    PREVIEW_P12=$("$openssl" pkcs12 -export -inkey "$dir/test.key" -in "$dir/test.crt" \
        -iter 100000 -passout fd:3 3<<< "$PREVIEW_P12_PASSWORD" | /usr/bin/base64)
else
    exit 1
fi
[[ -n "$PREVIEW_P12" && -n "$PREVIEW_P12_PASSWORD" ]] || exit 1
printf '%s' "$PREVIEW_P12" | /usr/bin/base64 -D > "$dir/source.p12"
unset PREVIEW_P12
"$openssl" pkcs12 -in "$dir/source.p12" -passin fd:3 -nodes -out "$dir/material.pem" 3<<< "$PREVIEW_P12_PASSWORD"
unset PREVIEW_P12_PASSWORD
"$openssl" x509 -in "$dir/material.pem" -outform DER -out "$dir/leaf.der"
"$openssl" x509 -in "$dir/material.pem" -noout -checkend 86400
[[ $expected =~ ^[0-9a-f]{64}$ && $(shasum -a 256 "$dir/leaf.der" | awk '{print $1}') == "$expected" ]] || exit 1
echo "Preview signing certificate SHA-256 $expected"
printf '%s\n' "$expected" > "$RUNNER_TEMP/expected-leaf"
# Apple security import expects a legacy container. It is short-lived, protected
# with a one-time password and never leaves this runner.
pass=$("$openssl" rand -hex 32)
export pass
"$openssl" pkcs12 -export -in "$dir/material.pem" -inkey "$dir/material.pem" -passout env:pass \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -out "$dir/import.p12"
security create-keychain -p "$pass" "$chain"
security list-keychains -d user -s "$chain"
security set-keychain-settings -lut 600 "$chain"
security unlock-keychain -p "$pass" "$chain"
security import "$dir/import.p12" -f pkcs12 -k "$chain" -P "$pass" -T /usr/bin/codesign
rm -f "$dir"/*.pem "$dir"/*.p12 "$dir"/*.key
security set-key-partition-list -S apple-tool:,apple: -s -k "$pass" "$chain" >/dev/null
unset pass
# Check the keychain selector after independently pinning the SHA-256 digest.
selector=$(shasum -a 1 "$dir/leaf.der" | awk '{print toupper($1)}')
if ! security find-identity -v -p codesigning "$chain" | grep -Fq "$selector"; then
    # Constrain temporary trust to code signing on this disposable runner only.
    sudo -n security add-trusted-cert -d -r trustRoot -p codeSign -k /Library/Keychains/System.keychain "$dir/leaf.der"
    trust=yes
fi
security find-identity -v -p codesigning | grep -F "$selector"
sign() {
    echo "Signing $1"
    # Search only the isolated keychain. The next step independently
    # checks the actual leaf of each signed binary against the pin.
    /usr/bin/codesign --force --sign "$cn" --timestamp=none --identifier "$1" "$2"
}
for app in "$@"; do
    sign com.reddawn.tailremote.shield "$app/Contents/Helpers/TailRemoteShield"
    sign com.reddawn.tailremote.gateway "$app/Contents/Helpers/TailRemoteGateway"
    sign com.reddawn.tailremote "$app"
done
