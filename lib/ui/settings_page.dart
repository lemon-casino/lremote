import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/app_localizations.dart';
import '../services/biometric.dart';
import '../services/device_store.dart';
import '../services/keepalive.dart';
import '../services/update_checker.dart';
import '../state/appearance.dart';
import '../state/app_lifecycle.dart';
import '../state/behavior.dart';
import '../state/locale.dart';
import '../state/keepalive.dart';
import '../state/session_pool.dart';
import '../state/theme_mode.dart';
import '../theme.dart';
import 'about_page.dart';
import 'haptics.dart';
import 'platform_limits_section.dart';
import 'section_label.dart';
import 'sheet_shell.dart';

Future<String?> _showOptionSheet({
  required BuildContext context,
  required String title,
  required List<(String value, String label)> options,
  required String current,
}) {
  return showZrSheet<String>(
    context: context,
    builder: (sheetContext) {
      final zt = sheetContext.zt;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
            child: Text(
              title,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.2,
                color: zt.textHi,
              ),
            ),
          ),
          Divider(height: 1, color: zt.hairline),
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0)
              Container(
                height: 1,
                margin: const EdgeInsets.symmetric(horizontal: 14),
                color: zt.hairline,
              ),
            InkWell(
              onTap: () => Navigator.pop(sheetContext, options[i].$1),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 13,
                ),
                child: Row(
                  children: [
                    Icon(
                      options[i].$1 == current
                          ? Icons.check_circle
                          : Icons.radio_button_unchecked,
                      size: 20,
                      color: options[i].$1 == current ? zt.accent : zt.textLo,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        options[i].$2,
                        style: TextStyle(fontSize: 14, color: zt.textHi),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      );
    },
  );
}

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: context.zt.textLo),
          onPressed: () => Navigator.of(context).pop(),
        ),
        titleSpacing: 0,
        title: Text(
          l10n.settingsTitle,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            color: context.zt.textHi,
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          children: [
            SectionLabel(l10n.sectionAppearance),
            const _CardGroup(
              children: [
                _LanguageTile(),
                _GroupDivider(),
                _ThemeTile(),
                _GroupDivider(),
                _FontScaleTile(),
                _GroupDivider(),
                _ReduceMotionTile(),
                _GroupDivider(),
                _HapticsTile(),
              ],
            ),
            const SizedBox(height: 16),
            SectionLabel(l10n.sectionSecurityKeepalive),
            const _CardGroup(
              children: [
                _BiometricTile(),
                _GroupDivider(),
                _RelockTile(),
                _GroupDivider(),
                _KeepAliveTile(),
                _GroupDivider(),
                _BatteryTile(),
              ],
            ),
            const SizedBox(height: 16),
            SectionLabel(l10n.settingsSectionBehavior),
            const _CardGroup(
              children: [_RestoreTile(), _GroupDivider(), _SoftLimitTile()],
            ),
            const SizedBox(height: 16),
            SectionLabel(l10n.settingsSectionData),
            const _CardGroup(
              children: [_UpdateTile(), _GroupDivider(), _AboutTile()],
            ),
            // P5-2：平台限制说明卡（iOS / 鸿蒙各自条目，Android 零占位）。
            const SizedBox(height: 16),
            const PlatformLimitsSection(),
            const _VersionFooter(),
          ],
        ),
      ),
    );
  }
}

class _CardGroup extends StatelessWidget {
  const _CardGroup({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.zt.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.zt.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }
}

class _GroupDivider extends StatelessWidget {
  const _GroupDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 1,
      margin: const EdgeInsets.symmetric(horizontal: 14),
      color: context.zt.hairline,
    );
  }
}

class _TileRow extends StatelessWidget {
  const _TileRow({
    required this.title,
    required this.subtitle,
    this.icon,
    this.iconColor,
    this.trailing,
    this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData? icon;
  final Color? iconColor;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final zt = context.zt;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            if (icon != null) ...[
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  color: (iconColor ?? zt.accent).withValues(alpha: 0.10),
                ),
                child: Icon(icon, size: 17, color: iconColor ?? zt.accent),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: zt.textHi,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.4,
                      color: zt.textLo,
                    ),
                  ),
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 12), trailing!],
          ],
        ),
      ),
    );
  }
}

