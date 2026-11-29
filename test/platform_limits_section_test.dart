import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zremote/l10n/app_localizations.dart';
import 'package:zremote/services/platform_caps.dart';
import 'package:zremote/ui/platform_limits_section.dart';

Widget _wrap(Widget child) => MaterialApp(
  locale: const Locale('zh'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: ListView(children: [child])),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PlatformLimitsSection（P5-2 iOS / P4 鸿蒙 能力说明卡）', () {
    testWidgets('visible:true 渲染后台会话说明', (tester) async {
      await tester.pumpWidget(
        _wrap(const PlatformLimitsSection(visible: true)),
      );
      await tester.pumpAndSettle();

      expect(find.text('iOS 平台限制说明'), findsOneWidget);
      expect(find.text('后台会话'), findsOneWidget);
      expect(find.text('回到应用后可恢复工作区连接。'), findsOneWidget);
    });

    testWidgets('visible:false 零渲染（Android 设备不显示）', (tester) async {
      await tester.pumpWidget(
        _wrap(const PlatformLimitsSection(visible: false)),
      );
      await tester.pumpAndSettle();

      expect(find.text('iOS 平台限制说明'), findsNothing);
      expect(find.text('鸿蒙平台限制说明'), findsNothing);
      expect(find.text('后台会话'), findsNothing);
    });

    testWidgets('默认 visible=null 跟随宿主平台（Windows 测试宿主=不显示）', (tester) async {
      await tester.pumpWidget(_wrap(const PlatformLimitsSection()));
      await tester.pumpAndSettle();

      // 测试宿主非 iOS/鸿蒙：与 Android 设备同路径，零占位。
      expect(find.text('iOS 平台限制说明'), findsNothing);
      expect(find.text('鸿蒙平台限制说明'), findsNothing);
    });

    testWidgets('鸿蒙平台（注入）显示鸿蒙条目，不显示 iOS 文案', (tester) async {
      PlatformCaps.debugOverrideOhos = true;
      addTearDown(() => PlatformCaps.debugOverrideOhos = null);
      await tester.pumpWidget(_wrap(const PlatformLimitsSection()));
      await tester.pumpAndSettle();

      expect(find.text('鸿蒙平台限制说明'), findsOneWidget);
      expect(find.text('iOS 平台限制说明'), findsNothing);
      expect(find.text('后台会话'), findsOneWidget);
      expect(find.textContaining('鸿蒙可能在应用切到后台后暂停工作区'), findsOneWidget);
    });
  });
}
