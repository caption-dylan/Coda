# Coda Local

由 Coda v0.1.4 的 main 分支派生的独立本地播放器。保留原项目许可证与第三方声明，使用独立应用标识 com.captiondylan.coda.local 和独立曲库，不修改原版数据。

## 功能
- 导入设备上的音频文件或文件夹，复制到应用本地曲库；按 SHA-256 去重。
- 读取本地音频标题、歌手、专辑、封面及同名 LRC 文件。
- 本地搜索、喜欢、播放/暂停、进度、上一首/下一首、随机及循环模式。
- macOS 音量控制；iOS/iPadOS 后台播放和系统媒体控制。
- 无账号、在线音源、远程歌词/图片、推荐、评论、下载、云同步、流媒体、自更新或第三方 SwiftPM 依赖。
- macOS 打包版本启用 App Sandbox，仅允许用户选择的文件读权限，不声明网络客户端或服务端权限。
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