/// 账号区登录入口（nodevice-a）：不依赖设备即可登录，凭据入账号库。
class _LanguageTile extends ConsumerWidget {
  const _LanguageTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final setting = ref.watch(localeSettingProvider);
    final current = setting == kLocaleSystem
        ? l10n.languageSystem
        : localeDisplayName(setting);
    return _TileRow(
      title: l10n.languageTitle,
      subtitle: current,
      icon: Icons.language,
      trailing: Icon(Icons.chevron_right, color: context.zt.textLo),
      onTap: () => _pick(context, ref),
    );
  }

  Future<void> _pick(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context)!;
    final setting = ref.read(localeSettingProvider);
    final choice = await _showOptionSheet(
      context: context,
      title: l10n.languageTitle,
      options: [
        (kLocaleSystem, l10n.languageSystem),
        for (final locale in AppLocalizations.supportedLocales)
          (locale.languageCode, localeDisplayName(locale.languageCode)),
      ],
      current: setting,
    );
    if (choice == null || choice == setting) return;
    await ref.read(localeSettingProvider.notifier).set(choice);
  }
}

class _ThemeTile extends ConsumerWidget {
  const _ThemeTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final setting = ref.watch(themeModeSettingProvider);
    final current = switch (setting) {
      kThemeDark => l10n.themeDark,
      kThemeLight => l10n.themeLight,
      kThemeOled => l10n.themeOled,
      _ => l10n.themeSystem,
    };
    return _TileRow(
      title: l10n.themeTitle,
      subtitle: current,
      icon: Icons.contrast,
      trailing: Icon(Icons.chevron_right, color: context.zt.textLo),
      onTap: () => _pick(context, ref),
    );
  }

  Future<void> _pick(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context)!;
    final setting = ref.read(themeModeSettingProvider);
    final choice = await _showOptionSheet(
      context: context,
      title: l10n.themeTitle,
      options: [
        (kThemeSystem, l10n.themeSystem),
        (kThemeDark, l10n.themeDark),
        (kThemeLight, l10n.themeLight),
        (kThemeOled, l10n.themeOled),
      ],
      current: setting,
    );
    if (choice == null || choice == setting) return;
    await ref.read(themeModeSettingProvider.notifier).set(choice);
  }
}

/// 字号缩放（P3-3）：0.85 / 1.0 / 1.15。
class _FontScaleTile extends ConsumerWidget {
  const _FontScaleTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final scale = ref.watch(appearanceProvider).fontScale;
    final current = switch (scale) {
      ZrFontScale.small => l10n.settingsFontScaleSmall,
      ZrFontScale.large => l10n.settingsFontScaleLarge,
      _ => l10n.settingsFontScaleNormal,
    };
    return _TileRow(
      title: l10n.settingsFontScale,
      subtitle: current,
      icon: Icons.format_size,
      trailing: Icon(Icons.chevron_right, color: context.zt.textLo),
      onTap: () => _pick(context, ref),
    );
  }

  Future<void> _pick(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context)!;
    final current = ref.read(appearanceProvider).fontScale;
    final choice = await _showOptionSheet(
      context: context,
      title: l10n.settingsFontScale,
      options: [
        (ZrFontScale.small.name, l10n.settingsFontScaleSmall),
        (ZrFontScale.normal.name, l10n.settingsFontScaleNormal),
        (ZrFontScale.large.name, l10n.settingsFontScaleLarge),
      ],
      current: current.name,
    );
    if (choice == null) return;
    final scale = ZrFontScale.values.firstWhere(
      (s) => s.name == choice,
      orElse: () => ZrFontScale.normal,
    );
    if (scale == current) return;
    ZrHaptics.tap();
    await ref.read(appearanceProvider.notifier).setFontScale(scale);
  }
}

