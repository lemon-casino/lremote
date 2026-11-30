import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zremote/models/device.dart';
import 'package:zremote/models/device_label.dart';
import 'package:zremote/services/device_store.dart';
import 'package:zremote/state/session_pool.dart';

class _StubDevices extends DeviceListNotifier {
  _StubDevices(this.devices);

  final List<RemoteDevice> devices;

  @override
  List<RemoteDevice> build() => devices;
}

RemoteDevice _device(String id, {String label = 'lab'}) => RemoteDevice(
  id: id,
  baseUrl: 'https://old.example/p/old-room-$id',
  roomId: 'old-room-$id',
  capability: 'old-pairing-capability',
  pinned: true,
  label: label,
  createdAt: DateTime(2026, 1, 1),
);

RemoteDevice _parsed() => RemoteDevice(
  id: 'fresh-uuid-from-parser',
  baseUrl: 'https://new.example/p/new-room',
  roomId: 'new-room',
  capability: 'new-pairing-capability',
  label: '',
  createdAt: DateTime(2030, 5, 5),
);

ProviderContainer _container(List<RemoteDevice> devices) => ProviderContainer(
  overrides: [deviceListProvider.overrideWith(() => _StubDevices(devices))],
)..read(deviceListProvider);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final backing = <String, String>{};

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    backing.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      final args = call.arguments as Map<Object?, Object?>;
      switch (call.method) {
        case 'read':
          return backing[args['key'] as String];
        case 'write':
          backing[args['key'] as String] = args['value'] as String;
          return null;
        case 'delete':
          backing.remove(args['key'] as String);
          return null;
      }
      return null;
    });
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  group('DeviceListNotifier.replaceLink', () {
    test('保存桌面名称，保留本机备注并忽略旧房间回调', () async {
      final saved = _device('a', label: '');
      await DeviceStore.instance.add(saved);
      final c = _container([saved]);
      addTearDown(c.dispose);
      final notifier = c.read(deviceListProvider.notifier);
      await notifier.updateDesktopName(saved, 'Lemon');
      expect(
        (await DeviceStore.instance.loadAll()).single.displayName(l10nZh),
        'Lemon',
      );
      await notifier.rename(saved.id, '工作电脑');
      expect(c.read(deviceListProvider).single.displayName(l10nZh), '工作电脑');
      await notifier.replaceLink(saved.id, _parsed());
      await notifier.updateDesktopName(saved, 'Old room');
      final replaced = (await DeviceStore.instance.loadAll()).single;
      expect(replaced.desktopName, isNull);
      expect(replaced.displayName(l10nZh), '工作电脑');
    });

    test('更换房间地址与凭据，保留设备 ID、名称、置顶和顺序', () async {
      final a = _device('a', label: '我家');
      final b = _device('b', label: '公司');
      for (final d in [a, b]) {
        await DeviceStore.instance.add(d);
      }
      final c = _container([a, b]);
      addTearDown(c.dispose);

      await c.read(deviceListProvider.notifier).replaceLink('a', _parsed());

      final state = c.read(deviceListProvider);
      expect(state.length, 2);
      expect(state[0].id, 'a');
      expect(state[0].roomId, 'new-room');
      expect(state[0].recoveryRoomIds, isEmpty);
      expect(state[0].capability, 'new-pairing-capability');
      expect(state[0].baseUrl, 'https://new.example/p/new-room');
      expect(state[0].label, '我家');
      expect(state[0].createdAt, DateTime(2026, 1, 1));
      expect(state[0].pinned, isTrue);
      expect(state[1].id, 'b');

      final stored = await DeviceStore.instance.loadAll();
      expect(stored.firstWhere((d) => d.id == 'a').roomId, 'new-room');
    });

    test('原条目未命名时以房间尾号显示', () async {
      final c = _container([_device('a', label: '')]);
      addTearDown(c.dispose);

      await c.read(deviceListProvider.notifier).replaceLink('a', _parsed());

      expect(c.read(deviceListProvider).first.label, isEmpty);
      expect(c.read(deviceListProvider).first.displayName(l10nZh), '设备 w-room');
    });

    test('同源换房保留上一房间直到配对完成', () async {
      final saved = _device(
        'a',
        label: 'Lemon',
      ).copyWith(clearCapability: true);
      await DeviceStore.instance.add(saved);
      final c = _container([saved]);
      addTearDown(c.dispose);
      final notifier = c.read(deviceListProvider.notifier);
      RemoteDevice newRoom(String id) => RemoteDevice(
        id: 'temporary',
        baseUrl: 'https://old.example/p/$id',
        roomId: id,
        label: '',
        capability: 'new-pairing-$id',
        createdAt: DateTime(2026),
      );

      await notifier.replaceLink(saved.id, newRoom('new-room-a'));
      await notifier.replaceLink(saved.id, newRoom('new-room-b'));
      final updated = (await DeviceStore.instance.loadAll()).single;
      expect(updated.recoveryRoomIds, ['new-room-a', saved.roomId]);
      expect(updated.displayName(l10nZh), 'Lemon');
      await notifier.clearCapability(updated);
      final paired = (await DeviceStore.instance.loadAll()).single;
      expect(paired.roomId, 'new-room-b');
      expect(paired.recoveryRoomIds, isEmpty);
      expect(paired.capability, isNull);
    });

    test('id 不存在 → 静默 no-op', () async {
      final c = _container([_device('a')]);
      addTearDown(c.dispose);

      await c.read(deviceListProvider.notifier).replaceLink('gone', _parsed());

      expect(c.read(deviceListProvider).first.roomId, 'old-room-a');
    });

    test('重新导入同一个房间会刷新待配对凭据并保留设备身份', () async {
      final saved = _device('a');
      await DeviceStore.instance.add(saved);
      final c = _container([saved]);
      addTearDown(c.dispose);
      final renewed = RemoteDevice(
        id: 'new-import-id',
        baseUrl: saved.baseUrl,
        roomId: saved.roomId,
        capability: 'renewed-invitation',
        label: '',
        createdAt: DateTime(2030),
      );

      await c.read(deviceListProvider.notifier).add(renewed);

      final updated = c.read(deviceListProvider).single;
      expect(updated.id, saved.id);
      expect(updated.label, saved.label);
      expect(updated.pinned, isTrue);
      expect(updated.capability, 'renewed-invitation');
      expect(
        (await DeviceStore.instance.loadAll()).single.capability,
        'renewed-invitation',
      );
    });
  });
}
