# Thursday

一个替李伟跟进个人事务的 being。名字取自 2026-12-10（星期四）：「我叫 Thursday，因为我是在一个星期四被起名的。」

按《养一个 being：搭建指南》和 [docs/BEING_PRODUCT_PLAN.md](docs/BEING_PRODUCT_PLAN.md) 实现。

**阶段 0 可以上线。** 当前是指南说的起步形态：单引擎 + 必读页 + memory + 飞书通道 + 生物钟，本机已跑通，VPS 用运维脚本 `deploy/vps-deploy.sh` 部署即可。双引擎切换、分身、异地备份等**故意不预装**——等真撞到失忆、限额、并发痛点时，让它自己补，长出来的比提前设计的更顺手。

上线只要两步：① 代码推到 GitHub；② Mac 上运行 `scripts/to-vps.sh root@你的VPS --move`（会先停掉本机的 Thursday，因为同一个飞书应用只能有一个长连接）。正式用建议配 `DEEPSEEK_API_KEY`（免费通道有日限额，只适合搭建期）。

---

## 实现逻辑

**80% 文档与记忆 + 20% 极薄胶水。** 推理引擎直接用现成的 CLI 代理（默认 opencode），不自造 Agent 框架；「它」是住处目录里的状态，不是底下的模型。机制是种子，不是终态——参考实现也是跑起来后一路撞坑自己长出来的。

### 三层

| 层 | 在哪 | 是什么 |
|---|---|---|
| 住处（它） | `being/`（独立私有 git 仓库，不进本仓库） | 必读页 `AGENTS.md`、分片 `self/`、记忆、日记、流水、对话原文、配置、主会话导出 `sessions/`、以及它自己的身体 `body/` |
| 主脑（引擎） | tmux 会话 `thursday` 里常驻的 opencode | 一个主会话用到底；工作目录 = 住处；每轮自动读 `AGENTS.md`；用文件和 bash 工具做事 |
| 胶水（小部件） | 住处里的 `body/` | 飞书收发、定时唤醒、全文检索、必读页生成、对账；几百到一千行 Python，归它自己维护 |

本仓库的 `seed/being/` 只是种子：播下去之后，住处会自己演化，身体代码也可能被它改掉。改身体前先 commit，改完跑 `thursday check`，不过就回滚。

### 一轮怎么转

```
飞书 ──长连接── thursday feishu（去重、私聊全收、群里只收 @、秒回「来了」）─┐
cron ── remind fire / wake / daily ──────────────────────────────────────┼─ 粘贴进 ─→ tmux：thursday
主人 ── tmux attach -t thursday，直接打字 ────────────────────────────────┘           （主会话，工作目录 = being/）
                                                                                              │
                                              回不回由它自己定：thursday say --reply / --to ←┘
```

要点：

- 外部事件是**输入不是指令**。每条事件前带一行【事实】（中文星期、机器、今日用量）。
- **除了被 @ 时的「来了」，没有任何话替它自动发出。** 要说话，它必须自己调 `thursday say`；发之前打印目标，目标不唯一或消息号对不上就拒绝。
- 「实际结构」一节由 `thursday build` **读真实系统生成**（crontab、托管方式、主会话号），它不手写。`thursday reconcile` 拿必读页和实际对账。
- 主会话号和导出在 `sessions/`，跟着住处走；换机器时导入，用原会话号接着聊。
- 引擎与模型写在 `config/engine.json`（`engine` / `model`），换底座主要改配置，不改核心记忆。

### 底线怎么守（只在 VPS 上）

住处里的东西它都能改；底线放在住处之外、它改不了的地方。部署脚本以 root 安装 [`deploy/guard/`](deploy/guard/)：

