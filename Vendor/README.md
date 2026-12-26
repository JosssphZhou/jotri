# 本地语音依赖

首次从 Git 获取项目后，在 Mac 上进入包含 `DayPage.xcodeproj` 的目录，先运行下面的命令，再生成工程或编译。需要 Python 3.9 或更高版本，脚本调用系统自带的 `curl` 和 `ditto`。

```sh
python3 Scripts/fetch-dependencies.py
```

首次下载约 258 MB。脚本只下载缺失项，先校验长度和 SHA-256，再解压框架并校验目录。已通过校验的文件会保留。版本、下载地址和校验值见 [provenance.json](provenance.json)，许可证位于 `Resources/LICENSE-*.txt`。

| 依赖 | 项目内位置 | 用途 |
| --- | --- | --- |
| whisper.cpp b5907 | `Vendor/whisper.xcframework` | 端侧推理 |
| Whisper small 多语言版，q5_1 | `Resources/ggml-small-q5_1.bin` | 语音转文字 |
| Silero VAD 6.2.0 | `Resources/ggml-silero-v6.2.0.bin` | 检测人声片段 |

已有完整项目时，可离线只读校验。

```sh
python3 Scripts/fetch-dependencies.py --check
```

缺失或校验失败时，命令会列出路径并返回非零状态。脚本会保留已有文件。如需重新下载，请将异常项移到项目外备份，再运行第一条命令。框架校验覆盖相对路径、文件内容、可执行权限和符号链接目标。
