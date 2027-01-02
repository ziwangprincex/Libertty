# Libertty 工作台

用包含工作台功能的 Libertty 打开一个本地终端，在仓库根目录运行。下面的示例只调用本地命令。

```sh
libertty +block install examples/workbench/session-list
libertty +block open session-list --split
libertty +workspace check examples/workbench/workspace.json
libertty +workspace open examples/workbench/workspace.json
libertty +team run examples/workbench/team.json
```

## 工作区

把 [workspace.json](workspace.json) 复制到项目根目录。按 `⌘⇧P` 搜索「打开项目工作区」并选择这个文件。示例会打开收件箱、两个终端、Git 和看板。命令面板的「保存项目工作区」或 `libertty +workspace save my-workspace.json` 可以导出当前本地工作区。CLI 保存到新文件。

每个标签的 `root` 可以是以下内容。

- 终端使用 `{"cwd":"."}`。加上 `"command":["codex"]` 可在打开时直接启动程序。命令按参数数组传递，需要管道时显式使用 `["sh","-c","…"]`。
- 面板使用 `{"block":"inbox"}`。可选 git、board、tasks、plugins、profiler、screen 和已安装的自定义面板。文件使用 `{"file":"README.md"}`，网页使用 `{"url":"http://localhost:3000"}`。
- 分屏使用 `axis`（h 左右、v 上下）、`ratio`（第一个分屏的比例，0.1 至 0.9）和两个 `children`。可以嵌套。工作区和每个含分屏的标签至少要有一个终端。单个文档可以独占一个标签。

文件和目录以模板所在目录为基准。导出时，项目外的终端目录映射到模板目录，先将浮动或停放的面板放回分屏。导出保留模板显式指定的启动命令、网页地址和标题，分享前检查这些内容。普通终端重新打开为新 Shell。CLI 的 open 直接执行模板中的命令，check 只校验并列出命令。

## 团队与审查

从命令面板选择「运行智能体团队」打开 [team.json](team.json)。示例并行运行两个任务，然后汇总输出。选「智能体收件箱」的 Team runs 查看最近 20 次运行。Agents 页显示已打开窗口中上报状态的助手，支持直接回复和选择当前编号菜单。提示变化时先刷新，认证和无法识别的权限提示用 Open pane 处理。

换成实际助手时，把计划放在 Git 仓库根目录，使用任务完成后会退出的命令。例如在项目中安装并配置好 Codex 后可以用下面的计划。

```json
{
  "parallelism": 2,
  "tasks": [
    {"id":"fix","worktree":true,"command":["codex","exec","Fix the failing tests. Leave edits uncommitted."]},
    {"id":"audit","command":["git","status","--short"]},
    {"id":"review","reviewOf":"fix","needs":["audit"],"command":["codex","review","--uncommitted"]}
  ]
}
```

`worktree: true` 从 HEAD 创建独立分支，运行后保留供人工检查。其余普通任务共享计划目录。`reviewOf` 等目标退出成功后进入同一工作目录。`needs` 指定额外依赖。任务退出码为零即执行成功，审查意见看报告。失败时跳过下游。用 `+team check FILE.json` 校验依赖图。

`+team run` 在标准错误输出会话 ID 和报告目录，标准输出返回 JSON。运行中可以用 `libertty +attach ID` 打开工作终端。每个任务能读取 `LIBERTTY_TEAM_TASK`、`LIBERTTY_TEAM_NEEDS`、`LIBERTTY_TEAM_REVIEW`、`LIBERTTY_TEAM_PARENT`（存在上级会话时）和 `LIBERTTY_TEAM_DIR`。报告目录保存 results.json 和各任务最后 64 KiB 的终端输出 `<id>.txt`。

## 自定义 Block

参考 [manifest.json](session-list/manifest.json)、[index.html](session-list/index.html) 和 [main.js](session-list/main.js)。安装来源可以是本地文件夹或 `github:OWNER/REPO`，后者要求仓库根目录就是面板包。安装会将文件复制到 `~/.config/libertty/blocks/<id>`。同名安装会报错。编辑安装目录后重新打开面板即可。可以用 `+block types` 查看列表。

- id 用小写字母开头，可含数字和短横线。title 显示在命令面板。permissions 逐个声明允许调用的自动化方法。用 `libertty +api list` 和 `+api describe METHOD` 查看方法和参数。打开面板时会运行其 JavaScript 并授予已声明的方法权限。关闭 remote-control 时禁用写操作。
- WebKit 注入 `block.call(method, params)`，返回 Promise。页面可使用主题变量 `--bg`、`--t1`、`--accent` 和 DOM 辅助函数 `block.h`。
- `block.call('state.save', object)` 和 `block.call('state.load')` 读写按 ID 隔离的 JSON 对象。`block.call('publish', object)` 向其他已打开的自定义面板广播。单条消息或状态最多 1 MiB。
- `block.on('message', ({from, data}) => …)` 接收广播。还可以监听 commandFinished 和 suspend。
