import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/models.dart';
import 'app_theme.dart';

enum ConflictAction { keepRemote, keepLocal, forkNewBranch }

class ConflictResolutionChoice {
  final ConflictAction action;
  final String? newBranchName;

  const ConflictResolutionChoice(this.action, {this.newBranchName});
}

/// Visual side-by-side conflict resolver showing local vs remote screenshots so saves are never lost.
class ConflictDialog extends StatefulWidget {
  final SyncConflict conflict;

  const ConflictDialog({super.key, required this.conflict});

  @override
  State<ConflictDialog> createState() => _ConflictDialogState();
}

class _ConflictDialogState extends State<ConflictDialog> {
  final _branchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    final ts = DateTime.now();
    _branchCtrl.text = 'offline-${ts.month}${ts.day}-${ts.hour}${ts.minute}';
  }

  @override
  void dispose() {
    _branchCtrl.dispose();
    super.dispose();
  }

  Widget _previewCard({
    required String title,
    required String subtitle,
    required Uint8List? screenshot,
    required Color accent,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: accent, width: 1.5),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: TextStyle(fontWeight: FontWeight.bold, color: accent)),
            const SizedBox(height: 4),
            Text(subtitle, style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 10),
            AspectRatio(
              aspectRatio: 240 / 160,
              child: Container(
                color: Colors.black,
                alignment: Alignment.center,
                child: screenshot != null
                    ? Image.memory(screenshot, fit: BoxFit.contain, filterQuality: FilterQuality.none)
                    : const Text('Nessuno screenshot', style: TextStyle(fontSize: 11, color: Colors.white54)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.conflict;
    return AlertDialog(
      title: Text('Conflitto sul ramo "${c.branchName}"'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Sono state rilevate modifiche su entrambi i dispositivi. Scegli come procedere senza perdere progressi:',
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  _previewCard(
                    title: 'Questo dispositivo',
                    subtitle: '${c.localSavBytes.length} B • ${c.localTimestamp.toLocal().toString().substring(0, 16)}',
                    screenshot: c.localScreenshotBytes,
                    accent: AppColors.accent,
                  ),
                  const SizedBox(width: 12),
                  _previewCard(
                    title: 'Cloud remoto',
                    subtitle: '${c.remoteHead.savSizeBytes} B • ${c.remoteHead.createdAt.toLocal().toString().substring(0, 16)}',
                    screenshot: c.remoteScreenshotBytes,
                    accent: AppColors.pinkHighlight,
                  ),
                ],
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _branchCtrl,
                decoration: const InputDecoration(
                  labelText: 'Nome nuovo ramo (se scegli "Tieni entrambi")',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.pop(context, const ConflictResolutionChoice(ConflictAction.keepRemote)),
          child: const Text('Usa Cloud'),
        ),
        OutlinedButton(
          onPressed: () => Navigator.pop(context, const ConflictResolutionChoice(ConflictAction.keepLocal)),
          child: const Text('Usa Locale'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(
            context,
            ConflictResolutionChoice(
              ConflictAction.forkNewBranch,
              newBranchName: _branchCtrl.text.trim().isEmpty ? 'offline-branch' : _branchCtrl.text.trim(),
            ),
          ),
          icon: const Icon(Icons.call_split),
          label: const Text('Tieni Entrambi (Nuovo Branch)'),
        ),
      ],
    );
  }
}
