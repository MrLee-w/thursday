#!/usr/bin/env bash
# Thursday 运维脚本（Ubuntu / Debian VPS）。部署、更新、配置、查看都从这里进，不用直接动服务器上的文件：
#
#   sudo bash deploy.sh           # 出菜单；直接回车 = 部署 / 更新
#   sudo bash deploy.sh status    # 也可以直接带动作：deploy model keys status say attach logs restart upgrade stop
#
# 「部署 / 更新」随时可以重复运行，不会重置：记忆、会话、密钥都保留；只在缺东西时才问你，
# 只重装有变化的部分、只重启受影响的服务；它没自己改过的身体代码会自动跟上种子。
# 仓库信息记在 /etc/thursday-ops.conf（仅 root 可读）。每次更新后，这个脚本会用仓库里的最新版替换自己。
set -euo pipefail
[ "$(id -u)" = 0 ] || exec sudo -E bash "$0" "$@"

SELF=$(readlink -f "$0")
case "${LC_ALL:-${LANG:-}}" in *UTF-8*|*utf8*) ;; *) export LC_ALL=C.UTF-8 ;; esac
DEPLOY_LOG=/var/log/thursday-deploy.log
OPS_CONF=/etc/thursday-ops.conf
OPS_STATE=/var/lib/thursday-ops
REPO_URL=git@github.com:MrLee-w/thursday.git
BRANCH=main
RUN_USER=thursday
TIMEZONE=Asia/Shanghai
# shellcheck disable=SC1090
[ -f "$OPS_CONF" ] && . "$OPS_CONF"

# 都是 opencode 固定版本（bootstrap.sh 里的 OPENCODE_VERSION）认识的 id；升级 opencode 时一起核对
MODELS=(
  "opencode/deepseek-v4.1-flash-free|DeepSeek V4.1 Flash 免费版（OpenCode Zen 免费额度，不要 Key）"
  "deepseek/deepseek-flash|DeepSeek V4.1 Flash 1017（DeepSeek 官方，付费便宜，要 DEEPSEEK_API_KEY）"
  "deepseek/deepseek-v4-pro|DeepSeek V4 Pro（DeepSeek 官方，付费更强，要 DEEPSEEK_API_KEY）"
  "anthropic/claude-sonnet-5-5|Claude Sonnet 5.5（付费，要 ANTHROPIC_API_KEY）"
  "openai/gpt-6.1-sol|GPT-6.1 Sol（付费，要 OPENAI_API_KEY）"
)

# ---------- 小工具 ----------

say() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok() { printf '\033[1;32m✓ %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m%s\033[0m\n' "$*" >&2; }
ask() { local v; read -rp "$1${2:+ [$2]}: " v; echo "${v:-${2:-}}"; }
ask_secret() { local v; read -rsp "$1（输入不回显）: " v; echo >&2; echo "$v"; }
ask_required() {
  local v=""
  while [ -z "$v" ]; do v=$(ask "$1"); [ -n "$v" ] || warn "不能为空"; done
  echo "$v"
}
ask_secret_required() {
  local v=""
  while [ -z "$v" ]; do v=$(ask_secret "$1"); [ -n "$v" ] || warn "不能为空"; done
  echo "$v"
}
confirm() { local v; read -rp "$1 [y/N]: " v; [[ "$v" =~ ^[Yy] ]]; }
pause() { read -rp "回车返回菜单…" _ || true; }

fmt_secs() {
  if [ "$1" -lt 60 ]; then echo "${1} 秒"; else echo "$(($1 / 60)) 分 $(($1 % 60)) 秒"; fi
}

kill_tree() {
  local c
  for c in $(pgrep -P "$1" 2>/dev/null); do kill_tree "$c"; done
  kill "$1" 2>/dev/null || true
}

SPIN=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
RUN_LOG=""

