# Coda Local 开发约定

- 本分支只支持本地文件播放；禁止加入 HTTP、网络音源、网络下载、在线账号、云同步、网络更新或外部包依赖。
- 本地库只读用户原始文件，管理操作只修改应用自己的副本。
- 保持独立应用标识 com.captiondylan.coda.local，不覆盖原版 Coda 或其开发版。
- 修改后运行 Scripts/verify-local-only.sh、swift build、swift test，并检查 iOS 模拟器构建。未执行的验证必须说明。
- 不自动启动真机测试或覆盖用户设备上的应用；部署需要使用独立标识。
