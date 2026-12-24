#!/bin/bash
set -eu
cd "$(dirname "$0")"
./build.sh
app="$HOME/Applications/SilkDesk.app"
mkdir -p "$HOME/Applications"
if [[ -e "$app" ]] && [[ "$(defaults read "$app/Contents/Info" CFBundleIdentifier)" != org.eu.doufei.silkdesk ]]; then
    echo "Another app occupies $app." >&2
    exit 1
fi
rsync -a --delete .build/SilkDesk.app/ "$app/"
codesign --verify --deep --strict "$app"

cli_target="$app/Contents/MacOS/SilkDesk"
if [[ -d /opt/homebrew/bin && -w /opt/homebrew/bin ]]; then
    ln -sf "$cli_target" /opt/homebrew/bin/silkdesk
    printf 'Installed %s (CLI: /opt/homebrew/bin/silkdesk)\n' "$app"
else
    mkdir -p "$HOME/.local/bin"
    ln -sf "$cli_target" "$HOME/.local/bin/silkdesk"
    printf 'Installed %s (CLI: %s/.local/bin/silkdesk)\n' "$app" "$HOME"
fi
