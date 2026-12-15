import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../models/device.dart';
import '../state/proxy_settings.dart';
import '../theme.dart';
import 'proxy_settings_page.dart';
import 'sheet_shell.dart';
import 'tactile_button.dart';

String proxyProtocolLabel(ProxyKind kind) => switch (kind) {
  ProxyKind.http => 'HTTP',
  ProxyKind.https => 'HTTPS',
  ProxyKind.socks5 => 'SOCKS5',
};

Future<bool> enableSavedProxyForDevice(
  BuildContext context,
  WidgetRef ref,
  RemoteDevice device,
) async {
  ProxySettings current;
  try {
    current =
        ref.read(proxySettingsProvider).asData?.value ??
        await ref.read(proxySettingsProvider.future);
  } catch (_) {
    return false;
  }
  if (!current.isValid) return false;
  final updated = ProxySettings(
    enabled: true,
    kind: current.kind,
    host: current.host,
    port: current.port,
    username: current.username,
    password: current.password,
    deviceIds: Set.unmodifiable({...current.deviceIds, device.id}),
  );
  try {
    await ref.read(proxySettingsProvider.notifier).save(updated);
    return true;
  } catch (_) {
    if (context.mounted) {
      final l10n = AppLocalizations.of(context)!;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.proxySettingsSaveFailed)));
    }
    return false;
  }
}

/// Optional connection-mode prompt shown after scanning or pasting a new device.
/// Dismissing or tapping "Connect directly" proceeds without requiring a proxy.
Future<void> showPostAddProxyPrompt(
  BuildContext context,
  WidgetRef ref,
  RemoteDevice device,
) async {
  ProxySettings current;
  try {
    current =
        ref.read(proxySettingsProvider).asData?.value ??
        await ref.read(proxySettingsProvider.future);
  } catch (_) {
    current = const ProxySettings();
  }
  if (!context.mounted) return;

  final hasSavedProxy = current.isValid;
  final host = Uri.tryParse(device.baseUrl)?.authority ?? device.baseUrl;
  final protocol = proxyProtocolLabel(current.kind);

  final action = await showZrSheet<String>(
    context: context,
    builder: (sheetContext) {
      final l10n = AppLocalizations.of(sheetContext)!;
      final zt = sheetContext.zt;
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    color: zt.accentSubtle,
                  ),
                  child: Icon(
                    Icons.alt_route_rounded,
                    size: 18,
                    color: zt.accent,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    l10n.postAddProxyTitle,
                    style: TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                      color: zt.textHi,
                    ),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.pop(sheetContext),
                  icon: Icon(Icons.close_rounded, size: 18, color: zt.textLo),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              l10n.postAddProxySubtitle(host),
              style: TextStyle(fontSize: 12.5, height: 1.45, color: zt.textLo),
            ),
            if (hasSavedProxy) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: zt.surfaceHi,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: zt.hairline, width: 0.8),
                ),
                child: Row(
                  children: [
                    Icon(Icons.bolt_rounded, size: 16, color: zt.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l10n.postAddProxySavedSummary(
                          protocol,
                          current.host,
                          current.port,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: zrMono(fontSize: 12, color: zt.textHi),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              TactileButton(
                key: const Key('post-add-use-proxy'),
                variant: TactileVariant.primary,
                icon: const Icon(Icons.bolt_rounded, size: 16),
                label: l10n.postAddProxyUseSaved,
                onPressed: () => Navigator.pop(sheetContext, 'use-proxy'),
              ),
              const SizedBox(height: 8),
              TactileButton(
                key: const Key('post-add-direct'),
                label: l10n.postAddProxyDirect,
                onPressed: () => Navigator.pop(sheetContext, 'direct'),
              ),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.center,
                child: TextButton(
                  key: const Key('post-add-edit-proxy'),
                  onPressed: () => Navigator.pop(sheetContext, 'setup-proxy'),
                  child: Text(l10n.postAddProxyEdit),
                ),
              ),
            ] else ...[
              const SizedBox(height: 14),
              TactileButton(
                key: const Key('post-add-direct'),
                variant: TactileVariant.primary,
                label: l10n.postAddProxyDirect,
                onPressed: () => Navigator.pop(sheetContext, 'direct'),
              ),
              const SizedBox(height: 8),
              TactileButton(
                key: const Key('post-add-setup-proxy'),
                icon: const Icon(Icons.alt_route_rounded, size: 16),
                label: l10n.postAddProxyAdd,
                onPressed: () => Navigator.pop(sheetContext, 'setup-proxy'),
              ),
              const SizedBox(height: 4),
            ],
          ],
        ),
      );
    },
  );

  if (!context.mounted || action == null || action == 'direct') return;
  if (action == 'use-proxy') {
    await enableSavedProxyForDevice(context, ref, device);
  } else if (action == 'setup-proxy') {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ProxySettingsPage(
          preselectDeviceId: device.id,
          enableForPreselected: true,
          popOnSave: true,
        ),
      ),
    );
  }
}
