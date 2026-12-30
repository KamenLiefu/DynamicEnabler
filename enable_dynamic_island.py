#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""DynamicEnabler 入口脚本：无需关闭 SIP 的 macOS 灵动岛。

用法示例：
  python3 enable_dynamic_island.py                  # 交互模式
  python3 enable_dynamic_island.py --enable --autostart
  python3 enable_dynamic_island.py --disable
  python3 enable_dynamic_island.py --status
  python3 enable_dynamic_island.py --snapshot-all previews
"""

import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.abspath(__file__))
BUILD_SCRIPT = os.path.join(ROOT, "build.sh")
APP_BIN = os.path.join(ROOT, "build", "DynamicEnabler.app", "Contents", "MacOS", "DynamicEnabler")


def ensure_built():
    sources = [BUILD_SCRIPT, os.path.join(ROOT, "Info.plist")]
    src_dir = os.path.join(ROOT, "sources")
    if os.path.isdir(src_dir):
        for name in os.listdir(src_dir):
            if name.endswith((".swift", ".m", ".pl")):
                sources.append(os.path.join(src_dir, name))
    newest = max((os.path.getmtime(p) for p in sources if os.path.exists(p)), default=0)
    built = os.path.getmtime(APP_BIN) if os.path.exists(APP_BIN) else 0
    if built < newest:
        print("正在构建 DynamicEnabler.app …")
        result = subprocess.run(["bash", BUILD_SCRIPT], cwd=ROOT)
        if result.returncode != 0:
            sys.exit(result.returncode)


def run_binary(args):
    ensure_built()
    return subprocess.run([APP_BIN] + args, cwd=ROOT).returncode


def ask(question, options):
    print(question)
    for index, (_, label) in enumerate(options, 1):
        print(f"  {index}. {label}")
    while True:
        try:
            answer = input(f"请选择 1-{len(options)}: ").strip()
        except EOFError:
            return None
        if answer.isdigit() and 1 <= int(answer) <= len(options):
            print()
            return options[int(answer) - 1][0]
        print("请输入选项对应的数字。")


def sip_summary():
    try:
        output = subprocess.run(["/usr/bin/csrutil", "status"], text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT).stdout
    except Exception:
        return "未知"
    low = output.lower()
    if "debugging restrictions: disabled" in low:
        return "已开启（调试限制已解除）"
    if "system integrity protection status: enabled" in low:
        return "已开启"
    if "system integrity protection status: disabled" in low:
        return "已关闭"
    return "未知"


def interactive():
    print("DynamicEnabler — macOS 27 灵动岛（纯用户态实现，无需关闭 SIP）")
    print(f"当前 SIP 状态：{sip_summary()}（本程序不会修改 SIP，也不会改写系统进程）\n")
    action = ask("请选择操作：", [("enable", "启用灵动岛"), ("disable", "停用灵动岛并移除登录自启动")])
    if action is None:
        return 1
    if action == "disable":
        return run_binary(["--disable"])
    layout = ask("展开面板的布局：", [
        ("notch", "贴合刘海：从屏幕顶部向下包裹刘海（推荐）"),
        ("below", "刘海下方：展开面板显示在刘海下方"),
        ("classic", "经典位置：显示在菜单栏下方"),
    ]) or "notch"
    displays = ask("在哪些屏幕显示：", [
        ("main", "仅主屏幕（推荐）"),
        ("all", "所有屏幕"),
        ("secondary", "仅副屏幕"),
    ]) or "main"
    autostart = ask("是否在每次登录时自动启动？", [
        ("yes", "是，登录后自动应用"),
        ("no", "否，只在本次运行"),
    ]) == "yes"
    args = ["--enable", "--layout", layout, "--displays", displays]
    args.append("--autostart" if autostart else "--no-autostart")
    code = run_binary(args)
    if code == 0:
        print("\n小提示：鼠标移到屏幕顶部刘海区域，灵动岛会自动显示；鼠标移开自动收起。")
        print("实时通知需要“辅助功能”权限；“完全磁盘访问权限”用于数据库回退与去重（菜单栏胶囊图标里有入口）。")
        print("点击实体刘海或菜单栏里的胶囊图标仍可手动唤起，点击外部或右上角 × 收起。")
    return code


def main():
    args = sys.argv[1:]
    if args:
        return run_binary(args)
    if not sys.stdin.isatty():
        return run_binary(["--help"])
    return interactive()


if __name__ == "__main__":
    sys.exit(main())
