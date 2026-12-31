# 会议记录 · MeetingNotes for Mac

**在 Mac 上录音、本地转写，点一下逐字稿就能回听原话。**

macOS 26+　·　Apple Silicon　·　中文界面　·　源码版 3.1.7　·　[MIT](LICENSE)

[构建与安装](#构建与安装)　/　[图文使用指南](USAGE.md)　/　[数据与隐私](#数据与隐私)　/　[第三方致谢](THIRD_PARTY_NOTICES.md)　/　[更新记录](CHANGELOG.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/transcript-dark.png">
  <img alt="三栏主界面，左侧按文件夹归档，中间选择录音，右侧按发言人和时间回听逐字稿" src="docs/images/transcript.png" width="100%">
</picture>

*截图来自 3.1.7 的原生 SwiftUI 界面，使用虚构的会议、姓名和示例纪要。可查看[浅色](docs/images/transcript.png)或[深色](docs/images/transcript-dark.png)大图。*

## 周五到底交什么？从纪要回到原话

**“周五交的是初稿，还是印好的成品？”** 在「转写」里搜“周五”，这场会议只剩两段相关发言。点开 01:20 的回答，听到的是“周五只交初稿，下周一再送印”。把这两个时间分开写进纪要，交付安排就清楚了。

| 搜索原话 | 核对纪要 |
| --- | --- |
| [![搜索周五，显示提问和回答](docs/images/search.png)](docs/images/search.png) | [![工作会议纪要中的内容总结、议题和明确决定](docs/images/minutes.png)](docs/images/minutes.png) |
| 单击发言人筛选，双击修改姓名。 | 核实决定、负责人和期限，再导出 Markdown。 |

## 功能亮点

- **同一场会议，两路声音。** 现场只录麦克风。在线会议分别采集麦克风和系统声音，便于区分自己与远端的发言。
- **转写在本机完成。** 环境准备好后，录音转文字、发言人区分和时间对齐都在 Mac 上进行。只做转写无需购买在线模型服务。
- **从整场录音定位到一个词。** 有词级时间戳时，单击词语即可定位。旧稿只有段落时间时，从该段开头回听。听错的片段可以单独重新识别。
- **按用途整理内容。** 工作会议提取决定和待办，学习笔记整理知识要点，访谈保留观点与对话。纪要可选本地或在线模型。
- **原声和成稿都能找回。** 按文件夹和标签归档，跨录音搜索标题、逐字稿和纪要。支持导出 Markdown、TXT、SRT 与 JSON。

[从第一段录音开始，跟着截图操作 →](USAGE.md)

## 构建与安装

需要 Apple Silicon Mac、macOS 26 或更高版本，以及带 macOS 26 或更高版本 SDK 的 Xcode 工具链。先在系统中确保普通话语音 Tingting 可用。下载源码并解压，在含有 `build.sh` 的文件夹打开终端运行以下命令。

```sh
./build.sh
open ".build/会议记录.app"
```

脚本编译原生界面、打包 Python 引擎，在本机合成短句供安装自检，最后做本机临时签名。仅运行 `swift build` 会缺少 App 资源。当前提供源码构建方式，未提供经 Apple 公证的安装包。

## 第一次使用

1. 选择一个空文件夹作为资料库。默认位置为 `~/Documents/MeetingNotes Mac`。不同安装版本请使用独立资料库。
2. 进入「设置 → 转写环境」，点击「检查环境」，再点「配置 / 修复环境」。首次需要联网下载独立 Python、依赖和约 6.6 GB 模型文件。建议至少预留 10 GB，另留录音和纪要模型所需空间。
3. 环境就绪后，先导入一小段有权使用的录音，核对逐字稿和时间定位。现场录音需麦克风权限，在线会议模式还需系统音频录制权限。
4. 需要 AI 纪要时，打开「设置 → AI 纪要」。使用本地服务时，先在 LM Studio、Ollama、Kapitsa 等工具中准备文本模型，再检测并选择模型。也可配置本机兼容接口。只做转写与回听时无需配置纪要模型。

发言人编号仅表示模型分组。多人抢话、噪声及专有名词都可能造成误判。对外分享前请回听核实姓名、数字、决定与期限。

## 数据与隐私

- 请先征得参与者同意。录音、逐字稿和纪要保存在所选资料库。使用同步文件夹时，文件可能由同步服务上传。备份时请保留隐藏目录 `.会议数据`。
- 转写在本机完成。环境安装、修复及网络检查会访问下载源。独立运行环境位于 `~/.local/share/meetingnotes-mac`。
- 选择在线纪要时，应用会把逐字稿等文本和提示词发送给所选服务，可能产生费用。支持 DeepSeek、阿里云百炼、MiniMax 和自定义 HTTPS 接口。处理敏感内容时请核对资料夹策略，并确认本机模型服务没有向外转发请求。
- 提交问题时请用虚构内容复现，移除 API Key、录音、逐字稿、姓名及路径。

## 参与开发

原生界面和录音逻辑在 [Sources/MeetingNotes](Sources/MeetingNotes)，转写、归档和纪要引擎在 [Engine](Engine)。运行 `./tests/run.sh` 检查时间轴定位与降级逻辑。修改依赖时请同步核对[版本锁定文件](Engine/requirements-lock.txt)和[下载清单](Engine/environment-manifest.json)。

感谢 [Qwen 团队](https://github.com/QwenLM/Qwen3-ASR)、[MLX 社区](https://github.com/ml-explore/mlx)、[mlx-qwen3-asr](https://github.com/moona3k/mlx-qwen3-asr) 和 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 等项目的贡献者。各组件承担的工作、模型来源和引用方式见[第三方项目与致谢](THIRD_PARTY_NOTICES.md)。

## 许可证

本项目原创代码采用 [MIT 许可证](LICENSE)。第三方依赖、模型与外部服务适用各自的许可和使用条款，详见[第三方项目与致谢](THIRD_PARTY_NOTICES.md)。