# 跑一个要等的命令：输出进日志（${DEPLOY_LOG}），屏幕上转圈计时，并显示它最近在做什么。
# 命令输出里以 "==> " 开头的行算子阶段，每完成一个打一行。失败时打印日志最后几行。
# -q：成功失败都不打印结论，交给调用方（输出在 ${RUN_LOG}）。
# 传进来的应是单条命令或 && 串起来的命令：在 if 里调用时 set -e 不生效。
wait_run() {
  local quiet=0
  if [ "$1" = -q ]; then quiet=1; shift; fi
  local msg="$1"; shift
  [ -n "$RUN_LOG" ] && rm -f "$RUN_LOG"
  RUN_LOG=$(mktemp /tmp/thursday-run.XXXXXX)
  local start=$SECONDS stage_t=$SECONDS rc=0 i=0 pid stage="" line detail cols avail
  ( trap - ERR INT; "$@" ) >"$RUN_LOG" 2>&1 </dev/null &
  pid=$!
  trap 'kill_tree '"$pid"'; echo; warn "已中断。"; exit 130' INT
  if [ -t 1 ]; then
    cols=$(tput cols 2>/dev/null || echo 80)
    while kill -0 "$pid" 2>/dev/null; do
      line=$(tr '\r' '\n' < "$RUN_LOG" 2>/dev/null | grep '^==> ' | tail -n 1 || true)
      line=${line#==> }
      if [ -n "$line" ] && [ "$line" != "$stage" ]; then
        [ -n "$stage" ] && printf '\r\033[K  \033[32m✓\033[0m %s（%s）\n' "$stage" "$(fmt_secs $((SECONDS - stage_t)))"
        stage=$line; stage_t=$SECONDS
      fi
      detail=$(tail -c 400 "$RUN_LOG" 2>/dev/null | tr '\r' '\n' | grep -v '^[[:space:]]*$' | tail -n 1 || true)
      [[ "$detail" == "==> "* ]] && detail=""
      avail=$((cols - 2 * ${#msg} - 2 * ${#stage} - 24))
      [[ "$detail" == *[![:ascii:]]* ]] && avail=$((avail / 2))
      if [ "$avail" -lt 8 ]; then detail=""; elif [ "${#detail}" -gt "$avail" ]; then detail="${detail:0:$avail}…"; fi
      printf '\r\033[K  %s %s%s  \033[2m%s%s\033[0m' "${SPIN[$((i % 10))]}" "$msg" "${stage:+ · $stage}" \
        "$(fmt_secs $((SECONDS - start)))" "${detail:+  $detail}"
      i=$((i + 1))
      sleep 0.2
    done
    printf '\r\033[K'
  elif [ "$quiet" = 0 ]; then
    echo "  … $msg"
  fi
  wait "$pid" || rc=$?
  trap - INT
  { printf '\n=== %s  %s（退出码 %s）===\n' "$(date '+%F %T')" "$msg" "$rc"; cat "$RUN_LOG"; } >> "$DEPLOY_LOG" 2>/dev/null || true
  [ "$quiet" = 1 ] && return "$rc"
  local took
  took=$(fmt_secs $((SECONDS - start)))
  if [ "$rc" = 0 ]; then
    [ -n "$stage" ] && printf '  \033[32m✓\033[0m %s（%s）\n' "$stage" "$(fmt_secs $((SECONDS - stage_t)))"
    ok "${msg}（用时 ${took}）"
    return 0
  fi
  warn "✗ ${msg}：没成功（用时 ${took}）。最后的输出："
  tail -n 25 "$RUN_LOG" | sed 's/^/    /' >&2
  warn "  完整日志：$DEPLOY_LOG"
  return "$rc"
}

STEP=""
STEP_N=0
STEP_TOTAL=0
step() {
  STEP_N=$((STEP_N + 1))
  STEP="$1"
  printf '\n\033[1;34m[%d/%d] %s\033[0m\n' "$STEP_N" "$STEP_TOTAL" "$1"
}
on_error() {
  warn ""
  warn "✗ 在「${STEP:-未知步骤}」这一步出错了（原因见上面）。"
  warn "  修好后重新运行脚本，选「部署 / 更新」即可；每一步都可以重复跑。"
}

save_ops_conf() {
  umask 077
  printf 'REPO_URL=%q\nBRANCH=%q\nRUN_USER=%q\nTIMEZONE=%q\n' \
    "$REPO_URL" "$BRANCH" "$RUN_USER" "$TIMEZONE" > "$OPS_CONF"
}

user_vars() {
  UHOME=$(getent passwd "$RUN_USER" | cut -d: -f6)
  UID_N=$(id -u "$RUN_USER")
  REPO="$UHOME/thursday"
  BEING="$REPO/being"
  T="$BEING/body/bin/thursday"
  ENVF="$BEING/.env"
  SSH_KEY="$UHOME/.ssh/id_ed25519"
}

as_user() {
  (cd / && sudo -u "$RUN_USER" -H env XDG_RUNTIME_DIR="/run/user/$UID_N" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$UID_N/bus" \
    HOME="$UHOME" TERM="${TERM:-xterm-256color}" bash -lc "$*")
}

is_deployed() { id "$RUN_USER" >/dev/null 2>&1 && user_vars && [ -x "$T" ]; }

deployed() {
  is_deployed && return 0
  warn "还没部署过，先选「部署 / 更新」。"
  return 1
}

unit_active() { as_user "systemctl --user is-active --quiet $1" 2>/dev/null; }

owner_set() {
  as_user "cd '$BEING' && python3 -c \"import json,sys; sys.exit(0 if json.load(open('config/feishu.json')).get('owner_open_id') else 1)\"" 2>/dev/null
}

git_root() {
  (cd / && sudo -u "$RUN_USER" -H env HOME="$UHOME" GIT_TERMINAL_PROMPT=0 \
    GIT_SSH_COMMAND="ssh -i $SSH_KEY -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15" \
    git -c "safe.directory=*" "$@")
}

env_has() { [ -f "$ENVF" ] && grep -q "^$1=.\+" "$ENVF"; }

set_env_key() {
  mkdir -p "$(dirname "$ENVF")"
  touch "$ENVF"
  K="$1" V="$2" F="$ENVF" python3 - <<'PY'
import os
k, v, f = os.environ["K"], os.environ["V"], os.environ["F"]
lines = [l for l in open(f).read().splitlines() if l and not l.startswith(k + "=")]
open(f, "w").write("\n".join(lines + ([f"{k}={v}"] if v else [])) + "\n")
PY
  chown "$RUN_USER:" "$ENVF"
  chmod 600 "$ENVF"
}

key_var() {
  case "${1%%/*}" in
    deepseek) echo DEEPSEEK_API_KEY ;;
    anthropic) echo ANTHROPIC_API_KEY ;;
    openai) echo OPENAI_API_KEY ;;
    openrouter) echo OPENROUTER_API_KEY ;;
    google) echo GOOGLE_GENERATIVE_AI_API_KEY ;;
    moonshotai|moonshot) echo MOONSHOT_API_KEY ;;
    zhipuai) echo ZHIPU_API_KEY ;;
    *) echo "" ;;
  esac
}

current_model() {
  as_user "cd '$BEING' && python3 -c \"import json; print(json.load(open('config/engine.json')).get('model',''))\"" 2>/dev/null || true
}

write_model() {
  as_user "cd '$BEING' && python3 - <<PY
import json; p='config/engine.json'; d=json.load(open(p)); d['model']='$1'; json.dump(d, open(p,'w'), ensure_ascii=False, indent=2)
PY"
}

