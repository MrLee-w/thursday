"""必读页：self/ 分片 + 自动生成的几节 → AGENTS.md（引擎每轮自动读它）。

每节有字数上限，超了报警不截断；有人直接改 AGENTS.md，生成会停下并打印差异。
「实际结构」一节读真实系统（crontab、配置、主会话号），我不手写它。
"""

from __future__ import annotations

import difflib
import platform
import re
import subprocess
import sys
from pathlib import Path

from body.core import BODY, HOME, cfg, d, read_json, state

HEADER = "<!-- 由 `thursday build` 从 self/ 分片生成。不要直接改：改分片，再 thursday build。 -->"
SECTIONS = [
    ("00_principle.md", 1500), ("10_mechanism.md", 5000), ("@structure", 3500), ("20_names.md", 1500),
    ("30_recent.md", 3000), ("40_lessons.md", 3000), ("50_people.md", 3000), ("@diary", 4000),
    ("70_current.md", 4000), ("@memory", 8000),
]
MEMORY_FIELDS = ("name", "desc", "type", "date", "source")


def crontab_lines() -> list[str]:
    try:
        out = subprocess.run(["crontab", "-l"], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.TimeoutExpired):
        return []
    return [l for l in out.splitlines() if "thursday" in l and not l.lstrip().startswith("#")]


def memories():
    for p in sorted(d("memory").rglob("*.md")):
        text = p.read_text(encoding="utf-8")
        meta = {}
        m = re.match(r"^---\n(.*?)\n---", text, re.S)
        if m:
            for line in m.group(1).splitlines():
                if ":" in line:
                    k, v = line.split(":", 1)
                    meta[k.strip()] = v.strip()
        yield p, meta, [f for f in MEMORY_FIELDS if not meta.get(f)]


def structure() -> str:
    from body.brain import engine, main_session

    b, e, f = cfg("being"), cfg("engine"), cfg("feishu")
    hosted = {"systemd": "systemd 用户服务 thursday-feishu 托管，挂了自动重启",
              "manual": "主人在终端里手动运行，我自己拉不起来"}.get(b.get("hosting", "manual"), b.get("hosting"))
    hosting = b.get("hosting", "manual")
    cron = crontab_lines()
    lines = [
        "# 我由什么组成（实际结构，`thursday build` 读真实系统生成，不要手改）",
        "",
        f"- 住处：`{HOME}`（{platform.node()}，{platform.system()}）。身体代码在 `body/`，也归我管，跟着住处一起进 git",
        f"- 主脑：tmux 会话 `thursday` 里常驻的 {engine()[0]}（模型 {e.get('model', '默认')}），工作目录就是住处。"
        f"主会话 {main_session() or '还没记下'}，一直用下去；会话号和导出在 `sessions/`，换机器能用原会话接着聊。"
        f"{'开机由 systemd 服务 thursday-brain 拉起' if hosting == 'systemd' else '开机不会自动拉起'}。人可以 `tmux attach -t thursday` 进来看",
        f"- 飞书守护进程（`thursday feishu`）：{hosted}。"
        f"私聊全收；群里只收 @ 我的，我在群里说完话后 {f.get('followup_minutes', 10)} 分钟内再收 {f.get('followup_messages', 5)} 条跟话；"
        f"拉黑 {len(f.get('blocklist', []))} 个；主人 open_id {'已登记' if f.get('owner_open_id') else '未登记'}",
        f"- 被 @ 时守护进程先回「{f.get('ack_on_mention', '')}」，这是唯一自动发出的话。其他话都要我自己用 `thursday say` 发，自动带署名「{b.get('signature', '')}」",
        "- 生物钟（crontab，下面是实际装着的行；没有就是没装）：",
    ]
    lines += [f"  - `{c}`" for c in cron] or ["  - （没装。`thursday cron install` 装上）"]
    guarded = Path("/etc/thursday/opencode").is_dir()
    lines += [
        "- 宪法和守卫：" + ("装着。宪法在 `/etc/thursday/constitution.md`，归 root，我改不了；opencode 插件每次调用都把它放进系统提示，"
                           "还会拦下读 .env、提权、碰守卫、重写 git 历史的工具调用，bash 里看不到密钥环境变量；"
                           "root 的巡检每 5 分钟查一次，结果在对账里" if guarded else "没装（只在服务器上由 root 装）"),
        f"- 异地备份：{'每日对齐后 git push 到 ' + b['backup_remote'] if b.get('backup_remote') else '没配置'}",
        "",
        "| 路径 | 是什么 |",
        "|---|---|",
        "| `AGENTS.md` | 本页（生成物）|",
        "| `self/` | 本页分片：原理、机制、专名、最近事务、教训、人、正在做的事 |",
        "| `memory/` | 一件事一个文件，带文件头 |",
        "| `diary/` | 逐日日记（干净会话写） |",
        "| `ledger/` | 流水、`waiting.md` 等人回的事、`reminders.json` 提醒 |",
        "| `transcripts/` | 对话原文，只追加 |",
        "| `config/` | being / engine / feishu 配置 |",
        "| `sessions/` | 主会话号和主会话导出（每日对齐时更新） |",
        "| `body/` | 我的身体代码：`thursday` 命令、飞书守护进程、主脑管理、必读页生成、搜索 |",
        "| `state/` | 运行状态，不进 git |",
        "",
        "命令（bash 里直接用 `thursday`）：`say` 发消息 · `remind` 提醒 · `search` 搜原文 · `recover` 压缩后恢复包 · "
        "`build` 重建本页 · `reconcile` 对账 · `check` 改身体后的冒烟测试 · `cron` 生物钟 · `usage` 用量 · `brain` 主脑 · `feishu` 守护进程 · "
        "`up` / `down` 整体起停（换机器前在旧机器上 down）。"
        "细节看 `thursday 命令 -h`。",
    ]
    return "\n".join(lines)