/// 动效减弱（P3-3）。
class _ReduceMotionTile extends ConsumerWidget {
  const _ReduceMotionTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final value = ref.watch(appearanceProvider).reduceMotion;
    return _TileRow(
      title: l10n.settingsReduceMotion,
      subtitle: l10n.settingsReduceMotionSub,
      icon: Icons.animation,
      trailing: Switch(value: value, onChanged: (v) => _set(ref, v)),
    );
  }

  Future<void> _set(WidgetRef ref, bool v) async {
    ZrHaptics.tap();
    await ref.read(appearanceProvider.notifier).setReduceMotion(v);
  }
}

/// 触感反馈（P3-3）。
class _HapticsTile extends ConsumerWidget {
  const _HapticsTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final value = ref.watch(appearanceProvider).haptics;
    return _TileRow(
      title: l10n.settingsHaptics,
      subtitle: l10n.settingsHapticsSub,
      icon: Icons.vibration,
      trailing: Switch(value: value, onChanged: (v) => _set(ref, v)),
    );
  }

  Future<void> _set(WidgetRef ref, bool v) async {
    if (v) ZrHaptics.tap();
    await ref.read(appearanceProvider.notifier).setHaptics(v);
  }
}

/// 自动锁定延时（P3-8）：立即 / 10s / 60s / 5min。
class _RelockTile extends ConsumerWidget {
  const _RelockTile();

  String _label(AppLocalizations l10n, int seconds) {
    if (seconds == 0) return l10n.settingsRelockImmediate;
    if (seconds < 60) return l10n.settingsRelockSeconds(seconds);
    return l10n.settingsRelockMinutes(seconds ~/ 60);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final seconds = ref.watch(relockDelayProvider);
    return _TileRow(
      title: l10n.settingsRelockDelay,
      subtitle: _label(l10n, seconds),
      icon: Icons.lock_clock,
      trailing: Icon(Icons.chevron_right, color: context.zt.textLo),
      onTap: () => _pick(context, ref),
    );
  }

  Future<void> _pick(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context)!;
    final current = ref.read(relockDelayProvider);
    final choice = await _showOptionSheet(
      context: context,
      title: l10n.settingsRelockDelay,
      options: [
        for (final s in DeviceStore.kRelockChoices) ('$s', _label(l10n, s)),
      ],
      current: '$current',
    );
    if (choice == null) return;
    final seconds = int.tryParse(choice);
    if (seconds == null || seconds == current) return;
    ZrHaptics.tap();
    await ref.read(relockDelayProvider.notifier).set(seconds);
  }
}

class _BiometricTile extends ConsumerWidget {
  const _BiometricTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(biometricProvider);
    final l10n = AppLocalizations.of(context)!;
    return _TileRow(
      title: l10n.biometricLockTitle,
      subtitle: l10n.biometricLockSubtitle,
      icon: Icons.fingerprint,
      trailing: Switch(
        value: enabled,
        onChanged: (value) => _toggle(context, ref, value),
      ),
    );
  }

  Future<void> _toggle(BuildContext context, WidgetRef ref, bool value) async {
    final l10n = AppLocalizations.of(context)!;
    void toast(String msg) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }

    if (value) {
      final available = await BiometricService.instance.isAvailable();
      if (!available) {
        if (context.mounted) toast(l10n.biometricUnavailableToast);
        return;
      }
    }

    final bool ok;
    try {
      ok = await BiometricService.instance.authenticate(
        value ? l10n.biometricEnableReason : l10n.biometricDisableReason,
      );
    } on BiometricUnavailableException {
      if (!value) await ref.read(biometricProvider.notifier).set(false);
      if (context.mounted) {
        toast(
          value ? l10n.biometricNoLockToast : l10n.biometricForceDisabledToast,
        );
      }
      return;
    } catch (e) {
      if (context.mounted) toast(l10n.authIncompleteToast('$e'));
      return;
    }

    if (ok) {
      await ref.read(biometricProvider.notifier).set(value);
    }
  }
}

