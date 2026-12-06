#!/usr/bin/env python3
"""Measure real model command recall on a local indexed Emacs installation."""
import argparse
import json
from pathlib import Path
import subprocess
import sys

CASES = [
    ("如何打开文件", ["find-file"]),
    ("将当前文件保存到磁盘", ["save-buffer"]),
    ("在另一个窗口打开文件", ["find-file-other-window"]),
    ("切换到其他缓冲区", ["switch-to-buffer"]),
    ("关闭当前缓冲区", ["kill-current-buffer", "kill-buffer"]),
    ("删除光标后面的单词", ["kill-word"]),
    ("删除光标前面的单词", ["backward-kill-word"]),
    ("交换当前行与上一行", ["transpose-lines"]),
    ("交换两个单词", ["transpose-words"]),
    ("让当前行显示在窗口正中央", ["recenter-top-bottom", "recenter"]),
    ("将当前窗口分割为左右两个窗口", ["split-window-right"]),
    ("将当前窗口分割为上下两个窗口", ["split-window-below"]),
    ("关闭其他窗口仅保留当前窗口", ["delete-other-windows"]),
    ("限制编辑范围为选中的文本区域", ["narrow-to-region"]),
    ("恢复完整缓冲区解除限制", ["widen"]),
    ("开始录制键盘宏", ["kmacro-start-macro", "start-kbd-macro"]),
    ("重新执行上一次键盘宏", ["call-last-kbd-macro", "kmacro-call-macro", "kmacro-end-or-call-macro"]),
    ("查询一个快捷键执行的命令", ["describe-key"]),
    ("查询命令绑定的快捷键", ["where-is"]),
    ("在当前文件中向前增量搜索", ["isearch-forward"]),
    ("交互式查找替换文本", ["query-replace", "query-replace-regexp"]),
    ("移动到缓冲区最开始", ["beginning-of-buffer"]),
    ("移动到缓冲区末尾", ["end-of-buffer"]),
    ("撤销上一次编辑", ["undo", "undo-only"]),
]

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--db", type=Path, default=Path.home()/".emacs.d/emacs-ask/index.sqlite3")
    p.add_argument("--model", default="qwen3-embedding:0.6b")
    p.add_argument("--url", default="http://127.0.0.1:11434")
    p.add_argument("--dimensions", type=int, default=384)
    p.add_argument("--profile", default="qwen3")
    args = p.parse_args()
    backend = Path(__file__).resolve().parents[1]/"emacs_ask.py"
    hits1 = hits5 = hits10 = 0
    for question, expected in CASES:
        command = [sys.executable, str(backend), "--db", str(args.db), "--model", args.model,
                   "--url", args.url, "--dimensions", str(args.dimensions), "--profile", args.profile,
                   "search", "--limit", "10", "--", question]
        proc = subprocess.run(command, capture_output=True, text=True, timeout=180)
        if proc.returncode:
            print(proc.stderr, file=sys.stderr)
            return 1
        names = [r["name"] for r in json.loads(proc.stdout)["results"]]
        rank = next((i for i, n in enumerate(names, 1) if n in expected), 0)
        hits1 += bool(rank == 1)
        hits5 += bool(1 <= rank <= 5)
        hits10 += bool(1 <= rank <= 10)
        print(f"{'#'+str(rank) if rank else 'MISS':>5} {question} -> {', '.join(names[:3])}", flush=True)
    total = len(CASES)
    print(f"Recall@1: {hits1}/{total}; Recall@5: {hits5}/{total}; Recall@10: {hits10}/{total}")
    print("Expected commands are a small reference set; manually inspect alternatives and misses.")
    return 0

if __name__ == "__main__":
    sys.exit(main())
