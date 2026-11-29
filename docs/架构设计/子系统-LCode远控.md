# 子系统-LCode远控

LLink 嵌入远控 Worker 提供的 Web 工作区。Flutter 管理设备列表、本机访问和 WebView 生命周期。LCode 桌面、Web 工作区和 Worker 按各自的协议处理授权、连接与会话。

## 配对与设备身份

- 扫码、粘贴和系统深链接收桌面生成的 `https://<worker>/p/<roomId>#c=<capability>`，同样适用于托管和自建 Worker。导入时将路径规范化为 `/p/<roomId>`，房间 ID 由 8 至 64 个 ASCII 字母、数字、下划线或短横线组成。内层邀请仅接受 HTTPS，URL 不得带用户信息或查询参数。三个入口共用解析器，也支持 `zrsong://import?url=` 包装。扫码只识别 QR，同一帧含多个二维码时采用第一条有效邀请。
- 设备身份由规范化 HTTPS origin 和房间 ID 共同确定，包括自建服务端口。各条导入路径按该身份去重。再次导入同一房间的新链接时更新待配对凭据，继续使用该设备已有的显示名称和设置。
- 设备记录存入本机安全存储。稳定房间地址和待配对 capability 使用各自的字段。Web 页完成授权并持久保存同房间设备凭据后，App 清理本次待配对 capability。已配对会话用不带 fragment 的稳定地址打开。
- 保存过旧版 ZCode 链接的用户从 LCode 桌面生成新的二维码或链接，再添加设备。

## 授权与会话

- LCode Web 工作区负责向同源 Worker 发起配对和数据连接，桌面用户逐设备裁决。Worker 管理房间和桥接。已授权的 Web 工作区使用现有窗口 Host 的可恢复会话链路，任务、审批和工作区状态由 LCode 自己提供。
- 同源不同房间可以在 App 中各自打开。WebView 在文档开始时按当前房间和本机设备记录隔离远控页的设备凭据存储。隔离逻辑仅在已导入的 origin 及房间路径的主文档中生效，配对及恢复继续由 LCode Web 工作区处理。
- Flutter 在顶栏提供设备切换和重新加载。本机设置管理应用外观、生物识别锁与会话恢复。移除设备会删除本机设备记录，重新导入时建立新的会话存储。桌面侧授权由 LCode 的已授权设备列表管理。设置、关于和检查更新使用 [lemon-casino/lremote](https://github.com/lemon-casino/lremote)。

```mermaid
sequenceDiagram
    participant U as 手机用户
    participant A as LLink
    participant P as Web 工作区
    participant W as Worker
    participant D as LCode 桌面
    U->>A: 扫描或粘贴配对链接
    A->>A: 保存房间身份和待配对凭据
    A->>P: 打开房间链接
    P->>W: 提交配对请求
    W->>D: 请求授权
    D->>W: 允许该设备
    W-->>P: 签发设备凭据
    P->>P: 写入当前房间的凭据存储
    P-->>A: 确认当前房间已有设备凭据
    A->>A: 清理本次待配对凭据
    P->>W: 连接窗口 Host
```