class _KeepAliveTile extends ConsumerWidget {
  const _KeepAliveTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(keepAliveEnabledProvider);
    final l10n = AppLocalizations.of(context)!;
    return _TileRow(
      title: l10n.keepAliveTitle,
      subtitle: enabled ? l10n.keepAliveOn : l10n.keepAliveOff,
      icon: Icons.shield_outlined,
      trailing: Switch(
        value: enabled,
        onChanged: (v) => ref.read(keepAliveEnabledProvider.notifier).set(v),
      ),
    );
  }
}

class _BatteryTile extends ConsumerStatefulWidget {
  const _BatteryTile();

  @override
  ConsumerState<_BatteryTile> createState() => _BatteryTileState();
}

/// 全局自动领取总开关（20261117-1230 R1 单层语义）：
/// 一键开启/关闭所有设备的自动领取（设备内单独设置过的除外），并作为
/// 新加入设备的默认值。0 设备也可操作（L27 判据）。
class _BatteryTileState extends ConsumerState<_BatteryTile> {
  bool? _ignored;
  bool _blocked = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final service = KeepAliveService.instance;
    final results = await Future.wait([
      service.isBatteryIgnored,
      service.isBlocked,
    ]);
    if (mounted) {
      setState(() {
        _ignored = results[0];
        _blocked = results[1];
      });
    }
  }

  Future<void> _request() async {
    final service = KeepAliveService.instance;
    if (_blocked) {
      await service.requestVendorExemption();
    } else {
      await service.requestBatteryExemption();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(appLifecycleProvider, (prev, next) {
      if (next == AppLifecycleState.resumed) _refresh();
    });
    ref.listen(keepAliveEnabledProvider, (_, _) => _refresh());
    final l10n = AppLocalizations.of(context)!;
    return _TileRow(
      title: l10n.batteryWhitelistTitle,
      subtitle: switch ((_blocked, _ignored)) {
        (true, _) => l10n.batteryBlocked,
        (_, null) => l10n.batteryChecking,
        (_, false) => l10n.batteryNotExempt,
        (_, true) => l10n.batteryExempt,
      },
      icon: _blocked ? Icons.shield_moon_outlined : Icons.battery_saver,
      iconColor: _blocked ? context.zt.danger : context.zt.accent,
      trailing: switch ((_blocked, _ignored)) {
        (_, null) => const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        (true, _) => Icon(
          Icons.warning_amber_rounded,
          size: 20,
          color: context.zt.danger,
        ),
        (_, true) => Text(
          l10n.settingsExemptBadge,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: context.zt.live,
          ),
        ),
        (_, false) => Icon(Icons.chevron_right, color: context.zt.textLo),
      },
      onTap: _blocked || _ignored != true ? _request : null,
    );
  }
}

class _RestoreTile extends ConsumerWidget {
  const _RestoreTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final policy = ref.watch(behaviorProvider).restorePolicy;
    final current = switch (policy) {
      ZrRestorePolicy.first => l10n.settingsRestoreFirst,
      ZrRestorePolicy.none => l10n.settingsRestoreNone,
      _ => l10n.settingsRestoreLastDevice,
    };
    return _TileRow(
      title: l10n.settingsBehaviorRestore,
      subtitle: current,
      icon: Icons.restart_alt,
      trailing: Icon(Icons.chevron_right, color: context.zt.textLo),
      onTap: () => _pick(context, ref),
    );
  }

  Future<void> _pick(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context)!;
    final current = ref.read(behaviorProvider).restorePolicy.name;
    final choice = await _showOptionSheet(
      context: context,
      title: l10n.settingsBehaviorRestore,
      options: [
        (kRestoreLastDevice, l10n.settingsRestoreLastDevice),
        (kRestoreFirst, l10n.settingsRestoreFirst),
        (kRestoreNone, l10n.settingsRestoreNone),
      ],
      current: current,
    );
    if (choice == null) return;
    final policy = restorePolicyOf(choice);
    if (policy.name == current) return;
    ZrHaptics.tap();
    await ref.read(behaviorProvider.notifier).setRestorePolicy(policy);
  }
}

