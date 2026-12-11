# Thursday

一个个人助理 being：有记忆、会自己跟进事务，身份在住处目录里，不是底下的模型。

按《养一个 being：搭建指南》实现。设计与实施见 [docs/BEING_PRODUCT_PLAN.md](docs/BEING_PRODUCT_PLAN.md)；部署与运维见 [docs/DEPLOY.md](docs/DEPLOY.md)；搬家见 [docs/REVIVE.md](docs/REVIVE.md)。

**阶段 0 可上线。** 种子形态：单引擎 + 必读页 + memory + 飞书 + 生物钟。双引擎、分身、异地备份等故意不预装，撞到痛点再长。

## 快速上线

```sh
# 1. 推送本仓库到 GitHub
# 2. 搬家到 VPS（会先停掉本机 Thursday；同一飞书应用只能一个长连接）
scripts/to-vps.sh root@你的VPS --move

# 全新部署（不搬本机住处）：
scripts/to-vps.sh root@你的VPS
```

之后一切运维都打开同一个菜单：

```sh
scripts/to-vps.sh root@你的VPS
```

菜单里可以：部署 / 更新、状态与对账、换模型、配密钥、跟它说话、看主脑、看日志、重启、升级身体、停止。细节在 [docs/DEPLOY.md](docs/DEPLOY.md)。

正式用建议配付费模型 Key（免费通道有日限额）。全新部署后在飞书私聊机器人一句话，第一个私聊的人会被登记为主人。

## 本机开发

```sh
scripts/new-being.sh            # 从种子播 ./being（已有文件不覆盖）
being/body/bootstrap.sh         # venv、依赖、opencode、冒烟测试
being/body/bin/thursday up      # 生物钟 + 主脑
being/body/bin/thursday feishu  # 飞书守护进程（另开终端）
```

`.env` 顺序：住处 `.env` → 上一级 `.env`。macOS 上若 cron 报 `Operation not permitted`，给 `/usr/sbin/cron` 开完全磁盘访问权限，或把项目移出桌面。

## 目录

| 路径 | 说明 |
|---|---|
| `seed/being/` | 种子：分片、配置、身体代码 |
| `deploy/vps-deploy.sh` | VPS 运维菜单 |
| `deploy/guard/` | 宪法与守卫（部署时装到 `/etc/thursday`） |
| `scripts/to-vps.sh` | Mac → VPS（`--move` 搬家） |
| `scripts/new-being.sh` | 本机播种 |
| `docs/` | 规划、部署、搬家、上游指南镜像 |
| `being/` | 本机住处（gitignore，独立私有仓库） |
