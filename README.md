# Thursday

个人事务代理 being 的开发工作区。

名字取自 2026-12-10（星期四）：「我叫 Thursday，因为我是在一个星期四被起名的。」

## 从这里开始

1. 用 Cursor 打开本目录：`/Users/liwei/Desktop/Project/Thursday`
2. 读主文档：[docs/BEING_PRODUCT_PLAN.md](docs/BEING_PRODUCT_PLAN.md)
3. 上传机器人头像：`assets/avatars/thursday_icon.jpg`
4. 按文档 **第 11.8 节** 做下一动作（API Key → 企微机器人 → VPS 回声）

## 目录

| 路径 | 说明 |
|------|------|
| `docs/BEING_PRODUCT_PLAN.md` | 产品规划与个人开发版实施计划（唯一主文档） |
| `docs/upstream/` | 远端原文镜像（`cloud.infero.net/pages`）；版本见各目录 `SYNC.json` |
| `scripts/sync-upstream.sh` | 重新拉取上游并更新 `SYNC.json` |
| `assets/avatars/` | 头像；正式用 `thursday_icon.jpg` |
| `notes/` | 验证笔记、成本实测、卡点清单 |
| `being/` | 运行时工作目录（待建） |
| `src/` | 适配器与脚本（待建） |

## 当前阶段

**阶段 0：个人开发版** — 在一台 VPS 上把自己的 Thursday 跑通，验证渠道、记忆、唤醒、备份与成本。不做多租户 App。

原文参考（远端）：[养一个 being：搭建指南](https://cloud.infero.net/pages/bg-a4796aec3f/)  
本地镜像：[`docs/upstream/bg-a4796aec3f/`](docs/upstream/bg-a4796aec3f/)（版本记录见同目录 `SYNC.json`；对齐用 `./scripts/sync-upstream.sh`）
