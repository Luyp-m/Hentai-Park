# 项目技能来源

本地适配第 1 版，2026-12-17。仅下列三个目录改编自 Matt Pocock 的 [mattpocock/skills](https://github.com/mattpocock/skills/tree/61703f8f71d668e40369940cc95e0d758d02e67b)。[仓库声明版本](https://github.com/mattpocock/skills/blob/61703f8f71d668e40369940cc95e0d758d02e67b/package.json)为 `1.3.2`，取材以提交 `61703f8f71d668e40369940cc95e0d758d02e67b` 为准。[MIT 原文与版权声明](../../docs/licenses/mattpocock-skills.txt)随适配内容保留。其他项目技能保持原有来源。

| 上游目录（含 SKILL.md 与 agents/openai.yaml） | 项目入口 | 保留和调整 |
|---|---|---|
| [productivity/handoff](https://github.com/mattpocock/skills/tree/61703f8f71d668e40369940cc95e0d758d02e67b/skills/productivity/handoff) | [handoff](handoff/SKILL.md) | 保留手动调用、时间、复核与引用，默认在会话交接，按授权复用验收文档。 |
| [engineering/diagnosing-bugs](https://github.com/mattpocock/skills/tree/61703f8f71d668e40369940cc95e0d758d02e67b/skills/engineering/diagnosing-bugs) | [diagnosing-bugs](diagnosing-bugs/SKILL.md) | 保留最小复现、可证伪预测和回归，以真机操作清单替代 scripts/hitl-loop.template.sh，补充跨层取证。 |
| [engineering/code-review](https://github.com/mattpocock/skills/tree/61703f8f71d668e40369940cc95e0d758d02e67b/skills/engineering/code-review) | [code-review](code-review/SKILL.md) | 保留两个独立维度和工程规范优先，增加回归兼容审查、分级派发与证据复核，需求直接取自现有任务。 |

仅在用户要求更新时比较固定提交与候选提交，复核触发、权限、脚本和许可差异，选择性移植并验证后再更新来源及本地版本。不安装整包、不链接全局目录、不自动更新。