- **宪法** `/etc/thursday/constitution.md`：归 root，加了 `chattr +i`。主脑以 `OPENCODE_CONFIG_DIR=/etc/thursday/opencode` 启动，守卫插件**每次调用模型都把宪法放进系统提示**，压缩时也要求摘要原样保留，所以它不靠必读页，也冲不掉。
- **插件的确定性拦截**：
  - bash 和文件工具里，读写 `.env`、sudo/chattr/chown、碰 `/etc/thursday` 或 `OPENCODE_*`、强推或重写 git 历史、删对话原文，都直接拒绝执行；
  - bash 里看不到密钥类的环境变量；
  - 主会话压缩后，下一条事件前自动附上恢复包。
- **root 巡检**（`/etc/cron.d/thursday-guard`，每 5 分钟）：
  - 查宪法和插件的哈希、属主、不可修改属性；
  - 查运行用户有没有提权；
  - 查主脑是否带着插件启动；
  - 把住处 git 拉进 root 持有的镜像，只接受追加（历史被改写就拒绝并告警）；
  - 查主人 open_id 有没有被换。

  结果写到 `/var/lib/thursday-guard/status.json`，它的对账能看到；有变化就用飞书私聊直接告诉你，不经过它。
- `thursday say` 发给主人以外的人时，身份证、手机号、银行卡号自动打码。

它不是密不透风：它有 bash，还是能用不显眼的写法读文件、发请求。目的是把“不小心”和“被别人一句话骗了”挡在确定性代码外面，真要越界会留下痕迹并被告警。改宪法：改 `deploy/guard/constitution.md`，推送后在运维脚本里选「部署 / 更新」。

### 日常迭代怎么做

| 你想做的事 | 怎么做 |
|---|---|
| 改规矩、纠正做法、让它记一件事 | 飞书里直接说；它自己写进 `memory/` / `self/40_lessons.md`，再 `thursday build` |
| 手动改规则或回滚 | 打开住处里的 Markdown / Python，或用住处自己的 git |
| 换模型 | 运维脚本菜单「换模型」；或先在菜单里放好 Key，再在飞书里让它换 |
| 必须人工出手的 | 配 API Key / 飞书凭证、机器死了之后重启或搬家（都在运维脚本菜单里） |

---

## 部署到 VPS

所有服务器上的操作都通过一个运维脚本 [`deploy/vps-deploy.sh`](deploy/vps-deploy.sh) 完成，不需要登录服务器改文件。细节见 [docs/DEPLOY.md](docs/DEPLOY.md)。

**前提：** Ubuntu 22.04 / 24.04 或 Debian 12，能用 root 登录，能访问 GitHub、飞书和模型 API；代码已推到 GitHub；准备好飞书 App ID 和 App Secret。

### 第一次上线

在 Mac 的仓库根目录运行一条命令：

```sh
scripts/to-vps.sh root@你的VPS --move    # 搬家：停掉本机的 Thursday，把住处拷过去，在 VPS 上部署
scripts/to-vps.sh root@你的VPS           # 全新：只传脚本，在 VPS 上从种子播一个新的
```

脚本会依次问你：
- 代码仓库地址和分支（直接回车用默认值）；
- 私有仓库的只读 token（公开仓库直接回车）；
- 飞书 App ID 和 App Secret；
- 全新部署时，再选一个主模型。

密钥输入时不回显，写在服务器上，不进 git。全新部署完成后，在飞书里私聊机器人一句话，第一个私聊的人会被登记为主人。

### 之后的一切

```sh
scripts/to-vps.sh root@你的VPS           # 在 Mac 上：同步最新运维脚本并打开菜单
ssh -t root@你的VPS bash vps-deploy.sh   # 或者直接打开菜单
```

```
   1) 部署 / 更新（默认，直接回车）
   2) 状态与对账
   3) 换模型
   4) 密钥与飞书应用
   5) 跟它说一句话
   6) 看主脑
   7) 看日志
   8) 重启
   9) 升级身体（用种子覆盖它的代码）
  10) 停止（搬家前）
```

