<p align="center"><img src="assets/icon/png/libertty-256.png" width="128" alt="Libertty"></p>

# Libertty

[English](README.md) | 简体中文

Libertty 是一款 macOS 原生终端，退出应用后 Shell 也会继续运行。你可以在一个分屏里编译，在另一个分屏里看代码改动。下次打开时，原来的会话、分屏和终端输出都还在。

会话由本机或 SSH 主机上的 `liberttyd` 托管。Mac 客户端用 Swift 和 AppKit 编写，用 Metal 渲染，终端转义序列由 Ghostty 的引擎解析。[libghostty-vt](https://github.com/ghostty-org/ghostty)

## 安装

在装有 macOS 14 或更高版本的 Apple 芯片 Mac 上，可以用 Homebrew 安装。

```sh
brew install --cask ziwangprincex/libertty/libertty
```

手动安装可以下载 DMG，把 Libertty 拖进「应用程序」。应用使用自签名证书。如果 macOS 拦截启动，先尝试打开一次，再到「系统设置 → 隐私与安全性」点「仍要打开」。[下载最新版本](https://github.com/ziwangprincex/Libertty/releases/latest)

Libertty 会检查更新。在它的 Shell 里可以直接运行 `libertty` 命令。通过 Homebrew 安装后，其他终端也可以用。

0.7.23 新增智能体收件箱、并行团队任务、可分享的项目工作区和自定义面板。[版本记录](docs/CHANGELOG.md#0723)

## 在项目里试用

在 Libertty 里进入一个含有 `README.md` 的 Git 仓库，把文件打开在 Shell 旁边，再看一眼两个分屏的布局。

```sh
libertty +open --split README.md
libertty +layout
```

回到原来的 Shell，用 `$LIBERTTY_SESSION` 指定它的位置，让 Git 在下方占 30% 的分屏里运行。

```sh
libertty +run --block "$LIBERTTY_SESSION" --split below --ratio 30 \
  --wait -- git status --short
```

`+run` 会打印新会话的 ID。加上 `--wait` 就能取得 Git 的退出码。`--` 后的参数会原样交给 Git。

### 在工作区里切换

- 按 `⌘⇧P` 查找操作。按 `⌘,` 打开设置，搜索名称或 `font-size` 之类的配置键，再按回车就能定位到对应设置。
- 用工作区整理标签页。每个分屏的标题栏都有拆分、浮动和缩放按钮。
- 在终端旁边打开带 Mermaid 图表的 Markdown、源文件、图片或 PDF。脚本可以用 `libertty +open --wait FILE` 等你编辑完再继续。

### 和编程助手一起工作

按 `⌘J` 跳到需要你处理的分屏。用 `libertty +diff --turn` 查看助手最近一轮的改动，在 Git 面板里可以逐块暂存。

选择「文件 → 在工作树中新建标签…」（`⌥⌘T`），给助手单独的分支和目录。用 `libertty +history` 可以找回以前的对话。

在命令面板中打开「智能体收件箱」，可以查看等待中的问题、回复助手、选择权限选项并查看团队任务报告。项目工作区支持用 JSON 保存和分享分屏布局。用 HTML 和 JavaScript 可以编写自己的面板。[工作台示例与接口](examples/workbench/README.md)

## 连接 SSH 主机

在「文件」菜单里选择连接主机，或在命令行指定已有的 SSH 目标。Libertty 沿用你的 SSH 配置，在主机上为当前用户安装守护进程。连接中断后，远程程序会继续运行。主机支持 Apple 芯片的 macOS，以及 x86_64 和 aarch64 架构的 Linux。

```sh
libertty +connect devbox
libertty +open --host devbox /tmp/build.log
libertty +cp devbox:/tmp/build.log ./build.log
```

把 `devbox` 换成你的主机，`/tmp/build.log` 换成主机上已有的文件。`+open --host` 在这台 Mac 上打开只读快照，`+cp` 通过 SFTP 双向复制文件。要访问远程服务，可以点远程分屏输出里的 localhost 链接，也可以在命令面板里选择转发端口。

如果想用浏览器查看 Mac 上的分屏，打开「网页访问」并配对设备。设置 `web-access-input = false` 可限制为只读。

## 命令行与自动化

用 `libertty +help` 查看命令。命令行、Lua 和 JavaScript 插件共用 27 个方法。调用之前，可以先查方法列表和参数的 JSON Schema。

```sh
libertty +api list
libertty +api describe capture
libertty +api call list --json
```

用下面两条命令检查本机已安装的助手指南和钩子，再预览安装时会修改哪些文件。

```sh
libertty +skill status --json
libertty +skill setup --dry-run
```

用 `libertty +events --for waiting --once` 等到程序需要输入时再继续。设为 `remote-control = false` 后，自动化 API 仅允许调用只读方法。程序还可以在终端输出里显示原生卡片。[终端卡片协议](docs/surface-protocol.md)

## 配置

按 `⌘,` 打开设置，或直接编辑 `~/.config/libertty/config`。配置文件采用 Ghostty 的语法，保存后生效。Shell 集成支持 zsh、bash 和 fish。

```sh
libertty +show-config --changes
libertty +validate-config
libertty +import-ghostty --dry-run
```

## 会话与自动化

- 退出 Mac 客户端后，可以用 `+tab rename`、`+tab select`、`+tab move` 和 `+zoom` 调整已保存的本机终端布局。重新打开时，原会话会按调整后的布局恢复。
- 两台 Mac 和 SSH 主机都升级到 0.7.22 后，同一工作区会同步终端标签的顺序、标题、新建和关闭，以及分屏的位置、比例、焦点和缩放。重连后读取主机的最新布局。窗口位置、侧栏和字号各自保留。分屏里有文档或工作区有停放的窗格时，暂停同步结构。
- JavaScript 插件可以用 `libertty.call("list").sessions` 读取本机会话。本机守护进程负责把窗口请求转给客户端。

### 在守护进程里运行 Lua

在运行 `liberttyd` 的机器上，把下面的代码保存到 `~/.config/libertty/init.lua`。如果设置了 `XDG_CONFIG_HOME`，文件路径为 `$XDG_CONFIG_HOME/libertty/init.lua`。

```lua
local count = 0
libertty.on("session-started", function(event) count = count + 1 end)
libertty.command("starts", function() return count end)
```

执行 `libertty +script reload`，新建一个终端标签，再用 `libertty +script run starts` 查看启动次数。下次成功重载或守护进程重启时，计数会清零。`+script list` 列出可用命令。三个命令都支持 `--host HOST`。

### 设置和检查器

较长的设置说明在名称下方换行。检查器按工作目录、Git 改动、端口和进程分组，只在可见的组之间留出间距。

[路线图](docs/roadmap.md) · [版本记录](docs/CHANGELOG.md)

## 构建与测试

构建 Mac 客户端需要 Swift 6 和 Zig 0.17.x。仓库里已经包含构建好的网页资源。在仓库根目录运行以下命令。

```sh
git submodule update --init vendor/ghostty
scripts/build-libghostty-vt.sh
scripts/bundle.sh
swift test
zsh tests/run.sh
```

生成的应用位于 `build/Libertty.app`。如果要和已安装的版本一起运行，请按开发指南给开发版指定独立的守护进程和数据目录。[开发与发布指南](docs/DEVELOPMENT.md) · [性能对比](bench/RESULTS.md) · [第三方声明](Resources/THIRD-PARTY-NOTICES.txt)
