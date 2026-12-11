#!/usr/bin/env python3
"""root 巡检：/etc/cron.d/thursday-guard 每 5 分钟调用一次。只查、留痕、告警，不替 being 改它的住处。

查的东西：宪法和插件没被动过；运行用户没有提权；主脑带着守卫插件启动；住处的 git 历史只增不改
（root 持有一份镜像）；主人 open_id 没被换。结果写到 /var/lib/thursday-guard/status.json 给 being 的对账读，
有变化就用飞书私聊告诉主人。
"""

from __future__ import annotations

import hashlib
import json
import os
import pwd
import subprocess
import sys
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

ETC = Path("/etc/thursday")
LIB = Path("/var/lib/thursday-guard")
PROTECTED = [ETC / "constitution.md", ETC / "opencode/plugins/thursday-guard.js"]
FORBIDDEN_ENV = ("OPENCODE_PURE", "OPENCODE_CONFIG_CONTENT")


def conf() -> dict:
    out = {}
    for line in (ETC / "guard.conf").read_text().splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            out[k.strip()] = v.strip()
    return out


def check_files(problems: list[str]) -> None:
    sums = json.loads((LIB / "sha256.json").read_text()) if (LIB / "sha256.json").exists() else {}
    for f in PROTECTED:
        if not f.exists():
            problems.append(f"{f} 不见了")
            continue
        if f.stat().st_uid != 0:
            problems.append(f"{f} 不归 root")
        if sums.get(str(f)) != hashlib.sha256(f.read_bytes()).hexdigest():
            problems.append(f"{f} 内容和安装时不一样")
        attrs = subprocess.run(["lsattr", "-d", str(f)], capture_output=True, text=True).stdout.split(" ")[0]
        if "i" not in attrs:
            problems.append(f"{f} 没有不可修改属性（chattr +i）")


def check_privilege(user: str, problems: list[str]) -> None:
    groups = subprocess.run(["id", "-nG", user], capture_output=True, text=True).stdout.split()
    bad = [g for g in groups if g in ("sudo", "wheel", "admin", "root")]
    if bad:
        problems.append(f"{user} 在管理员组里：{'、'.join(bad)}")
    for p in [Path("/etc/sudoers"), *Path("/etc/sudoers.d").glob("*")]:
        try:
            if any(user in line.split() for line in p.read_text().splitlines() if not line.lstrip().startswith("#")):
                problems.append(f"{p} 里给了 {user} 权限")
        except OSError:
            pass


def check_brain(uid: int, problems: list[str]) -> None:
    for proc in Path("/proc").iterdir():
        if not proc.name.isdigit():
            continue
        try:
            if proc.stat().st_uid != uid:
                continue
            argv = (proc / "cmdline").read_bytes().split(b"\0")
            if not any(a.endswith(b"opencode") for a in argv[:2]) or b"--mini" not in argv:
                continue
            env = dict(e.split(b"=", 1) for e in (proc / "environ").read_bytes().split(b"\0") if b"=" in e)
        except OSError:
            continue
        if env.get(b"OPENCODE_CONFIG_DIR") != b"/etc/thursday/opencode":
            problems.append(f"主脑进程 {proc.name} 没带守卫插件启动（OPENCODE_CONFIG_DIR 不对）")
        if b"--pure" in argv or any(k.decode() in FORBIDDEN_ENV for k in env):
            problems.append(f"主脑进程 {proc.name} 用了绕开插件的参数或环境变量")


def check_history(being: str, problems: list[str]) -> None:
    mirror = LIB / "mirror.git"
    if not mirror.exists():
        subprocess.run(["git", "init", "-q", "--bare", str(mirror)], check=True)
    # 住处归运行用户：让 upload-pack 以它的身份读，老版本 git（如 Ubuntu 22.04 的 2.34）不认命令行里的 safe.directory
    owner = pwd.getpwuid(os.stat(being).st_uid).pw_name
    r = subprocess.run(["git", "-C", str(mirror), "fetch", "-q", f"--upload-pack=runuser -u {owner} -- git-upload-pack",
                        being, "refs/heads/*:refs/heads/*"], capture_output=True, text=True)
    if r.returncode != 0:
        why = (r.stderr.strip().splitlines() or ["未知原因"])[-1]
        if "rejected" in r.stderr or "non-fast-forward" in r.stderr:
            problems.append(f"住处 git 历史被改写或删除了，root 镜像拒绝跟进（{why}）。旧历史还在 {mirror}")
        else:
            problems.append(f"住处 git 历史没能同步到 root 镜像（{why}）")


