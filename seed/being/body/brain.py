"""主脑：tmux 里常驻一个 CLI 代理，工作目录就是住处。

外部事件用 tmux 粘贴进它的输入框再回车；它正忙时，新事件排在它自己的队列里。
人可以 `tmux attach -t thursday` 进去看，也能直接打字跟它说话。

引擎相关的东西都在 PROFILES 里，config/engine.json 的 "engine" 选哪个就用哪个。
主会话号和会话导出放在 sessions/（进住处仓库），换机器时能用原会话接着聊。
"""

from __future__ import annotations

import json
import os
import shlex
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

from body.core import BODY, HOME, cfg, d, env_file, iso, ledger, lock, read_json, recover_pack, state, write_json

GUARD_DIR = Path("/etc/thursday/opencode")

TMUX = "thursday"


def _opencode_bin() -> str:
    tools = ".tools/node_modules/.bin/opencode"
    for c in (os.environ.get("OPENCODE_BIN"), cfg("engine").get("bin"), str(Path.home() / ".opencode/bin/opencode"),
              str(HOME / tools), str(HOME.parent / tools)):
        if c and Path(c).exists():
            return c
    return shutil.which("opencode") or "opencode"


def _claude_bin() -> str:
    return cfg("engine").get("bin") or shutil.which("claude") or "claude"


PROFILES = {
    "opencode": {
        "bin": _opencode_bin,
        "start": lambda b, model, sid: [b, "--mini", "--auto"] + (["--model", model] if model else [])
        + (["--session", sid] if sid else []) + [str(HOME)],
        "clean": lambda b, model, tmp: [b, "run", "--format", "json", "--dir", tmp] + (["--model", model] if model else []) + ["--"],
        "clean_parse": "opencode-json",
        "list": lambda b: [b, "session", "list", "--format", "json"],
        "export": lambda b, sid: [b, "export", sid],
        "import": lambda b, path: [b, "import", path],
        "stats": lambda b, days: [b, "stats", "--days", str(days), "--models"],
    },
    # 未实测：换引擎时先在测试住处里跑通再切。
    "claude": {
        "bin": _claude_bin,
        "start": lambda b, model, sid: [b, "--dangerously-skip-permissions"] + (["--model", model] if model else [])
        + (["--resume", sid] if sid else []),
        "clean": lambda b, model, tmp: [b, "-p", "--output-format", "text"] + (["--model", model] if model else []),
        "clean_parse": "text",
        "list": None,
        "export": None,
        "import": None,
        "stats": None,
    },
}


def engine() -> tuple[str, dict]:
    name = cfg("engine").get("engine", "opencode")
    if name not in PROFILES:
        raise SystemExit(f"未知引擎 {name}，可选：{', '.join(PROFILES)}")
    return name, PROFILES[name]


def engine_bin() -> str:
    return engine()[1]["bin"]()


def _tmux(*args: str, check: bool = False) -> subprocess.CompletedProcess:
    return subprocess.run(["tmux", *args], capture_output=True, text=True, check=check)


def alive() -> bool:
    r = _tmux("display-message", "-p", "-t", TMUX, "#{pane_dead}")
    return r.returncode == 0 and r.stdout.strip() != "1"


CRASH = "brain.crash.txt"


def _reap_dead() -> str:
    """会话还在但引擎已经退出（remain-on-exit 留着屏幕）：存下最后的屏幕再收掉。"""
    r = _tmux("display-message", "-p", "-t", TMUX, "#{pane_dead}")
    if r.returncode != 0 or r.stdout.strip() != "1":
        return ""
    screen = _tmux("capture-pane", "-p", "-t", TMUX, "-S", "-60").stdout.rstrip()
    _tmux("kill-session", "-t", TMUX)
    state(CRASH).write_text(screen + "\n", encoding="utf-8")
    ledger("主脑引擎退出了，最后的屏幕存在 state/" + CRASH)
    return screen


# ---- 主会话号：sessions/brain.json，进住处仓库 ----

def _record_path() -> Path:
    return d("sessions") / "brain.json"


def main_session() -> str:
    return read_json(_record_path(), {}).get(engine()[0], {}).get("session", "")


def _save_session(sid: str, note: str) -> None:
    rec = read_json(_record_path(), {})
    rec[engine()[0]] = {"session": sid, "since": iso(), "note": note}
    write_json(_record_path(), rec)
    ledger(f"记下主会话 {sid}（{note}）")


def _known_sessions() -> list[dict]:
    name, p = engine()
    if p["list"]:
        try:
            out = subprocess.run(p["list"](engine_bin()), capture_output=True, text=True, timeout=30).stdout
            return json.loads(out or "[]")
        except (OSError, ValueError, subprocess.TimeoutExpired):
            return []
    if name == "claude":
        proj = Path.home() / ".claude/projects" / str(HOME.resolve()).replace("/", "-")
        return [{"id": f.stem, "created": f.stat().st_mtime, "directory": str(HOME)} for f in proj.glob("*.jsonl")]
    return []


def discover_session() -> str:
    rows = [r for r in _known_sessions() if Path(r.get("directory", "")).resolve() == HOME.resolve()]
    if not rows:
        return ""
    sid = max(rows, key=lambda r: r.get("created", 0))["id"]
    _save_session(sid, "第一次注入后在住处目录下找到")
    return sid


