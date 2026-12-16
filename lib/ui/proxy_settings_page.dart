import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../models/device.dart';
import '../models/device_label.dart';
import '../services/proxy_connectivity.dart';
import '../state/proxy_settings.dart';
import '../state/session_pool.dart';
import '../theme.dart';
import 'section_label.dart';

class ProxySettingsPage extends ConsumerWidget {
  const ProxySettingsPage({
    super.key,
    this.preselectDeviceId,
    this.enableForPreselected = false,
    this.popOnSave = false,
  });

  final String? preselectDeviceId;
  final bool enableForPreselected;
  final bool popOnSave;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final settings = ref.watch(proxySettingsProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.proxySettingsTitle)),
      body: SafeArea(
        top: false,
        child: settings.when(
          data: (value) => _ProxySettingsForm(
            initial: value,
            preselectDeviceId: preselectDeviceId,
            enableForPreselected: enableForPreselected,
            popOnSave: popOnSave,
          ),
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.proxySettingsLoadFailed,
                    textAlign: TextAlign.center,
                  ),
                  TextButton(
                    onPressed: () => ref.invalidate(proxySettingsProvider),
                    child: Text(l10n.retry),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProxySettingsForm extends ConsumerStatefulWidget {
  const _ProxySettingsForm({
    required this.initial,
    this.preselectDeviceId,
    this.enableForPreselected = false,
    this.popOnSave = false,
  });

  final ProxySettings initial;
  final String? preselectDeviceId;
  final bool enableForPreselected;
  final bool popOnSave;

  @override
  ConsumerState<_ProxySettingsForm> createState() => _ProxySettingsFormState();
}

class _ProxySettingsFormState extends ConsumerState<_ProxySettingsForm> {
  final _formKey = GlobalKey<FormState>();
  late bool _enabled =
      widget.initial.enabled ||
      (widget.enableForPreselected && widget.preselectDeviceId != null);
  late ProxyKind _kind = widget.initial.kind;
  late final _host = TextEditingController(text: widget.initial.host);
  late final _port = TextEditingController(
    text: widget.initial.port == 0 ? '' : widget.initial.port.toString(),
  );
  late final _username = TextEditingController(text: widget.initial.username);
  late final _password = TextEditingController(text: widget.initial.password);
  late final _deviceIds = {
    ...widget.initial.deviceIds,
    if (widget.preselectDeviceId != null) widget.preselectDeviceId!,
  };
  bool _saving = false;
  bool _testing = false;
  bool _showPassword = false;

  bool get _busy => _saving || _testing;

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  ProxySettings _readForm() => ProxySettings(
    enabled: _enabled,
    kind: _kind,
    host: _host.text.trim(),
    port: int.tryParse(_port.text.trim(), radix: 10) ?? 0,
    username: _username.text,
    password: _password.text,
    deviceIds: Set.unmodifiable(_deviceIds),
  );

  Future<void> _save() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    final l10n = AppLocalizations.of(context)!;
    final settings = _readForm();
    final messenger = ScaffoldMessenger.of(context);
    if (_enabled && !settings.isValid) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.proxySettingsInvalid)),
      );
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      await ref.read(proxySettingsProvider.notifier).save(settings);
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(l10n.proxySettingsSaved)));
      if (widget.popOnSave) {
        Navigator.of(context).pop(true);
      }
    } catch (_) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.proxySettingsSaveFailed)),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _testConnectivity() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    final l10n = AppLocalizations.of(context)!;
    final settings = _readForm();
    final messenger = ScaffoldMessenger.of(context);
    if (!settings.isValid) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.proxySettingsInvalid)),
      );
      return;
    }
    final devices = ref
        .read(deviceListProvider)
        .where((device) => settings.deviceIds.contains(device.id))
        .toList();
    if (devices.isEmpty) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.proxySettingsConnectivitySelectDevice)),
      );
      return;
    }

    final check = ref.read(proxyConnectivityProvider);
    final directCheck = ref.read(proxyDirectConnectivityProvider);
    Future<(RemoteDevice, ProxyTimedCheckResult?, ProxyTimedCheckResult)> probe(
      RemoteDevice device,
    ) async {
      final worker = Uri.tryParse(device.baseUrl)?.removeFragment();
      try {
        if (worker != null &&
            worker.scheme == 'https' &&
            worker.host.isNotEmpty &&
            !worker.hasQuery &&
            !worker.authority.contains('@')) {
          final watch = Stopwatch()..start();
          final proxyFuture = check(settings, worker).then((res) {
            watch.stop();
            return (result: res, elapsedMs: watch.elapsedMilliseconds);
          });
          final directFuture = directCheck(worker);
          final pair = await Future.wait<Object?>([directFuture, proxyFuture]);
          return (
            device,
            pair[0] as ProxyTimedCheckResult?,
            pair[1] as ProxyTimedCheckResult,
          );
        }
      } catch (_) {
        // Results display a generic failure without proxy or request data.
      }
      return (
        device,
        null,
        (
          result: (status: ProxyConnectivityStatus.failed, httpStatus: null),
          elapsedMs: null,
        ),
      );
    }

    FocusScope.of(context).unfocus();
    setState(() => _testing = true);
    try {
      const batchSize = 3;
      final results =
          <(RemoteDevice, ProxyTimedCheckResult?, ProxyTimedCheckResult)>[];
      for (var index = 0; index < devices.length; index += batchSize) {
        if (!mounted) return;
        final batch = devices.skip(index).take(batchSize);
        results.addAll(await Future.wait(batch.map(probe)));
      }
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.proxySettingsConnectivityResults),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (device, directResult, proxyResult) in results)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(device.displayName(l10n)),
                  subtitle: Text(
                    '${l10n.roomIdShort(device.roomIdSuffix)} · '
                    '${directResult == null ? _connectivityLabel(proxyResult.result, l10n) : l10n.proxyConnectivityCompareLine(_timedConnectivityLabel(directResult, l10n), _timedConnectivityLabel(proxyResult, l10n))}',
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.commonGotIt),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  void _applyPreset(ProxyKind kind, String host, int port) {
    if (_busy) return;
    setState(() {
      _enabled = true;
      _kind = kind;
      _host.text = host;
      _port.text = port.toString();
    });
    _formKey.currentState?.validate();
  }

  Future<void> _pasteProxyFromClipboard() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final clip = await Clipboard.getData('text/plain');
      if (!mounted) return;
      final parsed = ProxySettings.tryParseUri(
        clip?.text ?? '',
        defaultKind: _kind,
        enabled: true,
        deviceIds: _deviceIds,
      );
      if (parsed == null) {
        messenger.showSnackBar(SnackBar(content: Text(l10n.proxyPasteFailed)));
        return;
      }
      setState(() {
        _enabled = true;
        _kind = parsed.kind;
        _host.text = parsed.host;
        _port.text = parsed.port.toString();
        _username.text = parsed.username;
        _password.text = parsed.password;
      });
      _formKey.currentState?.validate();
      final protocol = parsed.kind.name.toUpperCase();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            l10n.proxyPasteSuccess('$protocol ${parsed.host}:${parsed.port}'),
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(l10n.proxyPasteFailed)));
    }
  }

  String _timedConnectivityLabel(
    ProxyTimedCheckResult timed,
    AppLocalizations l10n,
  ) {
    if (timed.result.status == ProxyConnectivityStatus.reachable &&
        timed.elapsedMs != null) {
      return l10n.proxyConnectivityReachableMs(timed.elapsedMs!);
    }
    return _connectivityLabel(timed.result, l10n);
  }

  String _connectivityLabel(
    ProxyConnectivityResult result,
    AppLocalizations l10n,
  ) => switch (result) {
    (status: ProxyConnectivityStatus.reachable, httpStatus: _) =>
      l10n.proxySettingsConnectivityReachable,
    (status: ProxyConnectivityStatus.httpError, httpStatus: final int code) =>
      l10n.proxySettingsConnectivityHttp(code),
    (status: ProxyConnectivityStatus.timedOut, httpStatus: _) =>
      l10n.proxySettingsConnectivityTimeout,
    _ => l10n.proxySettingsConnectivityFailed,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final devices = ref.watch(deviceListProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Form(
            key: _formKey,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SwitchListTile(
                    key: const Key('proxy-settings-enabled'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.proxySettingsEnabled),
                    value: _enabled,
                    onChanged: _busy
                        ? null
                        : (value) {
                            setState(() => _enabled = value);
                            if (!value) _formKey.currentState?.validate();
                          },
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.proxyPresetsLabel,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: context.zt.textLo,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        key: const Key('proxy-settings-paste-uri'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: _busy ? null : _pasteProxyFromClipboard,
                        icon: const Icon(Icons.content_paste_rounded, size: 15),
                        label: Text(l10n.proxyPasteClipboard),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ActionChip(
                        key: const Key('proxy-preset-clash-socks'),
                        label: const Text('Clash SOCKS5 :7890'),
                        onPressed: _busy
                            ? null
                            : () => _applyPreset(
                                ProxyKind.socks5,
                                '127.0.0.1',
                                7890,
                              ),
                      ),
                      ActionChip(
                        key: const Key('proxy-preset-clash-http'),
                        label: const Text('HTTP :7890'),
                        onPressed: _busy
                            ? null
                            : () => _applyPreset(
                                ProxyKind.http,
                                '127.0.0.1',
                                7890,
                              ),
                      ),
                      ActionChip(
                        key: const Key('proxy-preset-v2ray'),
                        label: const Text('v2rayNG :10808'),
                        onPressed: _busy
                            ? null
                            : () => _applyPreset(
                                ProxyKind.socks5,
                                '127.0.0.1',
                                10808,
                              ),
                      ),
                      ActionChip(
                        key: const Key('proxy-preset-singbox'),
                        label: const Text('Sing-box :2080'),
                        onPressed: _busy
                            ? null
                            : () => _applyPreset(
                                ProxyKind.socks5,
                                '127.0.0.1',
                                2080,
                              ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  KeyedSubtree(
                    key: ValueKey('proxy-kind-wrap-${_kind.name}'),
                    child: DropdownButtonFormField<ProxyKind>(
                      key: const Key('proxy-settings-kind'),
                      initialValue: _kind,
                      decoration: InputDecoration(
                        labelText: l10n.proxySettingsProtocol,
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: ProxyKind.http,
                          child: Text('HTTP'),
                        ),
                        DropdownMenuItem(
                          value: ProxyKind.https,
                          child: Text('HTTPS'),
                        ),
                        DropdownMenuItem(
                          value: ProxyKind.socks5,
                          child: Text('SOCKS5'),
                        ),
                      ],
                      onChanged: _busy
                          ? null
                          : (value) {
                              if (value != null) setState(() => _kind = value);
                            },
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const Key('proxy-settings-host'),
                    controller: _host,
                    enabled: !_busy,
                    autocorrect: false,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: l10n.proxySettingsHost,
                      hintText: l10n.proxySettingsHostHint,
                    ),
                    validator: (value) {
                      if (!_enabled) return null;
                      final trimmed = value?.trim() ?? '';
                      if (trimmed.isEmpty) {
                        return l10n.proxySettingsHostRequired;
                      }
                      final probe = ProxySettings(
                        enabled: true,
                        kind: _kind,
                        host: trimmed,
                        port: 8080,
                      );
                      return probe.hasValidAddress
                          ? null
                          : l10n.proxySettingsHostInvalid;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const Key('proxy-settings-port'),
                    controller: _port,
                    enabled: !_busy,
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: l10n.proxySettingsPort,
                      hintText: l10n.proxySettingsPortHint,
                    ),
                    validator: (value) {
                      if (!_enabled) return null;
                      final port = int.tryParse(value?.trim() ?? '', radix: 10);
                      return port == null || port < 1 || port > 65535
                          ? l10n.proxySettingsPortInvalid
                          : null;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const Key('proxy-settings-username'),
                    controller: _username,
                    enabled: !_busy,
                    autocorrect: false,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: l10n.proxySettingsUsername,
                    ),
                    validator: (value) {
                      if (!_enabled) return null;
                      final username = value ?? '';
                      if (username.isEmpty && _password.text.isNotEmpty) {
                        return l10n.proxySettingsUsernameRequired;
                      }
                      if (_kind == ProxyKind.socks5) {
                        return utf8.encode(username).length > 255
                            ? l10n.proxySettingsAuthTooLong
                            : null;
                      }
                      return username.contains(':')
                          ? l10n.proxySettingsUsernameColon
                          : null;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const Key('proxy-settings-password'),
                    controller: _password,
                    enabled: !_busy,
                    obscureText: !_showPassword,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: l10n.proxySettingsPassword,
                      suffixIcon: IconButton(
                        key: const Key('proxy-settings-password-visibility'),
                        icon: Icon(
                          _showPassword
                              ? Icons.visibility_off
                              : Icons.visibility,
                        ),
                        tooltip: _showPassword
                            ? l10n.proxySettingsPasswordHide
                            : l10n.proxySettingsPasswordShow,
                        onPressed: _busy
                            ? null
                            : () => setState(
                                () => _showPassword = !_showPassword,
                              ),
                      ),
                    ),
                    validator: (value) {
                      if (!_enabled || _kind != ProxyKind.socks5) return null;
                      final password = value ?? '';
                      if (password.isEmpty && _username.text.isNotEmpty) {
                        return l10n.proxySettingsPasswordRequired;
                      }
                      return utf8.encode(password).length > 255
                          ? l10n.proxySettingsAuthTooLong
                          : null;
                    },
                  ),
                  const SizedBox(height: 16),
                  SectionLabel(l10n.proxySettingsDevices),
                  if (_enabled && devices.isNotEmpty && _deviceIds.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 16,
                            color: context.zt.warn,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              l10n.proxySettingsNoSelectedDeviceHint,
                              key: const Key('proxy-settings-no-device-hint'),
                              style: TextStyle(
                                fontSize: 12,
                                color: context.zt.warn,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (devices.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        l10n.proxySettingsNoDevices,
                        style: TextStyle(color: context.zt.textLo),
                      ),
                    )
                  else
                    for (final device in devices)
                      CheckboxListTile(
                        key: ValueKey('proxy-settings-device-${device.id}'),
                        contentPadding: EdgeInsets.zero,
                        title: Text(device.displayName(l10n)),
                        subtitle: Text(l10n.roomIdShort(device.roomIdSuffix)),
                        value: _deviceIds.contains(device.id),
                        onChanged: _busy
                            ? null
                            : (checked) => setState(() {
                                if (checked == true) {
                                  _deviceIds.add(device.id);
                                } else {
                                  _deviceIds.remove(device.id);
                                }
                              }),
                      ),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton(
                key: const Key('proxy-settings-test'),
                onPressed: _busy ? null : _testConnectivity,
                child: Text(
                  _testing
                      ? l10n.proxySettingsConnectivityTesting
                      : l10n.proxySettingsConnectivityTest,
                ),
              ),
              FilledButton(
                key: const Key('proxy-settings-save'),
                onPressed: _busy ? null : _save,
                child: Text(
                  _saving ? l10n.proxySettingsSaving : l10n.commonSave,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
