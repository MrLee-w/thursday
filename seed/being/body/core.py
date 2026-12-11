"""住处里的公共小工具：路径、配置、时间、事实行、对话原文、流水。

住处 = body/ 的上一级目录。整个住处拷到哪，这里就自动指向哪。
"""

from __future__ import annotations

import fcntl
import json
import os
import re
import shutil
import socket
import subprocess
import time
from contextlib import contextmanager
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

HOME = Path(os.environ.get("THURSDAY_HOME") or Path(__file__).resolve().parent.parent)
BODY = HOME / "body"
WEEKDAY_CN = "一二三四五六日"


def env_file() -> Path | None:
    for f in (os.environ.get("THURSDAY_ENV_FILE"), HOME / ".env", HOME.parent / ".env"):
        if f and Path(f).exists():
            return Path(f)
    return None


def load_env() -> None:
    f = env_file()
    if not f:
        return
    for line in f.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            if v.strip() and not os.environ.get(k.strip()):
                os.environ[k.strip()] = v.strip().strip('"').strip("'")


def d(*parts: str) -> Path:
    p = HOME.joinpath(*parts)
    p.mkdir(parents=True, exist_ok=True)
    return p


def read_json(path, default=None):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (FileNotFoundError, json.JSONDecodeError):
        return {} if default is None else default


def write_json(path, data) -> None:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def cfg(name: str) -> dict:
    return read_json(HOME / "config" / f"{name}.json", {})


def save_cfg(name: str, data: dict) -> None:
    write_json(HOME / "config" / f"{name}.json", data)


def state(name: str) -> Path:
    return d("state") / name


def now() -> datetime:
    return datetime.now(ZoneInfo(cfg("being").get("timezone", "Asia/Shanghai")))


def iso(dt: datetime | None = None) -> str:
    return (dt or now()).isoformat(timespec="seconds")


def weekday_cn(dt: datetime) -> str:
    return "星期" + WEEKDAY_CN[dt.weekday()]


@contextmanager
def lock(name: str):
    with open(state(f"{name}.lock"), "a+") as fh:
        fcntl.flock(fh, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(fh, fcntl.LOCK_UN)


def append_line(path: Path, line: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "a", encoding="utf-8") as fh:
        fcntl.flock(fh, fcntl.LOCK_EX)
        fh.write(line.rstrip("\n") + "\n")
        fcntl.flock(fh, fcntl.LOCK_UN)


def ledger(text: str) -> None:
    n = now()
    append_line(d("ledger") / f"{n:%Y-%m-%d}.md", f"- {n:%H:%M} {text}")


# ---- 对话原文：只追加 ----

def log(record: dict) -> None:
    record = {"ts": iso(), **record}
    append_line(d("transcripts") / f"{now():%Y-%m-%d}.jsonl", json.dumps(record, ensure_ascii=False))


def records(path: Path):
    for line in path.read_text(encoding="utf-8").splitlines():
        try:
            yield json.loads(line)
        except json.JSONDecodeError:
            continue


def render(r: dict) -> str:
    ts = (r.get("ts") or "")[:16].replace("T", " ")
    where = r.get("chat_name") or r.get("chat_type") or ""
    kind = r.get("kind") or r.get("role", "")
    if kind == "in":
        head = f"{r.get('sender_name') or r.get('sender_id', '')}（{where}）"
    elif kind == "out":
        head = f"我 → {where or r.get('chat_id', '')}"
    else:
        head = kind or "记录"
    return f"[{ts}] {head}：{(r.get('text') or '').strip()}"


def recent_text(max_chars: int, day: str | None = None) -> str:
    out, total = [], 0
    for path in sorted(d("transcripts").glob("*.jsonl"), reverse=True):
        if day and path.stem != day:
            continue
        for line in reversed([render(r) for r in records(path)]):
            if total + len(line) > max_chars:
                return "\n".join(reversed(out))
            out.append(line)
            total += len(line) + 1
    return "\n".join(reversed(out))


def recover_pack() -> str:
    cutoff = time.time() - 3 * 86400
    mems = [p for p in d("memory").rglob("*.md") if p.stat().st_mtime >= cutoff]
    parts = ["【压缩后恢复包】压缩摘要会丢细节。下面是最近约两万字对话原文和最近三天改过的记忆；不确定的用 thursday search 查原文。\n",
             "## 最近对话原文\n" + (recent_text(20000) or "（无）"), "\n## 最近三天改过的记忆"]
    parts += [f"\n### {p.relative_to(HOME)}\n{p.read_text(encoding='utf-8')[:2000]}" for p in mems]
    return "\n".join(parts)


SENSITIVE = [
    (re.compile(r"(?<!\d)(\d{6})(\d{8})(\d{3}[\dXx])(?![\dXx])"), r"\1********\3"),
    (re.compile(r"(?<!\d)(1[3-9]\d)(\d{4})(\d{4})(?!\d)"), r"\1****\3"),
    (re.compile(r"(?<!\d)(\d{4})\d{8,11}(\d{4})(?!\d)"), r"\1********\2"),
]


def redact(text: str) -> str:
    """身份证、手机号、银行卡号打码。"""
    for pattern, repl in SENSITIVE:
        text = pattern.sub(repl, text)
    return text


# ---- 事实行 ----

def _spend_today() -> str:
    cache = read_json(state("spend.json"), {})
    if time.time() - cache.get("at", 0) < 600:
        return cache.get("text", "")
    from body.brain import engine, engine_bin

    picked = []
    if not engine()[1]["stats"]:
        return ""
    try:
        out = subprocess.run([engine_bin(), "stats", "--days", "1"], capture_output=True, text=True, timeout=20).stdout
        for line in out.splitlines():
            s = " ".join(line.strip("│ ").split())
            if s.startswith(("Total Cost", "Input", "Cache Read")):
                picked.append(s)
    except (OSError, subprocess.TimeoutExpired):
        pass
    text = "，".join(picked)
    write_json(state("spend.json"), {"at": time.time(), "text": text})
    return text


def fact_line() -> str:
    n = now()
    parts = [f"现在 {n:%Y-%m-%d %H:%M} {weekday_cn(n)}", f"机器 {socket.gethostname()}"]
    try:
        parts.append(f"负载 {os.getloadavg()[0]:.2f}")
    except OSError:
        pass
    parts.append(f"磁盘余 {shutil.disk_usage(HOME).free / 2**30:.0f}G")
    spend = _spend_today()
    if spend:
        parts.append(f"今日用量 {spend}")
    return "【事实】" + "｜".join(parts)
