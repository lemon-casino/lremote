# ZRemoteX

**中文** | [English](README.en.md)

ZRemoteX 是 LCode 桌面的移动远控客户端，支持 Android、iOS 和 HarmonyOS NEXT。手机扫码配对后，可以在 App 内操作 LCode 的 Web 工作区。

## 配对

1. 在电脑端 LCode 打开「远程控制」，开始等待连接。
2. 在 ZRemoteX 扫描桌面二维码，或粘贴桌面生成的 HTTPS 配对链接。
3. 在电脑端允许该设备。手机完成配对后即可进入工作区。以后从设备列表打开已授权的会话。

托管和自建 Worker 使用相同的配对流程。桌面生成的配对码过期或授权撤销后，再从 LCode 获取新链接。同一房间的新链接会更新已有设备。之前使用 ZCode 的设备需要从 LCode 桌面重新添加。

## 功能

- 管理和切换多台设备的会话，重新加载工作区，配置应用启动时的会话恢复方式。
- 通过 LCode Web 工作区访问当前窗口已有的项目、会话和审批。
- 配置语言、外观和生物识别门禁，管理本机设备及其保存的配对信息。
- App 也可通过 `zrsong://import?url=` 接收经过 URL 编码的 LCode 配对链接。

LCode Worker 负责配对和连接转发。设备身份、凭据和会话的职责见 [LCode 远控子系统](docs/架构设计/子系统-LCode远控.md)。

## 下载与构建

各平台的发行产物见 [GitHub Releases](https://github.com/SongRenShuo/zremote/releases)。旧版发行包连接 ZCode。选择发行说明中明确支持 LCode 的版本。

从源码构建需要 Flutter 3.38 或更新版本。Android 发行流程使用 JDK 17，Windows 本机的 Gradle 配置见 [本机环境清单](docs/规范/本机环境清单-规范.md)。iOS 需要 macOS 和 Xcode。HarmonyOS NEXT 使用 Flutter-OH 与对应 OpenHarmony SDK，HAP 安装按设备的签名要求处理。

```bash
flutter pub get
flutter build apk --release
flutter build ios --release --no-codesign
flutter build hap --release --no-codesign
```

## 来源与许可

ZRemoteX 基于 [pjpv/zremote](https://github.com/pjpv/zremote) 开发，沿用原项目的 MIT 许可。源码与许可证保留上游署名。 [LICENSE](LICENSE)
