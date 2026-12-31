#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""将 DynamicEnabler v0.0.6 发布到 GitHub（创建公开仓库、上传源码、创建 Release 并上传 DMG）。

用法：
    cd DynamicEnabler
    python3 docs/publish_github.py

未设置 GH_TOKEN 时会安全提示输入 Personal Access Token（不回显）。
或在终端中临时设置环境变量：
    GH_TOKEN=你的token python3 docs/publish_github.py
"""

import base64
import getpass
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.github.com"
UPLOAD = "https://uploads.github.com"
OWNER = "KamenLiefu"
REPO = "DynamicEnabler"
VERSION = "0.0.6"
TAG = "v" + VERSION
DMG_NAME = "DynamicEnabler-" + VERSION + ".dmg"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

EXCLUDE_DIRS = {".git", "build", "dist", "previews", "__pycache__"}
EXCLUDE_FILES = {".DS_Store"}

DESCRIPTION = "macOS 灵动岛（纯用户态实现，不需要修改 SIP，SIP 保持开启）：媒体封面与歌词同步、实时通知、音量亮度、微信钉钉通话接管、GitHub 自动更新与系统状态提示"


def fail(message, body=None):
    print("错误：", message)
    if body:
        print(str(body)[:1500])
    sys.exit(1)


def request(method, url, token, data=None, raw=None, content_type="application/json"):
    headers = {
        "Authorization": "Bearer " + token,
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "DynamicEnabler-release-script",
    }
    if raw is not None:
        body = raw
        headers["Content-Type"] = content_type
    elif data is not None:
        body = json.dumps(data).encode("utf-8")
        headers["Content-Type"] = "application/json"
    else:
        body = None
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            payload = resp.read()
            if not payload:
                return {}
            try:
                return json.loads(payload.decode("utf-8"))
            except ValueError:
                return {"raw": payload.decode("utf-8", errors="replace")}
    except urllib.error.HTTPError as e:
        text = e.read().decode("utf-8", errors="replace")
        try:
            info = json.loads(text)
            msg = info.get("message", text)
        except Exception:
            msg = text
        raise RuntimeError("HTTP %s %s %s: %s" % (e.code, method, url, msg))


def collect_files():
    files = []
    for dirpath, dirnames, filenames in os.walk(ROOT):
        dirnames[:] = sorted(d for d in dirnames if d not in EXCLUDE_DIRS)
        for name in sorted(filenames):
            if name in EXCLUDE_FILES:
                continue
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, ROOT).replace(os.sep, "/")
            files.append((rel, full))
    return files


def ensure_repo(token):
    try:
        repo = request("GET", f"{API}/repos/{OWNER}/{REPO}", token)
        print("仓库已存在：", repo.get("html_url"))
        request("PATCH", f"{API}/repos/{OWNER}/{REPO}", token, data={
            "description": DESCRIPTION,
            "private": False,
            "has_issues": True,
            "has_wiki": False,
        })
        return repo
    except RuntimeError as e:
        if "HTTP 404" not in str(e):
            raise
    repo = request("POST", f"{API}/user/repos", token, data={
        "name": REPO,
        "description": DESCRIPTION,
        "private": False,
        "auto_init": False,
        "has_issues": True,
        "has_wiki": False,
    })
    print("已创建公开仓库：", repo.get("html_url"))
    return repo


def upload_source(token, files):
    print("准备上传 %d 个源码/文档文件…" % len(files))
    ref = None
    try:
        ref = request("GET", f"{API}/repos/{OWNER}/{REPO}/git/ref/heads/main", token)
    except RuntimeError as e:
        # 空仓库查询 ref 会返回 409 Git Repository is empty；404 也视为尚无 main 分支
        if "HTTP 404" not in str(e) and "HTTP 409" not in str(e):
            raise
    if ref is None:
        # GitHub 的空仓库不允许直接创建 blob，必须先用 Contents API 创建首个提交
        print("空仓库：正在通过 Contents API 创建初始提交…")
        with open(os.path.join(ROOT, "README.md"), "rb") as f:
            initial_content = f.read()
        request("PUT", f"{API}/repos/{OWNER}/{REPO}/contents/README.md", token, data={
            "message": "chore: initialize repository for v" + VERSION,
            "content": base64.b64encode(initial_content).decode("ascii"),
        })
        ref = request("GET", f"{API}/repos/{OWNER}/{REPO}/git/ref/heads/main", token)
    parent_sha = ref.get("object", {}).get("sha")
    base_tree = None
    if parent_sha:
        commit = request("GET", f"{API}/repos/{OWNER}/{REPO}/git/commits/{parent_sha}", token)
        base_tree = commit.get("tree", {}).get("sha")

    tree_entries = []
    for rel, full in files:
        with open(full, "rb") as f:
            data = f.read()
        blob = request("POST", f"{API}/repos/{OWNER}/{REPO}/git/blobs", token, data={
            "content": base64.b64encode(data).decode("ascii"),
            "encoding": "base64",
        })
        tree_entries.append({
            "path": rel,
            "mode": "100755" if rel.endswith((".sh", ".py")) else "100644",
            "type": "blob",
            "sha": blob["sha"],
        })
        print("  已上传数据:", rel)

    tree_payload = {"tree": tree_entries}
    if base_tree:
        tree_payload["base_tree"] = base_tree
    tree = request("POST", f"{API}/repos/{OWNER}/{REPO}/git/trees", token, data=tree_payload)
    commit_payload = {
        "message": "Release v%s: macOS Dynamic Island (pure userspace, SIP stays enabled)" % VERSION,
        "tree": tree["sha"],
    }
    if parent_sha:
        commit_payload["parents"] = [parent_sha]
    commit = request("POST", f"{API}/repos/{OWNER}/{REPO}/git/commits", token, data=commit_payload)
    if parent_sha:
        request("PATCH", f"{API}/repos/{OWNER}/{REPO}/git/refs/heads/main", token, data={
            "sha": commit["sha"],
            "force": True,
        })
    else:
        request("POST", f"{API}/repos/{OWNER}/{REPO}/git/refs", token, data={
            "ref": "refs/heads/main",
            "sha": commit["sha"],
        })
    print("源码已推送到 main 分支，commit:", commit["sha"][:12])


def ensure_release(token):
    notes_path = os.path.join(ROOT, "docs", "RELEASE_NOTES_v" + VERSION + ".md")
    with open(notes_path, "r", encoding="utf-8") as f:
        body = f.read()
    try:
        release = request("GET", f"{API}/repos/{OWNER}/{REPO}/releases/tags/{TAG}", token)
        print("Release 已存在：", release.get("html_url"))
    except RuntimeError as e:
        if "HTTP 404" not in str(e):
            raise
        release = request("POST", f"{API}/repos/{OWNER}/{REPO}/releases", token, data={
            "tag_name": TAG,
            "target_commitish": "main",
            "name": "v" + VERSION,
            "body": body,
            "draft": False,
            "prerelease": False,
        })
        print("已创建 Release：", release.get("html_url"))
    return release


def upload_asset(token, release):
    dmg_path = os.path.join(ROOT, "dist", DMG_NAME)
    if not os.path.exists(dmg_path):
        fail("找不到安装包：" + dmg_path + "（请先运行 bash package_dmg.sh）")
    assets = release.get("assets", [])
    for a in assets:
        if a.get("name") == DMG_NAME:
            print("安装包已存在于 Release，跳过上传：", a.get("browser_download_url"))
            return a
    with open(dmg_path, "rb") as f:
        data = f.read()
    url = f"{UPLOAD}/repos/{OWNER}/{REPO}/releases/{release['id']}/assets?name={urllib.parse.quote(DMG_NAME)}"
    asset = request("POST", url, token, raw=data, content_type="application/octet-stream")
    print("已上传安装包：", asset.get("browser_download_url"))
    return asset


def main():
    token = os.environ.get("GH_TOKEN", "").strip()
    if not token:
        token = getpass.getpass("GitHub Personal Access Token: ").strip()
    if not token:
        fail("未提供 Token")

    user = request("GET", f"{API}/user", token)
    login = user.get("login")
    print("已认证 GitHub 账号：", login)
    if login != OWNER:
        fail("Token 所属账号为 %s，不是目标账号 %s；已中止。" % (login, OWNER))

    files = collect_files()
    if not files:
        fail("未找到源码文件")
    repo = ensure_repo(token)
    upload_source(token, files)
    release = ensure_release(token)
    upload_asset(token, release)

    print("\n发布完成：")
    print("  仓库：https://github.com/%s/%s" % (OWNER, REPO))
    print("  Release：https://github.com/%s/%s/releases/tag/%s" % (OWNER, REPO, TAG))
    print("  安装包：https://github.com/%s/%s/releases/download/%s/%s" % (OWNER, REPO, TAG, DMG_NAME))


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as exc:
        fail(str(exc))
