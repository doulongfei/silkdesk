"""Report unreviewed TailRemote commits. Never check out, merge or execute upstream."""
import argparse
from collections import Counter
from datetime import date
import json
import os
from pathlib import Path
import re
import subprocess

REPO = "doulongfei/silkdesk"
UPSTREAM = "LewisOrton/tailremote"
URL = f"https://github.com/{UPSTREAM}"
ISSUES = f"repos/{REPO}/issues"
START = "<!-- silkdesk:upstream-review -->"
END = "<!-- /silkdesk:upstream-review -->"
MODULES = {
    "发布与工作流": ("高", (".github/", "brand/", "scripts/", "releases/", "macos/Packaging/")),
    "WebRTC 传输": ("高", ("tailrtc/", "shared/")),
    "macOS 采集与编码": ("高", ("macos/Sources/TailRemote/Media/",)),
    "macOS 主机": ("高", ("macos/",)),
    "网络网关": ("高", ("lan-gateway/",)),
    "浏览器控制端": ("中", ("web/",)),
    "测试": ("中", ("tests/",)),
    "其他": ("中", ()),
    "Linux / Windows": ("低", ("linux/", "windows/")),
    "文档": ("低", ("docs/",)),
}


def run(*args, data=None):
    return subprocess.check_output(args, input=data, text=True, errors="replace").rstrip("\n")


def checkpoint():
    record = json.loads(Path("maintenance/upstream.json").read_text())
    base = record["reviewedThrough"]
    if (record["repository"] != UPSTREAM or record["branch"] != "main"
            or not re.fullmatch("[0-9a-f]{40}", base)
            or not re.fullmatch(r"\d+\.\d+\.\d+", record["silkdeskVersion"])):
        raise SystemExit("上游来源、审查截止 SHA 或版本配置无效，请人工核对。")
    date.fromisoformat(record["reviewedAt"])
    return base


def module(path):
    for name, (_, prefixes) in MODULES.items():
        if path.startswith(prefixes):
            return name
    return "文档" if path.lower().endswith(".md") else "其他"


def literal(value):
    # Keep untrusted subjects and paths inside a single Markdown code span.
    clean = "".join(c if c.isprintable() else " " for c in value)
    return clean.replace("`", "ˋ").replace("@", "＠").replace("<", "＜")[:140] or "…"


def report(base, tip):
    version = json.loads(Path("brand/product.json").read_text())["version"]
    head = [START, f"<!-- reviewedThrough={base} -->",
            f"SilkDesk **v{version}** · 上游 [`{base[:12]}`]({URL}/commit/{base}) → "
            f"[`{tip[:12]}`]({URL}/commit/{tip})", ""]
    if subprocess.run(["git", "merge-base", "--is-ancestor", base, tip]).returncode:
        return ("[上游更新] TailRemote 审查历史需要核对",
                head + ["找不到审查截止提交，或上游历史已改变。已暂停增量比较，请核对提交关系和审查记录。"], False)

    span = f"{base}..{tip}"
    commits = run("git", "rev-list", "--reverse", "--topo-order", span).splitlines()
    files = run("git", "diff", "--name-only", "--no-renames", "-z", base, tip).split("\0")[:-1]
    counts = Counter()
    rows = []
    for sha in commits:
        paths = run("git", "diff-tree", "--root", "--diff-merges=first-parent", "--no-commit-id",
                    "--name-only", "--no-renames", "-r", "-z", sha).split("\0")[:-1]
        counts.update({module(path) for path in paths})
        if len(rows) < 100:
            subject = literal(run("git", "show", "-s", "--format=%s", sha))
            rows.append(f"- [`{sha[:12]}`]({URL}/commit/{sha}) `{subject}`")

    title = f"[上游更新] TailRemote 有 {len(commits)} 个提交待审查"
    body = head + [f"[查看完整差异]({URL}/compare/{base}...{tip}) · {len(files)} 个文件有净变化。",
                   "", "| 模块 | 涉及提交数 | 建议关注度 |", "| --- | ---: | --- |"]
    for name, (priority, _) in MODULES.items():
        if counts[name]:
            body.append(f"| {name} | {counts[name]} | {priority} |")
    body += ["", "同一提交可涉及多个模块，每个模块内只计算一次。", ""]
    if counts["发布与工作流"]:
        body += ["**请单独核对工作流、签名及发布相关改动。**", ""]
    body += ["### 待审提交（最多列出 100 个）", "", *rows, "",
             f"<details><summary>变更文件（列出 {min(len(files), 100)} 个）</summary>", ""]
    body += [f"- `{literal(path)}`" for path in files[:100]]
    body += ["", "</details>", "", "请在评论中记录取舍。完成审查后，在主分支更新审查截止 SHA 再关闭此 Issue。"]
    return title, body, True


