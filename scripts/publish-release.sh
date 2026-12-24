#!/usr/bin/env bash
# Promotion only. No signing credentials or rebuilds in this job.
set -euo pipefail
test "$GITHUB_REPOSITORY" = doulongfei/silkdesk
test "$GITHUB_REF" = refs/heads/main
channel=$(jq -er '.channel' brand/product.json)
[[ $channel == stable || $channel == beta ]]
approval="releases/approved-$channel.json"
version=$(jq -er '.version' "$approval")
sha=$(jq -er '.commit' "$approval")
run=$(jq -er '.buildRun' "$approval")
if [[ $channel == stable ]]; then
  [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
  flags=(--latest)
  feeds=(stable.json beta.json)
else
  [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+-beta\.[1-9][0-9]*$ ]]
  flags=(--prerelease)
  feeds=(beta.json)
fi
[[ $sha =~ ^[a-f0-9]{40}$ && $run =~ ^[1-9][0-9]*$ ]]
test "$(jq -er '.version' brand/product.json)" = "$version"
git merge-base --is-ancestor "$sha" HEAD
changes=$(git diff --name-only "$sha" HEAD)
while IFS= read -r file; do
  case "$file" in
    ''|README.md|CHANGELOG.md|docs/*|site/*|releases/*|scripts/publish-release.sh|.github/workflows/publish-release.yml) ;;
    *) echo "Changed after build: $file"; exit 1 ;;
  esac
done <<< "$changes"
resume=false
if git rev-parse --verify -q "refs/tags/v$version" >/dev/null; then
  test "$(git rev-parse "refs/tags/v$version^{commit}")" = "$sha"
  resume=true
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
gh api "repos/$GITHUB_REPOSITORY/actions/runs?head_sha=$sha&per_page=100" > "$work/runs.json"
jq -e --arg sha "$sha" --argjson run "$run" --arg repo "$GITHUB_REPOSITORY" '
  [.workflow_runs[] | select(.event == "push" and .head_sha == $sha and
    .head_repository.full_name == $repo and .head_branch == "main" and
    .status == "completed" and .conclusion == "success")] |
  any(.id == $run and .path == ".github/workflows/mac-preview.yml") and
  any(.path == ".github/workflows/ci-checks.yml") and
  any(.path == ".github/workflows/service-update.yml")
' "$work/runs.json"
gh api "repos/$GITHUB_REPOSITORY/actions/runs/$run/jobs?filter=latest&per_page=100" > "$work/jobs.json"
jq -e --arg sha "$sha" --argjson run "$run" '
  [.jobs[] | select(.head_sha == $sha and .run_id == $run and .conclusion == "success" and .status == "completed") | .name] as $names |
  (["Verify native (arm64)", "Verify native (x86_64)"] - $names) == []
' "$work/jobs.json"
gh run download "$run" -n SilkDesk-macOS -D "$work/files"
base="SilkDesk-$version-arm64"
intel="SilkDesk-$version-x86_64"
if [[ $channel == stable ]]; then
  # Do not publish a new Latest without its matching site and signed feeds.
  python3 scripts/prepare-stable.py "$work/files" --check
else
  EXPECTED_COMMIT="$sha" node scripts/sign-feed.mjs verify "$work/files"
fi
digest=$(sha256sum "$work/files/$base.dmg" | cut -d' ' -f1)
test "$digest" = "$(jq -er '.dmgSHA256' "$approval")"
intel_digest=$(sha256sum "$work/files/$intel.dmg" | cut -d' ' -f1)
test "$intel_digest" = "$(jq -er '.intelDmgSHA256' "$approval")"
for file in "${feeds[@]}"; do
  test "$(sha256sum "$work/files/$file" | cut -d' ' -f1)" = "$(jq -er --arg file "$file" '.feedSHA256[$file]' "$approval")"
done
(
  cd "$work/files"
  sha256sum "$base.dmg" "$base.zip" "$intel.dmg" "$intel.zip" "${feeds[@]}" | cmp - SHA256SUMS
  sha256sum "$intel.dmg" | cmp - "$intel.dmg.sha256"
  sha256sum "$base.dmg" | cmp - "$base.dmg.sha256"
)
url="https://github.com/$GITHUB_REPOSITORY"
{
  printf '## SilkDesk %s · 轻梭远控\n\n' "$version"
  printf '[Intel Mac 版](%s/releases/download/v%s/%s.dmg) · SHA-256 `%s`\n\n' "$url" "$version" "$intel" "$intel_digest"
  printf '[下载 %s.dmg](%s/releases/download/v%s/%s.dmg) · [安装指南](%s/blob/main/docs/Guide.md) · [源代码](%s/tree/%s)\n\n' "$base" "$url" "$version" "$base" "$url" "$url" "$sha"
  printf '[项目官网](https://silkdesk.doufei.eu.org/) · [更新与权限](%s/blob/main/docs/Permissions-Upgrade.zh-CN.md)\n\n' "$url"
  jq -r '."zh-Hans"' brand/notes.json
  printf '\n**已安装 SilkDesk**\n\n先保存工作并结束远程会话。点击 Mac 主窗口左下角的版本号或向上箭头，核对版本后选择「立即更新」。后台会定期检查，安装前需确认。升级后请检查录屏、键盘输入、登录启动和锁屏输入。\n\n'
  printf '**首次安装**\n\n适用于 macOS 13 及以上的 Apple 芯片和 Intel Mac。核对 SHA-256 后从 DMG 拖入“应用程序”，再授予录屏与辅助功能权限。从 TailRemote 切换时请先关闭原应用的远程解锁和登录启动并退出。旧授权和访问凭据不会自动导入。\n\n'
  printf '使用固定自签名证书，未经 Apple 公证。ZIP 和签名清单供应用内更新使用。\n\n'
  jq -r '.en' brand/notes.json
  printf '\nSelf-signed, not notarized by Apple. Use the DMG for manual installation on macOS 13+ (arm64 or x86_64).\n\n'
  printf 'Apple Silicon DMG SHA-256\n\n    %s\n\n[Verified build](%s/actions/runs/%s) · [AGPL-3.0](%s/blob/%s/LICENSE) · [TailRemote](https://github.com/LewisOrton/tailremote)\n' "$digest" "$url" "$run" "$url" "$sha"
} > "$work/notes.md"
assets=("$base.dmg" "$base.dmg.sha256" "$base.zip" "$intel.dmg" "$intel.dmg.sha256" "$intel.zip" SHA256SUMS "${feeds[@]}")
if [[ $resume == false ]]; then
  if [[ $channel == stable ]]; then
    test "$(gh api "repos/$GITHUB_REPOSITORY/releases/latest" --jq .tag_name)" = "v$(jq -er .previous.version "$approval")"
  fi
  gh release create "v$version" --target "$sha" "${flags[@]}" \
    --title "SilkDesk v$version · macOS Apple Silicon & Intel" --notes-file "$work/notes.md" \
    "${assets[@]/#/$work/files/}"
else
  echo "Matching tag exists. Read-only verification only."
fi
# Even on resume, require a complete release from this exact build. No edits,
# reuploads, retagging or automatic changes to Latest are allowed here.
gh api "repos/$GITHUB_REPOSITORY/releases/tags/v$version" > "$work/release.json"
expected=$(printf '%s\n' "${assets[@]}" | jq -R . | jq -s 'sort')
jq -e --arg sha "$sha" --arg tag "v$version" --arg mode "$channel" --argjson names "$expected" '
  .tag_name == $tag and .target_commitish == $sha and .draft == false and
  .prerelease == ($mode == "beta") and
  all(.assets[]; .state == "uploaded" and .size > 0) and ([.assets[].name] | sort) == $names
' "$work/release.json"
test "$(gh api "repos/$GITHUB_REPOSITORY/commits/v$version" --jq .sha)" = "$sha"
gh release download "v$version" --dir "$work/published"
for file in "${assets[@]}"; do cmp "$work/files/$file" "$work/published/$file"; done
EXPECTED_COMMIT="$sha" node scripts/sign-feed.mjs verify "$work/published"

if [[ $channel == stable ]]; then
  gh release view "v$version" --json isDraft,isPrerelease | jq -e '.isDraft == false and .isPrerelease == false'
  test "$(gh api "repos/$GITHUB_REPOSITORY/releases/latest" --jq .tag_name)" = "v$version"
fi