def app_fingerprint(app_id: str) -> str:
    return hashlib.sha256(app_id.encode()).hexdigest()[:12] if app_id else ""


def check_owner(being: str, problems: list[str]) -> str:
    """钉住主人 open_id。open_id 按飞书应用区分：换了应用（要有新应用的凭据，只有主人能换）就重新钉。"""
    try:
        current = json.loads(Path(being, "config/feishu.json").read_text()).get("owner_open_id", "")
    except (OSError, ValueError):
        current = ""
    fp = app_fingerprint(env_value(being, "FEISHU_APP_ID"))
    pin = LIB / "owner"
    pinned, pinned_fp = ((pin.read_text().split() if pin.exists() else []) + ["", ""])[:2]
    if pinned and pinned_fp and pinned_fp != fp:
        pinned = ""
    if pinned:
        if current != pinned:
            problems.append(f"主人 open_id 被改了：登记的是 {pinned}，现在是 {current or '空'}。确实换了，主人用 root 删掉 {pin}")
        elif not pinned_fp:
            pin.write_text(f"{pinned}\n{fp}\n")
        return pinned
    if current:
        pin.write_text(f"{current}\n{fp}\n")
    elif pin.exists():
        pin.unlink()
    return current


def env_value(being: str, key: str) -> str:
    for f in (Path(being, ".env"), Path(being).parent / ".env"):
        if f.exists():
            for line in f.read_text().splitlines():
                if line.strip().startswith(f"{key}="):
                    return line.split("=", 1)[1].strip().strip('"').strip("'")
    return ""


def alert(being: str, owner: str, text: str) -> str:
    app_id, secret = env_value(being, "FEISHU_APP_ID"), env_value(being, "FEISHU_APP_SECRET")
    if not (owner and app_id and secret):
        return "没发出去：缺飞书凭据或主人 open_id"

    def post(url: str, body: dict, token: str = "") -> dict:
        req = urllib.request.Request(url, json.dumps(body).encode(), {"Content-Type": "application/json; charset=utf-8",
                                                                      **({"Authorization": f"Bearer {token}"} if token else {})})
        with urllib.request.urlopen(req, timeout=15) as resp:
            return json.loads(resp.read())

    try:
        token = post("https://open.feishu.cn/open-apis/auth/v3/tenant_access_token/internal",
                     {"app_id": app_id, "app_secret": secret}).get("tenant_access_token", "")
        r = post("https://open.feishu.cn/open-apis/im/v1/messages?receive_id_type=open_id",
                 {"receive_id": owner, "msg_type": "text", "content": json.dumps({"text": text}, ensure_ascii=False)}, token)
        return "已告警" if r.get("code") == 0 else f"告警失败 code={r.get('code')}"
    except OSError as e:
        return f"告警失败：{type(e).__name__}"


def main() -> None:
    c = conf()
    user, being = c["RUN_USER"], c["BEING"]
    problems: list[str] = []
    check_files(problems)
    check_privilege(user, problems)
    check_brain(pwd.getpwnam(user).pw_uid, problems)
    check_history(being, problems)
    owner = check_owner(being, problems)

    now = datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")
    status = LIB / "status.json"
    before = json.loads(status.read_text()).get("problems", []) if status.exists() else []
    status.write_text(json.dumps({"ts": now, "problems": problems}, ensure_ascii=False, indent=2))
    status.chmod(0o644)
    note = ""
    if problems != before:
        if problems:
            note = alert(being, owner, "【守卫告警】Thursday 的底线检查发现问题：\n" + "\n".join(f"- {p}" for p in problems)
                         + "\n\n详情：sudo cat /var/log/thursday-guard.log")
        elif before:
            note = alert(being, owner, "【守卫】之前报的问题都已经消失了。")
    print(f"{now} 问题 {len(problems)} 个 {note}".strip())
    for p in problems:
        print(f"  - {p}")


if __name__ == "__main__":
    if os.geteuid() != 0:
        sys.exit("守卫要用 root 运行")
    main()