def publish(base, title, body):
    # Use the repository list API, not an eventually consistent title search.
    result = run("gh", "api", "--paginate", ISSUES + "?state=all&per_page=100",
                 "--jq", ".[] | @json")
    candidates = []
    for line in filter(None, result.split("\n")):
        issue = json.loads(line)
        old = (issue.get("body") or "").replace("\r\n", "\n")
        if ("pull_request" in issue or issue["user"]["login"] != "github-actions[bot]"
                or START not in old):
            continue
        if issue["state"] == "open" or f"{START}\n<!-- reviewedThrough={base} -->" in old:
            candidates.append(issue)
    opened = [i for i in candidates if i["state"] == "open"]
    if len(opened) > 1:
        raise SystemExit("发现多个待审 Issue，请先人工核对。")
    payload = {"title": title, "body": body}
    endpoint, method = ISSUES, "POST"
    if candidates:
        issue = (opened or candidates)[0]
        old = issue["body"].replace("\r\n", "\n")
        if old.count(START) != 1 or old.count(END) != 1 or old.index(END) < old.index(START):
            raise SystemExit("Issue 自动区域标记不完整，已停止更新。")
        payload["body"] = old.partition(START)[0] + body + old.partition(END)[2]
        if issue["state"] == "closed":
            payload["state"] = "open"
        elif issue["title"] == title and old == payload["body"]:
            print("待审范围未变化，无需更新 Issue。")
            return
        endpoint, method = f"{ISSUES}/{issue['number']}", "PATCH"
    run("gh", "api", endpoint, "--method", method, "--input", "-", "--silent",
        data=json.dumps(payload))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="preview locally without calling GitHub Issues")
    args = parser.parse_args()
    if not args.check and (os.getenv("GITHUB_REPOSITORY") != REPO
                           or os.getenv("GITHUB_REF") != "refs/heads/main"
                           or os.getenv("GITHUB_EVENT_NAME") not in {"schedule", "workflow_dispatch"}):
        parser.error("仅允许主分支定时或手动运行。请使用 --check 预览。")
    base = checkpoint()
    run("git", "fetch", "--no-tags", "--no-recurse-submodules", URL + ".git", "refs/heads/main")
    tip = run("git", "rev-parse", "FETCH_HEAD^{commit}")
    print(f"上游已审至 {base}，当前 {tip}")
    if base == tip:
        print("没有新增提交。")
        return
    title, lines, valid = report(base, tip)
    body = "\n".join([*lines, END])
    print(title)
    if not args.check:
        # A queued run or a rerun of an old workflow must not roll back a newer review.
        if run("git", "ls-remote", "--exit-code", "origin", "refs/heads/main").split()[0] != run("git", "rev-parse", "HEAD"):
            raise SystemExit("主分支已更新，请在最新提交上重新检查。")
        publish(base, title, body)
    elif not os.getenv("GITHUB_ACTIONS"):
        print(body)
    if not valid:
        raise SystemExit("无法确认审查截止提交是当前上游的祖先。")


if __name__ == "__main__":
    main()
