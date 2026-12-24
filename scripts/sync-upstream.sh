#!/usr/bin/env bash
# Never execute upstream code or change the default branch. Report workflow
# changes separately: importing a new workflow requires explicit review.
set -euo pipefail
repo=doulongfei/silkdesk
upstream=LewisOrton/tailremote
test "${GITHUB_REPOSITORY:-$repo}" = "$repo"
[[ ${1:-} == --check || ${GITHUB_REF:-} == refs/heads/main ]] || exit 2
git fetch --no-tags "https://github.com/$upstream.git" refs/heads/main
tip=$(git rev-parse 'FETCH_HEAD^{commit}')
base=$(git rev-parse HEAD)
fork=$(git merge-base "$base" "$tip")
echo "SilkDesk $base, upstream $tip, common base $fork"
if git merge-base --is-ancestor "$tip" "$base"; then
    echo "Already integrated."
    exit 0
fi
git diff --stat "$fork" "$tip"
[[ ${1:-} == --check ]] && exit 0
test "$GITHUB_EVENT_NAME" = schedule || test "$GITHUB_EVENT_NAME" = workflow_dispatch
branch="upstream-sync/${tip:0:12}"
title="Review TailRemote ${tip:0:12}"
compare="https://github.com/$upstream/compare/$fork...$tip"
report() {
    local issue
    issue=$(gh issue list -R "$repo" --state open --search "in:title $title" --json number --jq '.[0].number // empty')
    if [[ -z "$issue" ]]; then
        gh issue create -R "$repo" --title "$title" --body "$1

[Compare upstream changes]($compare). No changes were made to main."
    fi
}
# Leave an existing review undisturbed, including any local conflict fixes.
if [[ -n "$(gh pr list -R "$repo" --head "$branch" --base main --state all --json number --jq '.[0].number // empty')" ]]; then
    echo "A pull request already exists or was closed by the maintainer."
    exit 0
fi
if ! git diff --quiet "$fork" "$tip" -- .github; then
    report 'The incoming change includes GitHub configuration. Review it manually before merging.'
    exit 0
fi
git config user.name 'github-actions[bot]'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
git switch -c "$branch"
if ! git -c core.hooksPath=/dev/null merge --no-edit --no-ff "$tip"; then
    conflicts=$(git diff --name-only --diff-filter=U | head -50 || true)
    git merge --abort
    printf '%s\n' "$conflicts"
    report 'Conflicts require manual review. See the workflow log for paths.'
    exit 0
fi
if ! git diff --quiet "$base" HEAD -- .github; then
    report 'A merge changed workflow or issue settings. Resolve manually.'
    exit 0
fi
existing=$(git ls-remote origin "refs/heads/$branch" | cut -f1)
if [[ -z "$existing" ]]; then
    git push origin "HEAD:refs/heads/$branch"
else
    git fetch --no-tags origin "refs/heads/$branch"
    if [[ "$(git rev-parse 'FETCH_HEAD^{tree}')" != "$(git rev-parse 'HEAD^{tree}')" ]]; then
        report 'A candidate branch already exists and differs from the new merge. Review the existing branch first.'
        exit 0
    fi
fi
gh pr create -R "$repo" --base main --head "$branch" --draft --title "$title" --body "[Upstream changes]($compare)

Review privacy, input, network, app identity and release boundaries. Run CI before merging. Preserve the merge commit so future checks know the upstream revision." || {
    report "Draft PR creation failed. Review https://github.com/$repo/compare/main...$branch"
    exit 1
}