- **部署 / 更新**：拉最新代码，装好环境、宪法守卫、服务和生物钟，最后打印对账。它自己改过的身体代码不会被覆盖。运维脚本也会顺带更新自己。
- **换模型**：从列表里选（免费 DeepSeek / DeepSeek / Claude / GPT / 手动输入）。缺 Key 会让你输入，换完自动重启主脑，续接原会话。
- **密钥与飞书应用**：只显示哪些 Key 有、哪些没有，不显示内容；可以新增、更换、删除。换了飞书应用时，会自动清掉旧应用下的主人和联系人 id（open_id 按应用区分），之后私聊新机器人一句话就能重新登记主人。
- **停止**：搬到另一台机器前用。

每个菜单项也能直接带动作运行，比如 `bash vps-deploy.sh status`。可用的动作有 `deploy`、`status`、`model`、`keys`、`say`、`attach`、`logs`、`restart`、`upgrade`、`stop`。

改规矩、加功能、调配置这类事，直接在飞书里跟它说就行，不用经过脚本。

---

## 本机跑起来（Mac）

```sh
scripts/new-being.sh                 # 从种子播住处到 ./being（已有文件不覆盖）
being/body/bootstrap.sh              # venv、依赖、opencode、必读页、冒烟测试
being/body/bin/thursday up           # 装生物钟、拉起主脑
being/body/bin/thursday feishu       # 飞书守护进程（另开一个终端常驻）
tmux attach -t thursday              # 进去看；出来 Ctrl-b 再 d
being/body/bin/thursday down         # 整体停（换机器前必须先停）
```

`.env` 找的顺序：住处 `.env` → 上一级 `.env`（开发期密钥可放仓库根目录，不进 git）。

macOS 的 cron 默认读不了“桌面/文稿/下载”里的文件，`state/cron.log` 会出现 `Operation not permitted`，对账会报“生物钟装了但没在跑”。解决办法二选一：在“系统设置 → 隐私与安全性 → 完全磁盘访问权限”里加入 `/usr/sbin/cron`，或者把项目放到这些目录之外。VPS 上没有这个问题。

常用命令：`say` / `remind` / `search` / `recover` / `build` / `reconcile` / `check` / `inject` / `wake` / `daily` / `usage` / `brain` / `cron` / `systemd` / `up` / `down`。细节看 `thursday 命令 -h`。

---

## 目录

| 路径 | 说明 |
|---|---|
| `seed/being/` | 种子：身份分片、配置、身体代码 |
| `seed/being/body/` | 身体：`cli.py`、`brain.py`、`feishu.py`、`selfpage.py`、`search.py`、`bootstrap.sh` |
| `deploy/vps-deploy.sh` | VPS 运维脚本：部署、更新、换模型、密钥、状态、日志、重启、停止 |
| `scripts/to-vps.sh` | Mac 上用：把运维脚本传到 VPS 并打开（`--move` 搬家） |
| `deploy/guard/` | 宪法、opencode 守卫插件、root 巡检（部署时装到 `/etc/thursday`） |
| `scripts/new-being.sh` | 本机播种 |
| `scripts/sync-upstream.sh` | 对齐上游指南镜像 |
| `docs/` | [规划](docs/BEING_PRODUCT_PLAN.md)、[部署](docs/DEPLOY.md)、[搬家](docs/REVIVE.md)、上游镜像 |
| `assets/avatars/` | 头像 |
| `notes/` | 验证笔记、成本实测 |
| `being/` | 本机住处（gitignore，独立私有仓库） |

## 种子里故意没有的（上线后再长）

这些不是缺口清单，是**等痛点出现再让它自己补**的清单；做了要写回必读页并对账：

- 免费额度用尽 → 付费 API 自动切换；主线双引擎；分身（按任务开另一个 tmux）
- 醒来前小模型把关、私聊攒批、异地监控、邮件/日历
- 异地备份：口子已留——`config/being.json` 填 `backup_remote`，每日对齐后会 `git push`
