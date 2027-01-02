# CineIsle 项目协作

使用中文沟通。所有网页浏览使用 gstack /browse，禁止使用 mcp__claude-in-chrome__* 工具。

## 分工

主 Agent 负责需求拆解、架构决策、根工作区、应用工程初始化、依赖、CI 和集成验收。小任务直接处理。仅在用户明确要求委派时按需启用以下角色，避免多个 Agent 同时修改相同文件。

| Agent | 职责 | 范围或工作方式 |
| --- | --- | --- |
| source_protocol | 片源协议与 SDK | 维护 packages/core、sdk/ 和 docs/source-api.md |
| plugin_engine | 插件运行与安全 | 维护 packages/plugin_engine 和 plugins/ |
| playback | 播放内核与平台适配 | 维护 packages/player 和 apps/player 下各平台原生目录 |
| flutter_app | Flutter 界面与业务 | 维护 apps/player/lib、apps/player/test、packages/ui 和 packages/database |
| qa_review | 独立测试与审查 | 默认只读审查 |

## 开发约定

- 先确认 docs/source-api.md 的接口约定。跨模块变更同步更新协议、实现、示例和测试。
- 插件只提供内容和播放信息，播放会话由宿主管理。业务层不得依赖具体网站。
- 插件视为不可信输入。禁止记录 Cookie、授权头或带令牌的完整 URL。只使用授权内容和测试数据。
- 变更后运行相关格式、静态检查与测试。环境缺失时明确列出未验证项，禁止将未运行的测试标为通过。
- 涉及播放或平台代码时分别记录 Windows、macOS、Android、iOS 验证状态。

## 播放速度优先

用户明确要求播放速度优先。设计、选型、插件、播放器和 UI 的取舍均优先减少点击到首帧的时间，同时控制拖动恢复时间、播放失败和卡顿。播放任务优先于海报、推荐和其他源搜索。可用分集入口不应等待额外详情请求。禁止把页面加载、API 延迟或出现播放控件当成首帧。播放插件必须返回真实媒体地址或明确错误，禁止用网页跳转作为播放成功。基准条件、验收目标和真实片源实测边界见 docs/source-api.md 第 4 节，未验证的直放能力不得宣称支持。

片源和线路速度由宿主基于真实播放统计。样本不足时完全隐藏速度标签，不显示提示、分数、图标或占位。规则见 docs/development-plan.md。

## Git 分支约束

- `dev/master` 是主开发分支。新功能在 `feature/*` 分支上开发，修复 bug 统一使用固定分支 `feature/test`，完成后通过 GitHub Pull Request 合入 `dev/master`。
- `dev/master` 和 `master` 均通过 PR 更新，合并前必须通过静态分析、类型检查、测试和构建。开发 PR 默认需要一次审批，推送新提交后重新审批。管理员仅可在 PR 内豁免审批，不能跳过必需检查。
- 开发 PR 建议使用 Merge commit 保留原提交。合并后仅清理本次合入的 `feature/*`，本地和远端的 `feature/test` 必须保留。删除前分别确认待删分支的最新提交已包含在远端 `dev/master` 中。
- `.github/workflows/branch-hygiene.yml` 只处理本仓库的远端分支。分支已前进、原提交因 Squash 或 Rebase 未被保留时，保留分支供人工核对。
- 发布 PR 必须来自本仓库的 `dev/master`，检查通过后使用 Squash and merge 合入 `master`，每次发布只新增一条提交。

## 版本和更新记录

- 版本号为 `X.Y.Z`。主版本 `X`、次版本 `Y` 只能在 `master` 发布。每次合入 `master` 至少提升次版本并将补丁号归零，默认自动创建下一个次版本标签。升主版本时显式指定新的 `X.0.0`。
- 补丁版本 `Z` 只在 `dev/master` 按需发布，必须沿用当前 `master` 稳定版本的前两段并提高第三段。开发合并不强制打标签。预发布后缀不能改变分支归属。
- README 仅介绍映屿、使用场景和下载入口。开发与发布流程写入 CONTRIBUTING.md。CHANGELOG.md 和应用更新记录每版用一到三条短句说明用户可感知的变化，不附构建、签名或提交明细。

## Git 提交信息约束

- 提交信息遵循 Conventional Commits 规范，格式为 `<type>: <subject>`。
- `type` 仅使用 `feat`、`fix`、`docs`、`style`、`refactor`、`perf`、`test`、`chore`。
- `subject` 使用中文，50 字以内，不加句号。
- 自动合并 PR（squash merge、merge、rebase）的提交信息按 `chore:` 处理，同样使用中文 50 字以内主题，不加句号。
