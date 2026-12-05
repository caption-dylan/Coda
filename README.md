# Coda Local

由 Coda v0.1.4 的 main 分支派生的独立本地播放器。保留原项目许可证与第三方声明，使用独立应用标识 com.captiondylan.coda.local 和独立曲库，不修改原版数据。

## 功能
- 导入设备上的音频文件或文件夹，复制到应用本地曲库；按 SHA-256 去重。
- 读取本地音频标题、歌手、专辑、封面及同名 LRC 文件。
- 本地搜索、喜欢、播放/暂停、进度、上一首/下一首、随机及循环模式。
- macOS 音量控制；iOS/iPadOS 后台播放和系统媒体控制。
- 无账号、在线流媒体播放、远程歌词/图片、推荐、评论、云同步、自更新或第三方 SwiftPM 依赖。独立音乐下载页允许用户主动搜索并下载获许可的音频。
- macOS 打包版本启用 App Sandbox，仅允许用户选择的文件读权限，仅为独立下载模块声明出站网络客户端权限，不声明服务端权限。
- 导入器拒绝非 file URL、符号链接、明确标记为云端的文件及非本地卷。系统文件提供商可能在文件选择阶段自行访问网络，建议选择“我的 iPhone/iPad”或本地磁盘。应用只播放导入后的本地副本。
- 音频格式取决于系统 AVAudioPlayer 解码能力。原版 AutoMix、在线相关 CarPlay 和高级播放界面不包含在本分支；不承诺与原版所有播放格式及功能等同。

## 构建
要求 macOS 15+、Swift 6.1+；iOS/iPadOS 16+。
```sh
git switch local-only
bash Scripts/verify-local-only.sh
swift build
swift test
bash Scripts/build-app.sh release
open ".build/app/Coda Local.app"
```

iOS: 打开 ios/CodaIOS.xcodeproj，选择 CodaIOS scheme 和开发团队后构建。
本地曲库不自动迁移旧版下载；可以显式导入可读取的本地音乐文件。

## 音乐搜索与下载

参考 [musicdl](https://github.com/CharlesPikachu/musicdl) 的音源与搜索/下载分离设计（上游 e204b2e2）。musicdl 使用 PolyForm Noncommercial 1.0.0，README 限制未经许可的打包分发，因此本项目不复制或打包其 Python 实现；使用 Swift 原生官方 API 独立实现以下两个来源，并不等同于 musicdl 的完整音源列表。

- Wikimedia Commons：无需密钥，筛选明确开放许可/公有领域且系统可解码的文件格式。Commons 常见 Ogg 格式目前不支持。
- Jamendo：需要自己的 API Client ID（https://developer.jamendo.com/），严格检查 `audiodownload_allowed`，可选 MP3 / FLAC。请遵守 API 使用条款及具体曲目许可，包括非商业限制。
- 搜索、下载由用户主动触发；下载上限 150 MiB，支持进度和取消。仅 HTTPS 允许列表来源，限制重定向。先存临时文件，再用本地解码及 SHA-256 去重流程导入。保留来源、作者、许可和出处；曲库右键可查看。
- 不内置付费内容获取或 DRM 处理。不传输本地曲库。

### musicdl 多音源搜索（可选独立服务）

新增独立 Python 元数据桥接服务，连接用户自行安装并有权使用的 musicdl。参考版本 2.14.2，启动后读取 MusicClientBuilder.REGISTERED_MODULES 的实际注册表。支持全选、常用华语、单选、多选、搜索结果来源和格式显示。默认五个华语音源。注册表覆盖不意味着每个上游接口都可用。

在有独立 Python 环境且已按上游许可证取得并安装 musicdl 的 Mac 或服务器上：
```sh
python3 Tools/musicdl-bridge/bridge.py
```
启动时先检查当前 Python 解释器、musicdl 导入和注册表，只有自检通过才监听端口。终端显示本机地址和随机访问令牌。Mac 的音乐下载页面点击 musicdl 多音源，填写这两个值，连接后选择平台并搜索。令牌仅保存在该页面内存中。服务仅监听 127.0.0.1，不开放公网监听；iOS/iPadOS 必须使用自己管理、可信的 HTTPS 反向代理地址访问服务（不关闭 ATS）。请勿公开服务或令牌。客户端取消请求不保证上游工作立即终止；每个音源独立工作进程最多运行 40 秒；每批最多并行 5 个音源，单次服务请求总预算 200 秒。

桥接调用 musicdl 注册表、搜索和授权下载接口。Wikimedia Commons / Jamendo 的搜索结果提供下载按钮；服务按曲目 ID 重新查询官方 API 核验许可，严格 HTTPS 获取有授权的原始文件（最多 150 MiB），再调用 MusicClient.download() 保存文件，回传客户端并导入本地曲库。上游 HTTP 实现可能关闭 TLS 验证重试，因此不直接使用其网络传输，传入已验证下载的字节。Jamendo 需自己的 Client ID，支持 MP3/FLAC。其他音源仅搜索，合法取得的文件仍可本地导入。原有原生下载页面保留。未复制或集成 DRM、付费限制绕过或第三方签名服务。musicdl 依赖由使用者单独安装，不随应用分发。

#### 连接返回 502 的排查

停止旧服务后，使用与安装 musicdl 相同的解释器执行：
```sh
python3 -m pip show musicdl
python3 -m pip check
python3 Tools/musicdl-bridge/bridge.py --check
python3 Tools/musicdl-bridge/bridge.py
```
如果自检失败，终端会显示 Python 路径、实际异常（包括缺少的模块）及退出状态。若使用虚拟环境，请将上述 python3 全部替换为该环境的解释器。服务端不再在连接时重新加载注册表，也不再将标准输出当作 JSON。HTTP 502 仅向客户端返回简短诊断，完整异常仅在服务终端输出。请勿发送访问令牌或其他敏感日志。

#### 搜索无结果或长时间等待

服务终端实时显示 HTTP 请求、每个音源的启动、每 5 秒运行心跳、完成数量、超时及搜索汇总。客户端每 5 个音源分批查询，保留已返回结果，并显示异常音源。上游内部吞掉异常时仍可能显示 0 条；这不代表歌曲不存在。先只选择一个常用音源进行排查，不需要重复安装 musicdl。

#### 下载按钮说明

搜索结果始终显示下载入口。尚不支持授权下载的音源、缺少曲目 ID、未填写 Jamendo Client ID 或服务端未声明下载能力时，按钮禁用并显示具体原因。连接时读取服务的 downloadSources 字段；旧服务需要更新重启。可通过“仅显示可申请下载”筛选结果，实际下载时仍由服务核验许可。