show_brain_crash() {
  warn "主脑没跑起来，opencode 一启动就退出了。它最后的屏幕（state/brain.crash.txt）："
  grep -v '^[[:space:]]*$' "$BEING/state/brain.crash.txt" 2>/dev/null | tail -n 25 | sed 's/^/    /' >&2 || warn "    （没有留下屏幕）"
  warn "  常见原因：模型 Key 不对或没配（菜单「换模型」）、模型名写错、网络连不上模型服务。把上面这段发给维护的人也能定位。"
}

restart_brain() {
  if wait_run "重启主脑（续接原会话）" as_user "'$T' brain stop >/dev/null; systemctl --user restart thursday-brain"; then
    as_user "'$T' brain status" || true
  else
    show_brain_crash
  fi
}

commit_home() { as_user "cd '$BEING' && git add -A && git commit -qm '$1'" >/dev/null 2>&1 || true; }

# 选模型。只问不写：选中的模型放 PICKED；要写进 .env 的 Key 放 PICKED_KEY / PICKED_VAL（不换 Key 时 PICKED_VAL 为空）。
pick_model() {
  local cur="${1:-}" i=1 entry choice
  PICKED=""; PICKED_KEY=""; PICKED_VAL=""
  echo "可选模型（当前：${cur:-未设置}）："
  for entry in "${MODELS[@]}"; do
    printf '  %d) %-38s %s\n' "$i" "${entry%%|*}" "${entry#*|}"
    i=$((i + 1))
  done
  printf '  %d) 手动输入（格式：厂商/模型）\n' "$i"
  choice=$(ask "选一个" 1)
  if [ "$choice" -ge 1 ] 2>/dev/null && [ "$choice" -lt "$i" ]; then
    PICKED=${MODELS[$((choice - 1))]%%|*}
  elif [ "$choice" = "$i" ]; then
    PICKED=$(ask "模型（如 deepseek/deepseek-reasoner）")
  else
    PICKED=$choice
  fi
  if [[ "$PICKED" != */* ]]; then
    warn "模型名要写成「厂商/模型」"; PICKED=""; return 1
  fi
  if ! model_known "$PICKED"; then
    warn "opencode 不认识 ${PICKED}。${PICKED%%/*} 下可用的有："
    model_list "${PICKED%%/*}" | head -n 30 | sed 's/^/    /' >&2
    PICKED=""; return 1
  fi
  PICKED_KEY=$(key_var "$PICKED")
  if [ -n "$PICKED_KEY" ]; then
    if env_has "$PICKED_KEY" && ! confirm "$PICKED_KEY 已经配过，要换新的吗"; then
      return 0
    fi
    PICKED_VAL=$(ask_secret "$PICKED_KEY")
    if [ -z "$PICKED_VAL" ] && ! env_has "$PICKED_KEY"; then
      warn "没有 ${PICKED_KEY}，$PICKED 用不了"; PICKED=""; return 1
    fi
  elif [ "${PICKED%%/*}" != opencode ]; then
    warn "不认识厂商「${PICKED%%/*}」，没法自动配 Key。可以在「密钥」菜单里按变量名手动加。"
  fi
}

OC_BIN='~/.opencode/bin/opencode'

# 列出 opencode 认识的某个厂商的模型。列表和 Key 对不对无关，用占位 Key 即可，不碰真 Key。
model_list() {
  local kv
  kv=$(key_var "$1/x")
  as_user "cd /tmp && ${kv:+$kv=placeholder} $OC_BIN models '$1' 2>/dev/null" 2>/dev/null || true
}

# 0 认识；1 不认识；opencode 还没装就当认识（装好后部署会再核对一次）
model_known() {
  as_user "[ -x $OC_BIN ]" 2>/dev/null || return 0
  model_list "${1%%/*}" | grep -qxF "$1"
}

# 装好引擎后核对当前模型；不认识就当场重选，免得主脑一启动就退出
ensure_model() {
  local cur
  cur=$(current_model)
  if [ -n "$cur" ] && model_known "$cur"; then
    ok "模型 $cur 可用"
    return 0
  fi
  warn "当前模型「${cur:-未设置}」opencode 不认识，主脑会一启动就退出。重新选一个："
  until pick_model "$cur"; do :; done
  save_picked_key || true
  write_model "$PICKED"
  as_user "'$T' build" >/dev/null
  commit_home "换模型：${cur:-未设置} → $PICKED"
  need_restart brain "换了模型"
  ok "主模型：$PICKED"
}

save_picked_key() {
  if [ -n "$PICKED_KEY" ] && [ -n "$PICKED_VAL" ]; then
    set_env_key "$PICKED_KEY" "$PICKED_VAL"
    ok "已写入 $PICKED_KEY"
    return 0
  fi
  return 1
}

# ---------- 部署 / 更新：准备（要你参与） ----------

venv_ok() { python3 -c 'import ensurepip' >/dev/null 2>&1; }

install_deps() {
  # needrestart 装完包会弹框问重启哪些服务，看不见又没人按就会一直卡住
  export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a NEEDRESTART_SUSPEND=1
  dpkg --configure -a >/dev/null 2>&1 || true
  wait_run "更新软件源" apt-get update
  local pyver
  pyver=$(python3 -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)
  # Debian/Ubuntu 要装带版本号的 venv 包，光装 python3-venv 经常没有 ensurepip
  wait_run "安装系统依赖（通常 1~2 分钟）" apt-get install -y git tmux cron python3 python3-venv python3-pip rsync curl \
    ca-certificates e2fsprogs openssh-client ${pyver:+python${pyver}-venv}
}

system_setup() {
  if ! command -v tmux >/dev/null || ! command -v git >/dev/null || ! command -v crontab >/dev/null \
     || ! command -v rsync >/dev/null || ! command -v ssh-keygen >/dev/null || ! venv_ok; then
    install_deps
  fi
  systemctl enable --now cron >/dev/null 2>&1 || true
  timedatectl set-timezone "$TIMEZONE" 2>/dev/null || true
  id "$RUN_USER" >/dev/null 2>&1 || useradd -m -s /bin/bash "$RUN_USER"
  loginctl enable-linger "$RUN_USER"
  user_vars
  for _ in $(seq 1 20); do [ -d "/run/user/$UID_N" ] && break; sleep 0.5; done
  ok "系统就绪（运行用户 ${RUN_USER}）"
}

repo_questions() {
  if [ ! -f "$OPS_CONF" ]; then
    REPO_URL=$(ask "代码仓库地址" "$REPO_URL")
    save_ops_conf
  fi
}

ssh_url() {
  if [[ "$1" =~ ^https://github\.com/([^/]+)/([^/]+)$ ]]; then
    echo "git@github.com:${BASH_REMATCH[1]}/${BASH_REMATCH[2]%.git}.git"
  else
    echo "$1"
  fi
}

ensure_ssh_key() {
  install -d -m 700 -o "$RUN_USER" -g "$(id -gn "$RUN_USER")" "$UHOME/.ssh"
  if [ ! -f "$SSH_KEY" ]; then
    sudo -u "$RUN_USER" -H ssh-keygen -q -t ed25519 -N "" -f "$SSH_KEY" -C "thursday@$(hostname -s)"
  fi
}

# 真正用 git 访问一次仓库来判断（ssh -T git@github.com 认证成功也会返回 1，不能拿它的退出码判断）
repo_reachable() {
  GIT_ERR=""
  wait_run -q "检查能否访问 $REPO_URL" git_root ls-remote "$REPO_URL" HEAD && return 0
  GIT_ERR=$(cat "$RUN_LOG")
  return 1
}

ensure_git_access() {
  if repo_reachable; then
    ok "能访问代码仓库 $REPO_URL"
    return 0
  fi
  # 公开仓库用 https 就能拉；私有仓库要 SSH 公钥
  local url
  url=$(ssh_url "$REPO_URL")
  if [ "$url" != "$REPO_URL" ]; then
    REPO_URL=$url
    save_ops_conf
    if repo_reachable; then ok "能访问代码仓库 $REPO_URL"; return 0; fi
  fi
  ensure_ssh_key
  echo
  echo "这台机器还不能拉代码。把下面这一整行公钥加到 GitHub："
  echo
  printf '\033[1m%s\033[0m\n' "$(cat "$SSH_KEY.pub")"
  echo
  echo "加到哪里（二选一）："
  echo "  · 仅这个仓库（推荐）：仓库页面 → Settings → Deploy keys → Add deploy key，不用勾写权限"
  echo "  · 你的账号：https://github.com/settings/keys → New SSH key"
  echo
  local a
  while true; do
    read -rp "加好后直接回车检查（q 退出）: " a
    [ "$a" = q ] && exit 1
    if repo_reachable; then
      ok "连上了"
      return 0
    fi
    warn "还连不上：$(printf '%s' "$GIT_ERR" | tail -n 1)"
    case "$GIT_ERR" in
      *"Permission denied"*) warn "公钥还没生效：确认整行都复制了，并且加在 ${REPO_URL} 这个仓库（或你的账号）下。" ;;
      *"not found"*|*"Repository not found"*) warn "仓库地址不对，或这把公钥没有这个仓库的权限。" ;;
      *"timed out"*|*"Could not resolve"*) warn "这台机器连不上 github.com，检查网络或防火墙。" ;;
    esac
  done
}

FEISHU_ID_IN=""
FEISHU_SECRET_IN=""

collect_answers() {
  if ! env_has FEISHU_APP_ID || ! env_has FEISHU_APP_SECRET; then
    echo "飞书应用凭据（飞书开放平台 → 你的应用 → 凭证与基础信息）："
    FEISHU_ID_IN=$(ask_required "App ID")
    FEISHU_SECRET_IN=$(ask_secret_required "App Secret")
  else
    ok "飞书凭据已配置"
  fi
  if [ "$FRESH" = 1 ]; then
    echo
    echo "选主模型（以后在菜单「换模型」里随时改）："
    until pick_model ""; do :; done
  fi
}

write_answers() {
  if [ -n "$FEISHU_ID_IN" ]; then
    set_env_key FEISHU_APP_ID "$FEISHU_ID_IN"
    set_env_key FEISHU_APP_SECRET "$FEISHU_SECRET_IN"
    ok "飞书凭据已写入 .env（权限 600，不进 git）"
    need_restart feishu "飞书凭据变了"
  fi
  if [ "$FRESH" = 1 ] && [ -n "${PICKED:-}" ]; then
    save_picked_key || true
    write_model "$PICKED"
    ok "主模型：$PICKED"
  fi
}

# ---------- 部署 / 更新：自动安装 ----------

update_code() {
  install -d -o "$RUN_USER" -g "$(id -gn "$RUN_USER")" "$REPO"
  if [ -d "$REPO/.git" ]; then
    git_root -C "$REPO" remote set-url origin "$REPO_URL"
    wait_run "拉取最新代码" git_root -C "$REPO" fetch --progress origin "$BRANCH"
    git_root -C "$REPO" checkout -q "$BRANCH"
    git_root -C "$REPO" merge -q --ff-only "origin/$BRANCH"
  elif [ -n "$(ls -A "$REPO")" ]; then
    # 搬家：住处先拷过来了，就地接上仓库；being/ 在 .gitignore 里，不会被动到
    chown -R "$RUN_USER:" "$REPO"
    git_root -C "$REPO" init -q
    git_root -C "$REPO" remote add origin "$REPO_URL"
    wait_run "拉取代码" git_root -C "$REPO" fetch --progress origin "$BRANCH"
    git_root -C "$REPO" checkout -q -f -B "$BRANCH" "origin/$BRANCH"
  else
    wait_run "克隆代码" git_root clone --progress -b "$BRANCH" "$REPO_URL" "$REPO"
  fi
  chown -R "$RUN_USER:" "$REPO"
  ok "$(git_root -C "$REPO" log -1 --format='代码版本：%h %s（%cr）')"
  local new="$REPO/deploy/deploy.sh"
  if [ -f "$new" ] && [ "$SELF" != "$(readlink -f "$new")" ] && ! cmp -s "$new" "$SELF"; then
    # 先写临时文件再 mv：正在运行的脚本不会被改到一半
    install -m 755 "$new" "$SELF.new" && mv -f "$SELF.new" "$SELF"
    echo "运维脚本本身也更新了，下次运行就是新版。"
  fi
}

same_dir() { diff -rq --exclude __pycache__ "$1" "$2" >/dev/null 2>&1; }

# 记下「这次部署时种子身体长什么样」。下次它的身体还和这份一样，说明它没自己改过，可以放心跟上新种子。
remember_seed_body() {
  install -d -m 700 "$OPS_STATE"
  rsync -a --delete --exclude __pycache__ "$REPO/seed/being/body/" "$OPS_STATE/seed-body/"
}

runtime_sig() { cat "$BEING/body/requirements.txt" "$BEING/body/bootstrap.sh" 2>/dev/null | sha256sum | cut -d' ' -f1; }

# 用种子覆盖身体：先提交，再装依赖 + 冒烟测试（bootstrap）；不过就回滚。
upgrade_body() {
  commit_home "升级身体前"
  as_user "rsync -a --delete --exclude __pycache__ '$REPO/seed/being/body/' '$BEING/body/' && chmod +x '$T' '$BEING/body/bootstrap.sh'"
  if wait_run "安装并测试新身体" as_user "'$BEING/body/bootstrap.sh'"; then
    install -d -m 700 "$OPS_STATE"
    runtime_sig > "$OPS_STATE/runtime.sig"
    commit_home "升级身体"
    return 0
  fi
  warn "新身体没通过，已回滚到原来的身体。"
  as_user "cd '$BEING' && git checkout -q -- body/ && git clean -fdq body/"
  return 1
}

seed_home() {
  if [ "$FRESH" = 1 ]; then
    as_user "cd '$REPO' && rsync -a --ignore-existing seed/being/ being/ && chmod +x being/body/bin/thursday being/body/bootstrap.sh"
    remember_seed_body
    ok "从种子播了新住处"
    return 0
  fi
  ok "保留现有住处（记忆、会话、密钥都不动）"
  if same_dir "$REPO/seed/being/body" "$BEING/body"; then
    remember_seed_body
    ok "身体代码已是最新"
    return 0
  fi
  local untouched=0
  if [ -d "$OPS_STATE/seed-body" ]; then
    same_dir "$OPS_STATE/seed-body" "$BEING/body" && untouched=1
  elif ! owner_set; then
    untouched=1   # 还没认主人，等于刚播下的新住处
  fi
  if [ "$untouched" = 1 ]; then
    echo "种子里的身体代码更新了，它自己没改过，自动跟上…"
    if upgrade_body; then
      remember_seed_body
      need_restart feishu "身体代码更新"
      need_restart brain "身体代码更新"
      ok "身体代码已更新"
    fi
  else
    ok "它自己改过身体代码，保留它的（要强制用种子覆盖：菜单「更多」→「用种子覆盖身体」）"
  fi
}

runtime_ready() {
  [ -x "$BEING/.venv/bin/pip" ] && [ "$(cat "$OPS_STATE/runtime.sig" 2>/dev/null)" = "$(runtime_sig)" ] \
    && as_user "command -v opencode >/dev/null || [ -x ~/.opencode/bin/opencode ] || [ -x '$BEING/.tools/node_modules/.bin/opencode' ]"
}

runtime() {
  if runtime_ready && wait_run -q "检查运行环境" as_user "'$T' check"; then
    ok "运行环境没有变化，跳过安装"
  else
    venv_ok || install_deps
    # 上次失败可能留下半截 .venv（有 python 没 pip）
    if [ -d "$BEING/.venv" ] && [ ! -x "$BEING/.venv/bin/pip" ]; then rm -rf "$BEING/.venv"; fi
    local what="安装运行环境（第一次要几分钟，之后很快）"
    if ! wait_run "$what" as_user "'$BEING/body/bootstrap.sh'"; then
      warn "补装系统依赖后重试一次…"
      install_deps
      rm -rf "$BEING/.venv"
      wait_run "$what" as_user "'$BEING/body/bootstrap.sh'"
    fi
    install -d -m 700 "$OPS_STATE"
    runtime_sig > "$OPS_STATE/runtime.sig"
  fi
  if [ -d "$BEING/.git" ]; then
    as_user "cd '$BEING' && { git config user.name >/dev/null || git config user.name Thursday; } && { git config user.email >/dev/null || git config user.email thursday@localhost; }"
  else
    as_user "'$T' init" >/dev/null
  fi
}

install_guard() {
  local before after
  before=$(cat /var/lib/thursday-guard/sha256.json 2>/dev/null || true)
  RUN_USER="$RUN_USER" BEING="$BEING" bash "$REPO/deploy/guard/install.sh" >/dev/null
  after=$(cat /var/lib/thursday-guard/sha256.json 2>/dev/null || true)
  if [ "$before" = "$after" ]; then
    ok "宪法和守卫没有变化"
  else
    ok "宪法和守卫已更新（/etc/thursday，root 所有）"
    need_restart brain "宪法或守卫更新了"
  fi
}

RESTART_FEISHU=""
RESTART_BRAIN=""
need_restart() {
  case "$1" in
    feishu) RESTART_FEISHU="${RESTART_FEISHU:+${RESTART_FEISHU}、}$2" ;;
    brain) RESTART_BRAIN="${RESTART_BRAIN:+${RESTART_BRAIN}、}$2" ;;
  esac
}

services() {
  local was_feishu=0 was_brain=0
  unit_active thursday-feishu && was_feishu=1
  unit_active thursday-brain && was_brain=1
  # enable --now 只拉起没在跑的，不会重启正在跑的
  wait_run "登记后台服务和生物钟" as_user "'$T' systemd install && '$T' cron install && '$T' build"
  if [ "$was_feishu" = 1 ] && [ -n "$RESTART_FEISHU" ]; then
    wait_run "重启飞书守护进程（${RESTART_FEISHU}）" as_user "systemctl --user restart thursday-feishu"
  fi
  if [ "$was_brain" = 1 ] && [ -n "$RESTART_BRAIN" ]; then
    wait_run "重启主脑，续接原会话（${RESTART_BRAIN}）" as_user "'$T' brain stop >/dev/null; systemctl --user restart thursday-brain" || true
  fi
  if [ "$was_feishu$was_brain" = 11 ] && [ -z "$RESTART_FEISHU$RESTART_BRAIN" ]; then
    ok "服务一直在跑，这次没有需要重启的（会话不受影响）"
  fi
  sleep 2
  local bad=0
  if ! as_user "'$T' brain status" >/dev/null 2>&1; then
    bad=1
    wait_run -q "再拉一次主脑" as_user "systemctl --user restart thursday-brain" || true
    if ! as_user "'$T' brain status" >/dev/null 2>&1; then
      show_brain_crash
    else
      bad=0
    fi
  fi
  unit_active thursday-feishu || { warn "飞书守护进程没跑起来，可以在「更多」→「看日志」里看原因"; bad=1; }
  if [ "$bad" = 0 ]; then ok "主脑、飞书守护进程、生物钟都在运行"; fi
  commit_home deploy
  wait_run -q "守卫巡检" sh -c '/usr/local/sbin/thursday-guard >> /var/log/thursday-guard.log 2>&1' || true
}

do_deploy() {
  set -E
  trap on_error ERR
  RESTART_FEISHU=""
  RESTART_BRAIN=""
  local t0=$SECONDS
  STEP_N=0
  STEP_TOTAL=7
  say "部署 / 更新"
  echo "可以放心重复运行：记忆、会话、密钥都保留；只在缺东西时问你，没变化的部分会跳过，服务只在需要时重启。"

  step "准备系统"
  system_setup
  FRESH=0
  [ -d "$BEING/body" ] || FRESH=1

  step "代码仓库访问"
  repo_questions
  ensure_git_access

  step "凭据与模型"
  collect_answers
  echo
  if [ "$FRESH" = 1 ]; then
    echo "需要你操作的都问完了，下面自动进行（第一次大约 3~5 分钟）。"
  else
    echo "下面自动进行，不用再操作。"
  fi

  step "拉取代码"
  update_code

  step "住处与凭据"
  seed_home
  write_answers

  step "运行环境"
  runtime

  ensure_model

  step "守卫与服务"
  install_guard
  services

  trap - ERR
  echo
  ok "部署完成，总用时 $(fmt_secs $((SECONDS - t0)))"
  do_status
  echo
  if [ "$FRESH" = 1 ]; then
    echo "最后一步：在飞书里私聊机器人一句话，第一个私聊的人会被登记为主人。"
  fi
  echo "提醒：同一个飞书应用只能有一个长连接，别的机器上的 Thursday 要先停掉。"
}

# ---------- 其他操作 ----------

do_status() {
  deployed || return 0
  say "状态"
  echo "模型：$(current_model)"
  local u
  for u in thursday-brain thursday-feishu; do
    printf '%-16s %s\n' "$u" "$(as_user "systemctl --user is-active $u" 2>/dev/null || true)"
  done
  echo "守卫最近一次：$(grep -v '^  ' /var/log/thursday-guard.log 2>/dev/null | tail -n 1 || true)"
  echo "磁盘余量：$(df -h "$UHOME" | awk 'NR==2{print $4}')"
  echo
  as_user "'$T' reconcile" || true
}

do_model() {
  deployed || return 0
  say "换模型"
  local old
  old=$(current_model)
  KEY_CHANGED=0
  pick_model "$old" || return 0
  if save_picked_key; then KEY_CHANGED=1; fi
  if [ "$PICKED" = "$old" ] && [ "$KEY_CHANGED" = 0 ]; then echo "没有变化。"; return 0; fi
  write_model "$PICKED"
  as_user "'$T' build" >/dev/null
  commit_home "换模型：$old → $PICKED"
  restart_brain
  echo "已换成 ${PICKED}。可以选「看主脑」确认没有报错。"
}

do_keys() {
  deployed || return 0
  say "密钥（只显示有没有，不显示内容）"
  local k
  for k in FEISHU_APP_ID FEISHU_APP_SECRET DEEPSEEK_API_KEY ANTHROPIC_API_KEY OPENAI_API_KEY; do
    printf '  %-20s %s\n' "$k" "$(env_has "$k" && echo 已设置 || echo 未设置)"
  done
  echo
  echo "  1) 换飞书应用或凭据"
  echo "  2) 设置或更换某个 Key（按变量名）"
  echo "  3) 删除某个 Key"
  echo "  0) 返回"
  case "$(ask "选一个" 0)" in
    1) change_feishu ;;
    2)
      k=$(ask "变量名（如 DEEPSEEK_API_KEY、ANTHROPIC_API_KEY、OPENAI_API_KEY）")
      [ -n "$k" ] || return 0
      case "$k" in FEISHU_APP_ID|FEISHU_APP_SECRET) change_feishu; return 0 ;; esac
      set_env_key "$k" "$(ask_secret "$k")"
      echo "已写入 $k"
      if confirm "现在重启主脑让它生效吗"; then restart_brain; fi ;;
    3)
      k=$(ask "要删除的变量名")
      if [ -n "$k" ] && confirm "确定删除 $k"; then set_env_key "$k" ""; echo "已删除 $k"; fi ;;
  esac
}

# 用 App ID / Secret 换一次 tenant_access_token，确认凭据是对的。凭据走环境变量，不进命令行参数。
feishu_creds_ok() {
  FID="$1" FSEC="$2" python3 - <<'PY'
import json, os, sys, urllib.request
body = json.dumps({"app_id": os.environ["FID"], "app_secret": os.environ["FSEC"]}).encode()
req = urllib.request.Request("https://open.feishu.cn/open-apis/auth/v3/tenant_access_token/internal", body,
                             {"Content-Type": "application/json; charset=utf-8"})
try:
    r = json.load(urllib.request.urlopen(req, timeout=15))
except Exception as e:
    print(f"连不上飞书开放平台：{type(e).__name__}"); sys.exit(2)
if r.get("code") == 0:
    sys.exit(0)
print(f"飞书说凭据不对：code={r.get('code')} {r.get('msg', '')}"); sys.exit(1)
PY
}

feishu_console_checklist() {
  echo "新应用在飞书开放平台要配好这几样（缺一样都收不到或发不出）："
  echo "  1. 添加应用能力 → 机器人"
  echo "  2. 权限管理 → 开通：im:message、im:message.p2p_msg:readonly、im:message.group_at_msg:readonly、"
  echo "     im:message:send_as_bot、im:chat:readonly"
  echo "  3. 事件与回调 → 订阅方式选「使用长连接接收事件」→ 添加事件 im.message.receive_v1"
  echo "     （保存长连接时飞书要求守护进程在线，所以等这里重启完再去点保存）"
  echo "  4. 版本管理与发布 → 创建版本并发布（不发布，权限和事件都不生效）"
  echo "  5. 同一个应用只能有一个长连接：别的机器上用这个应用的 Thursday 要先停掉"
}

change_feishu() {
  local old_id new_id sec why
  old_id=$(grep '^FEISHU_APP_ID=' "$ENVF" 2>/dev/null | cut -d= -f2- || true)
  new_id=$(ask "FEISHU_APP_ID" "$old_id")
  [ -n "$new_id" ] || { warn "App ID 不能为空"; return 0; }
  if [ "$new_id" = "$old_id" ]; then
    sec=$(ask_secret "FEISHU_APP_SECRET（直接回车保留原来的）")
    [ -n "$sec" ] || sec=$(grep '^FEISHU_APP_SECRET=' "$ENVF" 2>/dev/null | cut -d= -f2- || true)
  else
    sec=$(ask_secret_required "新应用的 FEISHU_APP_SECRET")
  fi
  echo "检查凭据…"
  if why=$(feishu_creds_ok "$new_id" "$sec"); then
    ok "凭据有效"
  else
    warn "$why"
    confirm "凭据没通过检查，仍然保存吗" || { echo "没改。"; return 0; }
  fi
  set_env_key FEISHU_APP_ID "$new_id"
  set_env_key FEISHU_APP_SECRET "$sec"
  if [ -n "$old_id" ] && [ "$new_id" != "$old_id" ]; then
    # open_id 按应用区分：换应用后，旧应用下的主人、联系人 id 全部作废
    say "换了飞书应用，清掉旧应用下的主人和联系人 id"
    as_user "cd '$BEING' && python3 - <<'PY'
import json; p='config/feishu.json'; d=json.load(open(p))
d.update(owner_open_id='', owner_chat_id='', contacts={})
json.dump(d, open(p,'w'), ensure_ascii=False, indent=2)
PY"
    rm -f /var/lib/thursday-guard/owner
    as_user "'$T' build" >/dev/null
    commit_home "换飞书应用"
  fi
  wait_run "重启飞书守护进程" as_user "systemctl --user restart thursday-feishu && sleep 6" || true
  as_user "journalctl --user -u thursday-feishu --since '-20s' --no-pager -o cat" 2>/dev/null \
    | grep -iE "error|fail|exception|code=" | tail -n 5 | sed 's/^/    /' || true
  restart_brain
  if [ -n "$old_id" ] && [ "$new_id" != "$old_id" ]; then
    echo
    feishu_console_checklist
    echo
    echo "都配好后，用你自己的飞书私聊新机器人一句话：第一个私聊的人会被重新登记为主人。"
  fi
}

do_say() {
  deployed || return 0
  local text
  text=$(ask "要对它说的话（以主人身份送进主脑）")
  [ -n "$text" ] || return 0
  as_user "'$T' inject --kind owner $(printf '%q' "$text")"
  echo "要回复的话它会发到你的飞书；也可以选「看主脑」看它在做什么。"
}

do_attach() {
  deployed || return 0
  echo "进入主脑界面，可以直接打字跟它说话。出来按 Ctrl-b 再按 d；不要按 Ctrl-c，那会把它停掉。"
  read -rp "回车进入…" _
  as_user "tmux attach -t thursday" || warn "主脑没在跑，选「重启」把它拉起来。"
}

do_logs() {
  deployed || return 0
  echo "  1) 飞书守护进程（实时，Ctrl-c 退出）"
  echo "  2) 守卫巡检"
  echo "  3) 生物钟"
  echo "  4) 今天的流水"
  echo "  5) 部署过程（装依赖、拉代码等的完整输出）"
  echo "  6) 主脑为什么起不来（引擎最后的屏幕 + 服务日志）"
  case "$(ask "选一个" 1)" in
    1) as_user "journalctl --user -u thursday-feishu -n 50 -f" || true ;;
    2) tail -n 40 /var/log/thursday-guard.log 2>/dev/null || echo "还没有守卫日志" ;;
    3) tail -n 40 "$BEING/state/cron.log" 2>/dev/null || echo "还没有生物钟日志" ;;
    4) cat "$BEING/ledger/$(date +%F).md" 2>/dev/null || echo "今天还没有流水" ;;
    5) tail -n 80 "$DEPLOY_LOG" 2>/dev/null || echo "还没有部署日志" ;;
    6) cat "$BEING/state/brain.crash.txt" 2>/dev/null || echo "没有留下引擎屏幕"
       as_user "journalctl --user -u thursday-brain -n 30 --no-pager" || true ;;
  esac
}

do_restart() {
  deployed || return 0
  echo "  1) 主脑（续接原会话）"
  echo "  2) 飞书守护进程"
  echo "  3) 都重启"
  case "$(ask "选一个" 3)" in
    1) restart_brain ;;
    2) as_user "systemctl --user restart thursday-feishu" && echo "飞书守护进程已重启" ;;
    3) as_user "systemctl --user restart thursday-feishu"; restart_brain ;;
  esac
}

do_upgrade() {
  deployed || return 0
  say "用种子覆盖身体"
  if same_dir "$REPO/seed/being/body" "$BEING/body"; then echo "它的身体已经和种子一样，不用覆盖。"; return 0; fi
  echo "平时不用选这个：它没自己改过的话，「部署 / 更新」会自动跟上种子。"
  echo "这里会连它自己改过的身体代码一起覆盖。覆盖前先提交（git 历史里能找回）；装不上或测试不过就自动回滚。"
  confirm "确定覆盖" || return 0
  if upgrade_body; then
    remember_seed_body
    wait_run "重启飞书守护进程" as_user "systemctl --user restart thursday-feishu"
    restart_brain
  fi
}

do_stop() {
  deployed || return 0
  say "停止（搬到别的机器前用）"
  echo "会导出主会话、卸掉生物钟、停掉并禁用主脑和飞书守护进程，再提交住处。"
  confirm "确定停止" || return 0
  wait_run "导出主会话、卸生物钟、停服务" as_user "'$T' down" || true
  as_user "systemctl --user disable --now thursday-brain thursday-feishu" >/dev/null 2>&1 || true
  echo "已停止。要在这台机器上恢复，选「部署 / 更新」。"
}

# ---------- 入口 ----------

run() {
  case "$1" in
    deploy|update) do_deploy ;;
    status) do_status ;;
    model) do_model ;;
    keys) do_keys ;;
    say) do_say ;;
    attach) do_attach ;;
    logs) do_logs ;;
    restart) do_restart ;;
    upgrade) do_upgrade ;;
    stop) do_stop ;;
    *) warn "不认识的动作：$1（可用：deploy status model keys say attach logs restart upgrade stop）"; return 1 ;;
  esac
}

if [ $# -gt 0 ]; then
  run "$1"
  exit
fi

quick_status() {
  if ! is_deployed; then
    echo "  当前：还没部署 → 直接回车开始部署"
    return
  fi
  local b=没在跑 f=没在跑
  as_user "'$T' brain status" >/dev/null 2>&1 && b=运行中
  unit_active thursday-feishu && f=运行中
  if [ "$b$f" = 运行中运行中 ]; then
    echo "  当前：主脑运行中，飞书运行中（模型 $(current_model)）"
  else
    echo "  当前：主脑${b}，飞书${f} → 直接回车会自动修复"
  fi
}

more_menu() {
  cat <<'EOF'

  更多
  ─────────────────────────────
   1) 跟它说一句话
   2) 看主脑（进入它的界面）
   3) 看日志
   4) 重启
   5) 用种子覆盖身体（连它自己改的一起覆盖）
   6) 停止（搬到别的机器前用）
   0) 返回
EOF
  case "$(ask "选一个" 0)" in
    1) do_say; pause ;;
    2) do_attach ;;
    3) do_logs; pause ;;
    4) do_restart; pause ;;
    5) do_upgrade; pause ;;
    6) do_stop; pause ;;
    *) ;;
  esac
}

while true; do
  echo
  echo "  Thursday 运维"
  echo "  ─────────────────────────────"
  quick_status
  cat <<'EOF'

   1) 部署 / 更新 / 修复（默认，可随时重复运行，不会重置）
   2) 状态与对账
   3) 换模型
   4) 飞书与密钥
   5) 更多（说话、看主脑、日志、重启、覆盖身体、停止）
   0) 退出
EOF
  case "$(ask "选一个" 1)" in
    1) bash "$SELF" deploy || true; pause ;;
    2) do_status; pause ;;
    3) do_model; pause ;;
    4) do_keys; pause ;;
    5) more_menu ;;
    0|q) exit 0 ;;
    *) warn "没有这个选项" ;;
  esac
done
