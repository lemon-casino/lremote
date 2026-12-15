import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/worker_toolbox.dart';
import '../theme.dart';
import 'sheet_shell.dart';

Future<WorkerTool?> showWorkerToolbox({
  required BuildContext context,
  required List<WorkerTool> tools,
}) {
  return showZrSheet<WorkerTool>(
    context: context,
    builder: (sheetContext) {
      final l10n = AppLocalizations.of(sheetContext)!;
      final theme = sheetContext.zt;
      final hasRemoteTools = tools.any(
        (tool) => tool != WorkerTool.diagnostics && tool != WorkerTool.proxy,
      );
      return SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
              child: Semantics(
                header: true,
                child: Text(
                  l10n.workerToolboxTitle,
                  style: TextStyle(
                    color: theme.textHi,
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                  ),
                ),
              ),
            ),
            if (!hasRemoteTools)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: Text(
                  l10n.workerToolboxUnavailable,
                  style: TextStyle(color: theme.textLo),
                ),
              ),
            for (final tool in tools) _toolTile(sheetContext, tool, l10n),
          ],
        ),
      );
    },
  );
}

Widget _toolTile(BuildContext context, WorkerTool tool, AppLocalizations l10n) {
  final (icon, label) = switch (tool) {
    WorkerTool.providers => (
      Icons.model_training_rounded,
      l10n.workerToolProviders,
    ),
    WorkerTool.usage => (Icons.query_stats_rounded, l10n.workerToolUsage),
    WorkerTool.automations => (
      Icons.auto_mode_rounded,
      l10n.workerToolAutomations,
    ),
    WorkerTool.settings => (Icons.tune_rounded, l10n.workerToolSettings),
    WorkerTool.git => (Icons.account_tree_outlined, l10n.workerToolGit),
    WorkerTool.resources => (
      Icons.extension_outlined,
      l10n.workerToolResources,
    ),
    WorkerTool.proxy => (Icons.alt_route_rounded, l10n.workerToolProxy),
    WorkerTool.diagnostics => (
      Icons.troubleshoot_outlined,
      l10n.workerToolDiagnostics,
    ),
  };
  final theme = context.zt;
  return ListTile(
    key: ValueKey(tool),
    contentPadding: const EdgeInsets.symmetric(horizontal: 20),
    leading: Icon(icon, color: theme.accent),
    title: Text(label, style: TextStyle(color: theme.textHi)),
    trailing: Icon(Icons.chevron_right_rounded, color: theme.textLo),
    onTap: () => Navigator.pop(context, tool),
  );
}