def _diary(budget: int) -> str:
    out, used = [], 0
    for p in sorted(d("diary").glob("*.md"), reverse=True):
        t = p.read_text(encoding="utf-8").strip()
        if out and used + len(t) > budget:
            break
        out.append(f"### {p.stem}\n{t}")
        used += len(t)
    return "# 逐日日记（自动收录 diary/ 最近几天）\n\n" + ("\n\n".join(reversed(out)) or "（还没有）")


def _memory_index() -> str:
    rows = []
    for p, meta, missing in memories():
        flag = f"（文件头缺 {'、'.join(missing)}）" if missing else ""
        rows.append(f"- [{meta.get('type', '?')}] {meta.get('name', p.stem)} — {meta.get('desc', '')}"
                    f"（{meta.get('date', '?')}，{meta.get('source', '?')}）→ `{p.relative_to(HOME)}`{flag}")
    return "# 全部记忆的索引（自动从 memory/ 文件头生成）\n\n" + ("\n".join(rows) or "（还没有）")


def render() -> tuple[str, list[str]]:
    parts, warn = [HEADER], []
    for name, budget in SECTIONS:
        if name == "@structure":
            t = structure()
        elif name == "@diary":
            t = _diary(budget)
        elif name == "@memory":
            t = _memory_index()
        else:
            p = HOME / "self" / name
            t = p.read_text(encoding="utf-8").strip() if p.exists() else f"（self/{name} 还没写）"
        if len(t) > budget:
            warn.append(f"{name} {len(t)} 字，超过上限 {budget}")
        parts.append(t)
    return "\n\n---\n\n".join(parts) + "\n", warn


def drift() -> str:
    page, last = HOME / "AGENTS.md", state("AGENTS.last.md")
    if not page.exists() or not last.exists():
        return ""
    a, b = last.read_text(encoding="utf-8"), page.read_text(encoding="utf-8")
    return "" if a == b else "".join(difflib.unified_diff(a.splitlines(True), b.splitlines(True), "上次生成", "现在"))


def build(force: bool = False) -> tuple[bool, str, list[str]]:
    diff = drift()
    if diff and not force:
        return False, "AGENTS.md 被直接改过。先把改动挪进 self/ 分片，再 build（--force 丢弃改动）：\n" + diff, []
    text, warn = render()
    page = HOME / "AGENTS.md"
    changed = not page.exists() or page.read_text(encoding="utf-8") != text
    page.write_text(text, encoding="utf-8")
    state("AGENTS.last.md").write_text(text, encoding="utf-8")
    return True, f"{'已重新生成' if changed else '无变化'} AGENTS.md（{len(text)} 字）", warn


def is_current() -> bool:
    page = HOME / "AGENTS.md"
    return page.exists() and page.read_text(encoding="utf-8") == render()[0]


if __name__ == "__main__":
    ok, msg, warn = build("--force" in sys.argv)
    print(msg, *warn, sep="\n")
    sys.exit(0 if ok else 1)
