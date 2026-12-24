#!/bin/bash
set -euo pipefail
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(uname -m)" = arm64
set -x
sw_vers
root=$(mktemp -d "$RUNNER_TEMP/compare.XXXXXXXX")
cd "$root"
app=/Applications/SilkDesk.app
test ! -e "$app" && test ! -L "$app" || exit 1
bin="$app/Contents/MacOS/SilkDesk"
fetch() {
  curl --max-time 25 --proto '=https' -fsSL --retry 3 "https://github.com/doulongfei/silkdesk/releases/download/v$1/SilkDesk-$1-arm64.zip" -o "$2.zip"
  echo "$3  $2.zip" | shasum -a 256 -c -
  ditto -xk "$2.zip" "$2"
  codesign --verify --deep --strict "$2/SilkDesk.app"
}
fetch 1.0.0-beta.2 old 82082c12bdc9f1374926a5e1bbcf7fa7913eb2b40f0209aa7dbe7ac915fce3d2
fetch 1.0.0 new 3e2c77c543ba1ce198fd31478628fdbd34407db1d4f9b75003ddd952898a1d6e
snapshot() {
  echo "Phase $1"
  /usr/libexec/PlistBuddy -c 'Print :SilkDeskVersion' "$app/Contents/Info.plist"
  stat -f '%i %N' "$app" "$app/Contents"
  "$bin" permissions
  defaults read org.eu.doufei.silkdesk ConfiguredLoginItem || true
  sudo -n /usr/bin/sfltool dumpbtm >"$root/btm"
  wc -c "$root/btm"
  cat "$root/btm" | awk 'BEGIN{RS=""; FS="\n"} /[sS]ilk[dD]esk/{for(i=1;i<=NF;i++) if($i ~ /[sS]ilk[dD]esk/ || $i ~ /Disposition:|Generation:|Type:|Team Identifier:/)print $i}' | head -80 || true
}
ready() {
  for n in {1..40}; do "$bin" permissions >/dev/null 2>&1 && return 0; sleep 1; done
  exit 1
}
ditto old/SilkDesk.app "$app"
trap '"$bin" stop >/dev/null 2>&1 || true' EXIT
/usr/bin/open -g -n "$app" --args --headless
ready
pid=$(pgrep -x SilkDesk | head -1)
sleep 3
snapshot BEFORE
if [[ "$MODE" == online ]]; then
  "$bin" update
  for n in {1..50}; do [[ $(/usr/libexec/PlistBuddy -c 'Print :SilkDeskVersion' "$app/Contents/Info.plist" 2>/dev/null || true) == 1.0.0 ]] && break; sleep 1; done
else
  "$bin" stop
  for n in {1..30}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.3; done
  if kill -0 "$pid" 2>/dev/null; then kill -TERM "$pid"; fi
  cat >swap.c <<'C'
#include <stdio.h>
int main(int argc, char **v) {
 if (argc != 3 || renamex_np(v[1], v[2], RENAME_SWAP)) { perror("swap"); return 1; }
 return 0;
}
C
  clang swap.c -o swap
  temp=$(mktemp -d /Applications/.SilkDesk.XXXXXXXX)
  ditto new/SilkDesk.app/Contents "$temp/Contents"
  ./swap "$app/Contents" "$temp/Contents"
  codesign --verify --strict --deep "$app"
  /usr/bin/open "$app"
fi
ready
snapshot AFTER
sleep 9
snapshot SETTLED
