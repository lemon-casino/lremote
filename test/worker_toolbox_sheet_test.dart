import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zremote/l10n/app_localizations.dart';
import 'package:zremote/services/worker_toolbox.dart';
import 'package:zremote/ui/worker_toolbox_sheet.dart';

Future<void> _openToolbox(
  WidgetTester tester, {
  required List<WorkerTool> tools,
  required ValueChanged<WorkerTool?> onSelection,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () async {
              final selected = await showWorkerToolbox(
                context: context,
                tools: tools,
              );
              onSelection(selected);
            },
            child: const Text('打开工具箱'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开工具箱'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('只展示工作区提供的工具并返回所选操作', (tester) async {
    WorkerTool? selected;
    await _openToolbox(
      tester,
      tools: [WorkerTool.providers, WorkerTool.diagnostics],
      onSelection: (tool) => selected = tool,
    );

    expect(find.text('功能工具箱'), findsOneWidget);
    expect(find.text('供应商管理'), findsOneWidget);
    expect(find.text('连接诊断'), findsOneWidget);
    expect(find.byType(ListTile), findsNWidgets(2));
    expect(find.byKey(const ValueKey(WorkerTool.usage)), findsNothing);
    expect(find.text('当前 LCode 工作区没有可用的工具入口。'), findsNothing);

    await tester.tap(find.byKey(const ValueKey(WorkerTool.providers)));
    await tester.pumpAndSettle();

    expect(selected, WorkerTool.providers);
    expect(find.text('功能工具箱'), findsNothing);
  });

  testWidgets('没有远程工具时显示说明并保留连接诊断', (tester) async {
    final selections = <WorkerTool?>[];
    await _openToolbox(
      tester,
      tools: [WorkerTool.diagnostics],
      onSelection: selections.add,
    );

    expect(find.text('当前 LCode 工作区没有可用的工具入口。'), findsOneWidget);
    expect(find.text('连接诊断'), findsOneWidget);
    expect(find.byType(ListTile), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(selections, [null]);
  });

  testWidgets('窗口较矮时仍可滚动到末尾工具', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 260);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    WorkerTool? selected;
    await _openToolbox(
      tester,
      tools: WorkerTool.values,
      onSelection: (tool) => selected = tool,
    );

    expect(find.text('使用统计'), findsOneWidget);
    expect(find.text('用量统计'), findsNothing);
    final diagnostics = find.byKey(const ValueKey(WorkerTool.diagnostics));
    await tester.ensureVisible(diagnostics);
    await tester.pump();
    await tester.tap(diagnostics);
    await tester.pumpAndSettle();

    expect(selected, WorkerTool.diagnostics);
  });
}
