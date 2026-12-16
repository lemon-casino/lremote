import 'package:flutter/widgets.dart' show Locale;

import '../l10n/app_localizations.dart';
import 'device.dart';

final l10nZh = lookupAppLocalizations(const Locale('zh'));

extension RemoteDeviceDisplay on RemoteDevice {
  String displayName(AppLocalizations? l10n) {
    final name = label.trim();
    return name.isEmpty
        ? desktopName ?? (l10n ?? l10nZh).deviceRoomFallback(roomIdSuffix)
        : name;
  }

  /// 当用户设置了本机备注名且与桌面端主机名不同时，返回桌面端主机名作副标题展示。
  String? get secondaryDesktopName {
    final custom = label.trim();
    final desktop = desktopName?.trim();
    if (custom.isEmpty ||
        desktop == null ||
        desktop.isEmpty ||
        custom == desktop) {
      return null;
    }
    return desktop;
  }
}
