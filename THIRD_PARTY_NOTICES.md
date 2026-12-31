# 第三方项目与致谢

从音频解码到字词定位，本项目依赖许多研究团队和开源维护者长期积累的成果。感谢他们公开模型、代码、转换工具和文档，让本地中文转写成为可能。

## 语音识别与发言人分离

| 项目与贡献者 | 在会议记录中的用途 |
| --- | --- |
| 阿里巴巴通义千问团队 · [Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR) | [Qwen3-ASR-1.7B](https://huggingface.co/Qwen/Qwen3-ASR-1.7B) 识别语音，[Qwen3-ForcedAligner-0.6B](https://huggingface.co/Qwen/Qwen3-ForcedAligner-0.6B) 对齐文字与音频时间 |
| Apple ML Research · [MLX](https://github.com/ml-explore/mlx) | 在 Apple Silicon 上执行模型推理 |
| moona3k 和贡献者 · [mlx-qwen3-asr](https://github.com/moona3k/mlx-qwen3-asr) | 通过 Session 与 ForcedAligner 将 Qwen 识别和对齐接入本机 Python 引擎 |
| k2-fsa 社区 · [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) | 运行离线发言人分离流程，并提供下列模型的 ONNX 发布文件 |
| pyannote 团队 · [segmentation-3.0](https://huggingface.co/pyannote/segmentation-3.0) | 找出语音活动和发言区间，使用 [sherpa-onnx 转换版本](https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-segmentation-models) |
| [3D-Speaker](https://github.com/modelscope/3D-Speaker) 团队 · ERes2Net | 提取说话人特征以聚类，使用 [sherpa-onnx 发布的中文 16 kHz 模型](https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-recongition-models) |

研究引用请采用 [Qwen3-ASR 官方文献条目](https://github.com/QwenLM/Qwen3-ASR#citation)、[pyannote 模型卡](https://huggingface.co/pyannote/segmentation-3.0) 和 [3D-Speaker 项目文献](https://github.com/modelscope/3D-Speaker) 中对应的论文与作者信息。

## 音频、桌面与运行环境

- [FFmpeg](https://ffmpeg.org/) 与 [imageio-ffmpeg](https://github.com/imageio/imageio-ffmpeg) 负责音频解码与转换。[SoundFile](https://github.com/bastibe/python-soundfile)、[libsndfile](https://libsndfile.github.io/libsndfile/) 和 [NumPy](https://numpy.org/) 支持音频读写及数值处理。
- Apple 的 [SwiftUI](https://developer.apple.com/documentation/swiftui)、[AppKit](https://developer.apple.com/documentation/appkit)、[AVFoundation](https://developer.apple.com/av-foundation/) 和 [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit) 支持原生界面、播放与录音。
- [Python](https://www.python.org/) 与 Astral 的 [uv](https://github.com/astral-sh/uv) 提供独立运行环境。[ModelScope](https://modelscope.cn/) 和 [Hugging Face](https://huggingface.co/) 提供模型下载渠道。
- [FastAPI](https://github.com/fastapi/fastapi)、[Uvicorn](https://www.uvicorn.org/)、[Pydantic](https://docs.pydantic.dev/)、[HTTPX](https://www.python-httpx.org/)、[jsonschema](https://github.com/python-jsonschema/jsonschema) 和 [MCP Python SDK](https://github.com/modelcontextprotocol/python-sdk) 支持本机服务、请求校验与工具调用。

## 可选的纪要服务

感谢 [LM Studio](https://lmstudio.ai/)、[Ollama](https://ollama.com/)、[Kapitsa](https://github.com/nace-ai/kapitsa) 和 [llama.cpp](https://github.com/ggml-org/llama.cpp) 等项目提供本地模型服务或兼容接口。在线选项包括 [DeepSeek](https://platform.deepseek.com/)、[阿里云百炼](https://bailian.console.aliyun.com/) 和 [MiniMax](https://platform.minimaxi.com/)。这些工具和服务由用户自行选择，名称仅用于说明兼容性。仓库不含上述服务的客户端安装包、账号、密钥或纪要模型。

## 版本与许可范围

[依赖版本](Engine/requirements-lock.txt)列出 Python 包及其固定版本。[环境清单](Engine/environment-manifest.json)记录模型、uv 下载地址与 SHA-256 校验值。[模型清单](Engine/model-manifest.json)记录本地模型文件。实际调用见 [worker.py](Engine/worker.py) 和 [lm_summary.py](Engine/lm_summary.py)。

本项目的许可仅覆盖作者有权授权的内容。第三方代码、模型、系统框架与外部服务保留各自的许可、访问条件和商标权利。此仓库不附带模型权重或 FFmpeg 可执行文件。若另行制作含运行环境的离线包，请逐项核对实际分发版本的许可与通知文件，特别是 [FFmpeg 构建选项](https://ffmpeg.org/legal.html) 和各模型卡的适用条款。

## DMG 安装自检语音

3.1.9 的 DMG 使用 [eSpeak NG](https://github.com/espeak-ng/espeak-ng) 1.52 合成项目自写的普通话测试短句，替换本机源码构建时由系统语音生成的样本。安装包仅包含生成的 WAV，不含 eSpeak NG 工具或语音库。