class _SoftLimitTile extends ConsumerWidget {
  const _SoftLimitTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final limit = ref.watch(behaviorProvider).softLimit;
    return _TileRow(
      title: l10n.settingsBehaviorSoftLimit,
      subtitle: l10n.settingsBehaviorSoftLimitSub(limit),
      icon: Icons.device_hub_outlined,
      trailing: Text(
        '$limit',
        style: zrMono(fontSize: 12, color: context.zt.textLo),
      ),
      onTap: () => _pick(context, ref),
    );
  }

  Future<void> _pick(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context)!;
    final current = '${ref.read(behaviorProvider).softLimit}';
    final choice = await _showOptionSheet(
      context: context,
      title: l10n.settingsBehaviorSoftLimit,
      options: [for (var n = 1; n <= 10; n++) ('$n', '$n')],
      current: current,
    );
    if (choice == null) return;
    final limit = int.tryParse(choice);
    if (limit == null || '$limit' == current) return;
    ZrHaptics.tap();
    await ref.read(behaviorProvider.notifier).setSoftLimit(limit);
  }
}

/// 数据与诊断（P3-2/P3-5/P3-6/P3-7 入口）。
class _AboutTile extends StatelessWidget {
  const _AboutTile();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return _TileRow(
      title: l10n.settingsAbout,
      subtitle: l10n.settingsAboutSub,
      icon: Icons.info_outline,
      trailing: Icon(Icons.chevron_right, color: context.zt.textLo),
      onTap: () => Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const AboutPage())),
    );
  }
}

/// 更新检查的测试注入点（生产为 null，走 [UpdateChecker] 默认实现）。
/// 仅测试赋值，用于替换 Releases API 地址与 Dio 客户端。
@visibleForTesting
UpdateChecker Function({required String currentVersion})? updateCheckerFactory;

/// 失败原因 → 可读文案（枚举映射，文案在 l10n）。
String _updateFailureLabel(
  AppLocalizations l10n,
  UpdateFailureReason reason,
  int? statusCode,
) {
  switch (reason) {
    case UpdateFailureReason.timeout:
      return l10n.settingsUpdateReasonTimeout;
    case UpdateFailureReason.network:
      return l10n.settingsUpdateReasonNetwork;
    case UpdateFailureReason.rateLimited:
      return l10n.settingsUpdateReasonRateLimited;
    case UpdateFailureReason.httpError:
      return l10n.settingsUpdateReasonHttpError(statusCode?.toString() ?? '');
    case UpdateFailureReason.badJson:
      return l10n.settingsUpdateReasonBadJson;
    case UpdateFailureReason.badVersion:
      return l10n.settingsUpdateReasonBadVersion;
  }
}

/// 更新检查（P3-5 接 UI）：GitHub Releases latest 比对，只提示不强更。
/// 四态：idle / checking / 已是最新 / 有新版本 / 检查失败。
class _UpdateTile extends ConsumerStatefulWidget {
  const _UpdateTile();

  @override
  ConsumerState<_UpdateTile> createState() => _UpdateTileState();
}

class _UpdateTileState extends ConsumerState<_UpdateTile> {
  bool _checking = false;
  UpdateCheckResult? _result;