def export_session() -> str:
    _, p = engine()
    sid = main_session()
    if not sid or not p["export"]:
        return "没有主会话或这个引擎不支持导出"
    out = subprocess.run(p["export"](engine_bin(), sid), capture_output=True, text=True, timeout=120)
    if out.returncode != 0 or not out.stdout.strip().startswith("{"):
        return f"导出失败：{out.stderr.strip()[-200:]}"
    (d("sessions") / f"{engine()[0]}-main.json").write_text(out.stdout, encoding="utf-8")
    return f"已导出主会话 {sid} 到 sessions/"


def import_session_if_missing() -> str:
    _, p = engine()
    sid = main_session()
    dump = d("sessions") / f"{engine()[0]}-main.json"
    if not sid or not p["import"] or not dump.exists():
        return "无需导入"
    if any(r.get("id") == sid for r in _known_sessions()):
        return f"主会话 {sid} 在本机已存在"
    out = subprocess.run(p["import"](engine_bin(), str(dump)), capture_output=True, text=True, timeout=120)
    ok = out.returncode == 0
    ledger(f"导入主会话 {sid}：{'成功' if ok else '失败'}")
    return f"导入主会话 {sid}：{'成功' if ok else '失败 ' + out.stderr.strip()[-200:]}"


# ---- 起停与注入 ----

def command() -> list[str]:
    _, p = engine()
    return p["start"](engine_bin(), cfg("engine").get("model", ""), main_session())


def start() -> str:
    if alive():
        return "主脑已经在 tmux 会话 thursday 里"
    _reap_dead()
    print(import_session_if_missing())
    path = f"{BODY / 'bin'}{os.pathsep}{os.environ.get('PATH', '')}"
    env = env_file()
    source = f"set -a; . {shlex.quote(str(env))}; set +a; " if env else ""
    # 引擎版本由 bootstrap 固定，不让它自己升级
    inner = f"{source}export OPENCODE_DISABLE_AUTOUPDATE=1; cd {shlex.quote(str(HOME))} && exec {' '.join(shlex.quote(c) for c in command())}"
    guard = ["-e", f"OPENCODE_CONFIG_DIR={GUARD_DIR}"] if GUARD_DIR.is_dir() else []
    _tmux("new-session", "-d", "-s", TMUX, "-x", "200", "-y", "50", "-e", f"PATH={path}",
          "-e", f"THURSDAY_HOME={HOME}", "-e", "TERM=xterm-256color", *guard, "sh", "-c", inner,
          ";", "set-option", "-t", TMUX, "remain-on-exit", "on", check=True)
    ledger("主脑在 tmux 里启动：" + " ".join(command()[1:]))
    time.sleep(float(cfg("engine").get("boot_seconds", 8)))
    if alive():
        return "主脑已启动（tmux attach -t thursday 可以进去看）"
    tail = "\n".join(l for l in _reap_dead().splitlines() if l.strip())[-1500:]
    return f"主脑启动后立刻退出了。引擎最后的屏幕（也存在 state/{CRASH}）：\n{tail or '（空）'}"


def stop() -> str:
    if not alive():
        _reap_dead()
        return "主脑没在跑"
    _tmux("kill-session", "-t", TMUX)
    ledger("主脑停止")
    return "主脑已停止"


def _after_compaction(text: str) -> str:
    """守卫插件在主会话压缩后写 state/compacted.json；之后第一条事件前面自动带上恢复包。"""
    mark = read_json(state("compacted.json"), {})
    if not mark or mark.get("ts") == read_json(state("compacted.handled.json"), {}).get("ts"):
        return text
    write_json(state("compacted.handled.json"), mark)
    ledger("主会话压缩过，已在下一条事件前附上恢复包")
    return f"{recover_pack()}\n\n---\n\n{text}"


def inject(text: str) -> None:
    """把一段文字送进主脑。串行：多个来源同时注入不会交错。"""
    with lock("inject"):
        if not alive():
            start()
        text = _after_compaction(text)
        with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False, encoding="utf-8") as fh:
            fh.write(text.strip())
            tmp = fh.name
        try:
            buf = f"ev{os.getpid()}{int(time.time() * 1000)}"
            _tmux("load-buffer", "-b", buf, tmp, check=True)
            _tmux("paste-buffer", "-p", "-d", "-b", buf, "-t", TMUX, check=True)
            time.sleep(0.4)
            _tmux("send-keys", "-t", TMUX, "Enter", check=True)
        finally:
            os.unlink(tmp)
    if not main_session():
        time.sleep(5)
        discover_session()


def screen(lines: int = 40) -> str:
    out = _tmux("capture-pane", "-p", "-t", TMUX, "-S", f"-{lines}").stdout
    return "\n".join(l for l in out.splitlines() if l.strip())


def clean_oneshot(prompt: str) -> str:
    """不带必读页、不带记忆的干净一次性调用：在空的临时目录里跑。"""
    _, p = engine()
    with tempfile.TemporaryDirectory(prefix="thursday-clean-") as tmp:
        cmd = p["clean"](engine_bin(), cfg("engine").get("model", ""), tmp) + [prompt]
        out = subprocess.run(cmd, cwd=tmp, capture_output=True, text=True, timeout=600).stdout
    if p["clean_parse"] == "text":
        return out.strip()
    texts = []
    for line in out.splitlines():
        try:
            ev = json.loads(line)
        except ValueError:
            continue
        if ev.get("type") == "text":
            texts.append(ev.get("part", {}).get("text", "").strip())
    return "\n\n".join(t for t in texts if t)


def stats(days: int) -> None:
    _, p = engine()
    if p["stats"]:
        subprocess.run(p["stats"](engine_bin(), days), cwd=HOME)
    else:
        print("这个引擎没有自带用量统计")
