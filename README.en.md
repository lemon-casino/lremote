# LLink

[中文](README.md) | **English**

LLink brings remote control for LCode desktop to Android, iOS, and HarmonyOS NEXT. Pair your phone to open the LCode web workspace inside the app.

## Pair a device

1. In LCode on your computer, open Remote Control and start listening for connections.
2. In LLink, scan the desktop QR code or paste the HTTPS pairing link from your computer.
3. Approve the device on your computer. The workspace opens once pairing finishes. Reopen authorized sessions from the device list.

Hosted and self-hosted Workers use the same pairing flow. If a pairing link expires or the desktop revokes access, get a fresh link from LCode. Importing a fresh link for the same room updates its saved device. For devices previously set up with ZCode, add them again from LCode on your computer.

## Features

- Manage and switch sessions for multiple devices, reload the workspace, and choose how to restore sessions at startup.
- Open projects, conversations, and approval requests from the current LCode window in the embedded workspace.
- Configure language, appearance, and biometric lock. Manage device records and their saved credentials on the phone.
- Open a URL-encoded LCode pairing link through `zrsong://import?url=`.

The LCode Worker handles pairing and relays connections. See the [remote control architecture](docs/架构设计/子系统-LCode远控.md) for device identity, credential storage, and session ownership.

## Install and build

See [GitHub Releases](https://github.com/lemon-casino/lremote/releases) for platform builds. Use this repository to download the packages that support LCode desktop and Worker.

Building from source requires Flutter 3.38 or later. Android release CI uses JDK 17. The [development environment reference](docs/规范/本机环境清单-规范.md) covers the local Windows Gradle setup. iOS requires macOS and Xcode. HarmonyOS NEXT builds use Flutter-OH and the matching OpenHarmony SDK. Installation follows the device’s HAP signing requirements.

```bash
flutter pub get
flutter build apk --release
flutter build ios --release --no-codesign
flutter build hap --release --no-codesign
```

## Credits and license

LLink is a fork of [pjpv/zremote](https://github.com/pjpv/zremote) under the MIT License, with upstream attribution retained. [LICENSE](LICENSE)