  Future<void> _check() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      final info = await PackageInfo.fromPlatform();
      final factory = updateCheckerFactory;
      final checker = factory != null
          ? factory(currentVersion: info.version)
          : UpdateChecker(currentVersion: info.version);
      final result = await checker.checkLatest();
      if (!mounted) return;
      setState(() => _result = result);
      _announce(context, result);
    } catch (_) {
      if (!mounted) return;
      const result = UpdateCheckResult.failed(UpdateFailureReason.network);
      setState(() => _result = result);
      _announce(context, result);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  /// 已是最新 / 检查失败给 SnackBar 明示结果（无更新与失败不再同句回落）。
  void _announce(BuildContext context, UpdateCheckResult result) {
    final l10n = AppLocalizations.of(context);
    if (l10n == null) return;
    if (result.isUpToDate) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            l10n.settingsUpdateUpToDate(result.currentVersion ?? ''),
          ),
        ),
      );
      return;
    }
    if (result.isFailed) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            l10n.settingsUpdateFailed(
              _updateFailureLabel(l10n, result.reason!, result.statusCode),
            ),
          ),
          action: SnackBarAction(
            key: const Key('update-retry-snack'),
            label: l10n.settingsUpdateRetry,
            onPressed: _check,
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final result = _result;
    final info = result?.update;
    final String subtitle;
    if (_checking) {
      subtitle = l10n.settingsUpdateChecking;
    } else if (info != null) {
      subtitle = l10n.settingsUpdateAvailable(info.latestVersion);
    } else if (result != null && result.isUpToDate) {
      subtitle = l10n.settingsUpdateUpToDate(result.currentVersion ?? '');
    } else if (result != null && result.isFailed) {
      subtitle = l10n.settingsUpdateFailed(
        _updateFailureLabel(l10n, result.reason!, result.statusCode),
      );
    } else {
      subtitle = l10n.settingsUpdateCheckSub;
    }
    return _TileRow(
      title: l10n.settingsUpdateCheck,
      subtitle: subtitle,
      icon: Icons.system_update_alt,
      trailing: _checking
          ? const SizedBox(
              width: 16,
              height: 16,
              key: Key('update-checking'),
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : (info != null
                ? TextButton(
                    onPressed: () => _openRelease(info.releaseUrl),
                    child: Text(l10n.settingsUpdateOpenRelease),
                  )
                : (result != null && result.isFailed
                      ? TextButton(
                          key: const Key('update-retry'),
                          onPressed: _check,
                          child: Text(l10n.settingsUpdateRetry),
                        )
                      : (result != null && result.isUpToDate
                            ? Icon(
                                Icons.check_circle_outline,
                                size: 18,
                                color: context.zt.accent,
                              )
                            : Icon(
                                Icons.chevron_right,
                                color: context.zt.textLo,
                              )))),
      onTap: _checking ? null : _check,
    );
  }

  Future<void> _openRelease(String url) async {
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {}
  }
}

/// 高级区（P3-7）：WebView 桌面 UA 覆写实验开关。
class _VersionFooter extends StatelessWidget {
  const _VersionFooter();

  static final _info = PackageInfo.fromPlatform();

  /// 官方（上游）开源仓库：尊重原作者，入口与文案都指向上游。
  static const _officialRepoUrl = 'https://github.com/pjpv/zremote';

  /// 当前仓库（本 Fork）：二次构建的发布与源码地址。
  static const _currentRepoUrl = 'https://github.com/SongRenShuo/zremote';

  Future<void> _open(String url) async {
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return FutureBuilder<PackageInfo>(
      future: _info,
      builder: (context, snapshot) {
        final info = snapshot.data;
        if (info == null) return const SizedBox(height: 40);
        return Padding(
          padding: const EdgeInsets.only(top: 24, bottom: 20),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      l10n.appName,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: context.zt.textHi,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'v${info.version}',
                      style: zrMono(
                        fontSize: 11,
                        weight: FontWeight.w400,
                        letterSpacing: 0.4,
                        color: context.zt.textLo,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () => _open(_officialRepoUrl),
                  customBorder: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.verified_outlined,
                          size: 13,
                          color: context.zt.accent,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          '${AppLocalizations.of(context)!.repoPrefix}: '
                          'github.com/pjpv/zremote',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.3,
                            color: context.zt.accent,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Icon(
                          Icons.open_in_new_outlined,
                          size: 12,
                          color: context.zt.accent,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                InkWell(
                  onTap: () => _open(_currentRepoUrl),
                  customBorder: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.fork_right_outlined,
                          size: 13,
                          color: context.zt.textLo,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          '${AppLocalizations.of(context)!.currentRepoPrefix}: '
                          'github.com/SongRenShuo/zremote',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.3,
                            color: context.zt.textLo,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Icon(
                          Icons.open_in_new_outlined,
                          size: 12,
                          color: context.zt.textLo,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
