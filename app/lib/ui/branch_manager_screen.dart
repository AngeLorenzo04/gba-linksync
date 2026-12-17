import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/api_client.dart';
import '../services/sync_service.dart';
import 'app_theme.dart';

/// Git-style Save Time Machine & Branch Manager with responsive split desktop / mobile UI.
class BranchManagerScreen extends StatefulWidget {
  final AuthSession? session;
  final LocalRomEntry rom;
  final ApiClient api;
  final SyncService syncService;

  const BranchManagerScreen({
    super.key,
    required this.session,
    required this.rom,
    required this.api,
    required this.syncService,
  });

  @override
  State<BranchManagerScreen> createState() => _BranchManagerScreenState();
}

class _BranchManagerScreenState extends State<BranchManagerScreen> {
  List<BranchInfo> _branches = [];
  BranchInfo? _selectedBranch;
  List<SaveRevisionInfo> _revisions = [];
  final Map<String, Uint8List?> _thumbs = {};
  bool _loading = true;
  bool _loadingRevs = false;
  String? _error;

  static const _quickBranchPresets = [
    'Prima della Lega',
    'Run Nuzlocke',
    'Boss Fight',
    'Sperimentale',
  ];

  @override
  void initState() {
    super.initState();
    _loadBranches();
  }

  Future<void> _loadBranches() async {
    final session = widget.session;
    if (session == null) {
      setState(() {
        _loading = false;
        _error = 'Accedi al server di sync per gestire i Branch cloud e la Time Machine.';
      });
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await widget.syncService.ensureGameRegistered(session, widget.rom);
      final list = await widget.api.listBranches(session, widget.rom.romSha256);
      BranchInfo? active;
      for (final b in list) {
        if (b.id == widget.rom.activeBranchId || b.name == widget.rom.activeBranchName) {
          active = b;
          break;
        }
      }
      active ??= list.isNotEmpty ? list.first : null;
      if (!mounted) return;
      setState(() {
        _branches = list;
        _selectedBranch = active;
      });
      if (active != null) {
        await _loadRevisions(active);
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Impossibile caricare i branch: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadRevisions(BranchInfo branch) async {
    final session = widget.session;
    if (session == null) return;
    setState(() {
      _selectedBranch = branch;
      _loadingRevs = true;
    });
    try {
      final revs = await widget.api.listRevisions(session, widget.rom.romSha256, branch.id);
      if (!mounted) return;
      setState(() {
        _revisions = revs;
        _loadingRevs = false;
      });
      for (final r in revs.take(12)) {
        if (r.hasScreenshot && !_thumbs.containsKey(r.id)) {
          final bytes = await widget.api.downloadScreenshot(session, r.id);
          if (mounted) setState(() => _thumbs[r.id] = bytes);
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loadingRevs = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Errore revisioni: $e')));
      }
    }
  }

  Future<void> _createBranch({String? fromRevisionId, String? sourceLabel}) async {
    final session = widget.session;
    if (session == null) return;

    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.call_split, color: AppColors.accent),
            SizedBox(width: 8),
            Text('Crea nuovo Branch'),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (sourceLabel != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    'Punto di diramazione: $sourceLabel',
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ),
              TextField(
                controller: ctrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Nome del ramo',
                  hintText: 'es. Prima della Lega',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              const Text('Suggerimenti rapidi:', style: TextStyle(fontSize: 12, color: Colors.white60)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _quickBranchPresets
                    .map((preset) => ActionChip(
                          label: Text(preset, style: const TextStyle(fontSize: 12)),
                          onPressed: () => ctrl.text = preset,
                        ))
                    .toList(),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            icon: const Icon(Icons.check),
            label: const Text('Crea Branch'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;

    try {
      final created = await widget.api.createBranch(
        session: session,
        romSha256: widget.rom.romSha256,
        name: name,
        fromRevisionId: fromRevisionId,
      );
      await _loadBranches();
      await _loadRevisions(created);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Branch "$name" creato!')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Errore: $e')));
      }
    }
  }

  Future<void> _activateBranch(BranchInfo branch) async {
    final session = widget.session;
    if (session == null) return;
    try {
      await widget.syncService.pullBranchHead(session, widget.rom, branch);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Passato al ramo "${branch.name}"!')),
        );
        Navigator.pop(context, branch);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Errore switch: $e')));
      }
    }
  }

  Future<void> _restoreRevisionHere(SaveRevisionInfo rev) async {
    final session = widget.session;
    final branch = _selectedBranch;
    if (session == null || branch == null) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ripristinare questa revisione?'),
        content: Text(
          'Verrà creato un nuovo salvataggio in testa al ramo "${branch.name}" '
          'con i dati di questo punto nel tempo (lo storico precedente rimane intatto).',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Ripristina')),
        ],
      ),
    );
    if (confirm != true) return;

    try {
      final savBytes = await widget.api.downloadSav(session, rev.id);
      final thumbBytes = _thumbs[rev.id];
      final restored = await widget.api.pushRevision(
        session: session,
        romSha256: widget.rom.romSha256,
        branchId: branch.id,
        savBytes: savBytes,
        screenshotPng: thumbBytes,
        expectedHeadRevisionId: branch.headRevisionId,
        note: 'Ripristino da ${_formatRelative(rev.createdAt)}',
      );
      await widget.syncService.pullBranchHead(
        session,
        widget.rom,
        BranchInfo(
          id: branch.id,
          gameId: branch.gameId,
          name: branch.name,
          headRevisionId: restored.id,
          createdAt: branch.createdAt,
        ),
      );
      await _loadBranches();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Revisione ripristinata in testa al ramo!')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Errore ripristino: $e')));
      }
    }
  }

  void _previewScreenshotFull(Uint8List png, String title) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              SizedBox(
                width: 480,
                child: AspectRatio(
                  aspectRatio: 240 / 160,
                  child: Image.memory(png, fit: BoxFit.contain, filterQuality: FilterQuality.none),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatRelative(DateTime dt) {
    final diff = DateTime.now().difference(dt.toLocal());
    if (diff.inSeconds < 60) return 'Pochi secondi fa';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min fa';
    if (diff.inHours < 24) return '${diff.inHours} ore fa';
    final l = dt.toLocal();
    return '${l.day.toString().padLeft(2, '0')}/${l.month.toString().padLeft(2, '0')} '
        '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  }

  Widget _buildBranchesPanel() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Row(
            children: [
              const Icon(Icons.account_tree_outlined, size: 18, color: AppColors.accent),
              const SizedBox(width: 8),
              Text(
                'Branch (${_branches.length})',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
              const Spacer(),
              FilledButton.tonalIcon(
                onPressed: () => _createBranch(
                  fromRevisionId: _selectedBranch?.headRevisionId,
                  sourceLabel: _selectedBranch != null
                      ? 'Testa del ramo "${_selectedBranch!.name}"'
                      : 'Ramo vuoto',
                ),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Nuovo'),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
            itemCount: _branches.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (_, idx) {
              final b = _branches[idx];
              final isSelected = _selectedBranch?.id == b.id;
              final isActiveRomBranch =
                  b.id == widget.rom.activeBranchId || b.name == widget.rom.activeBranchName;
              return InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _loadRevisions(b),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: isSelected
                        ? AppColors.primary.withValues(alpha: 0.22)
                        : Colors.white.withValues(alpha: 0.04),
                    border: Border.all(
                      color: isSelected ? AppColors.accent : Colors.white12,
                      width: isSelected ? 1.5 : 1,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        b.name == 'main' ? Icons.commit : Icons.call_split,
                        color: isSelected ? AppColors.accent : Colors.white60,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    b.name,
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (isActiveRomBranch) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: AppColors.accent.withValues(alpha: 0.2),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: const Text(
                                      'ATTIVO',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                        color: AppColors.accent,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              b.headRevisionId == null
                                  ? 'Nessun salvataggio ancora'
                                  : 'HEAD: ${b.headRevisionId!.substring(0, 8)}',
                              style: const TextStyle(fontSize: 11, color: Colors.white54),
                            ),
                          ],
                        ),
                      ),
                      if (isSelected)
                        IconButton.filled(
                          tooltip: 'Attiva e gioca su "${b.name}"',
                          icon: const Icon(Icons.play_arrow),
                          onPressed: () => _activateBranch(b),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildTimelinePanel() {
    final branch = _selectedBranch;
    if (branch == null) {
      return const Center(child: Text('Seleziona un branch per vedere la cronologia.'));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.03),
            border: const Border(bottom: BorderSide(color: Colors.white12)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Time Machine • ${branch.name}',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                    ),
                    Text(
                      '${_revisions.length} salvataggi nella cronologia',
                      style: const TextStyle(fontSize: 12, color: Colors.white60),
                    ),
                  ],
                ),
              ),
              FilledButton.icon(
                onPressed: () => _activateBranch(branch),
                icon: const Icon(Icons.play_arrow),
                label: const Text('Usa questo ramo'),
              ),
            ],
          ),
        ),
        Expanded(
          child: _loadingRevs
              ? const Center(child: CircularProgressIndicator())
              : _revisions.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.history_toggle_off, size: 48, color: Colors.white30),
                            const SizedBox(height: 12),
                            Text(
                              'Nessun salvataggio ancora su "${branch.name}".\n'
                              'Avvia il gioco e salva dal menu interno: comparirà qui automaticamente!',
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white60),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.all(16),
                      itemCount: _revisions.length,
                      itemBuilder: (_, idx) {
                        final r = _revisions[idx];
                        final isHead = idx == 0;
                        final isLast = idx == _revisions.length - 1;
                        final thumb = _thumbs[r.id];
                        final label = r.note.isEmpty
                            ? 'Salvataggio #${_revisions.length - idx}'
                            : r.note;

                        return IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // Vertical Git graph track
                              SizedBox(
                                width: 28,
                                child: Column(
                                  children: [
                                    Container(
                                      width: 2,
                                      height: 14,
                                      color: isHead ? Colors.transparent : AppColors.accent.withValues(alpha: 0.4),
                                    ),
                                    Container(
                                      width: isHead ? 14 : 10,
                                      height: isHead ? 14 : 10,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: isHead ? AppColors.accent : Colors.transparent,
                                        border: Border.all(color: AppColors.accent, width: 2),
                                      ),
                                    ),
                                    Expanded(
                                      child: Container(
                                        width: 2,
                                        color: isLast ? Colors.transparent : AppColors.accent.withValues(alpha: 0.4),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              // Revision card
                              Expanded(
                                child: Card(
                                  margin: const EdgeInsets.only(bottom: 12),
                                  child: Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Row(
                                      crossAxisAlignment: CrossAxisAlignment.center,
                                      children: [
                                        GestureDetector(
                                          onTap: thumb != null
                                              ? () => _previewScreenshotFull(thumb, label)
                                              : null,
                                          child: ClipRRect(
                                            borderRadius: BorderRadius.circular(8),
                                            child: Container(
                                              width: 96,
                                              height: 64,
                                              color: Colors.black,
                                              alignment: Alignment.center,
                                              child: thumb != null
                                                  ? Image.memory(
                                                      thumb,
                                                      fit: BoxFit.cover,
                                                      filterQuality: FilterQuality.none,
                                                    )
                                                  : const Icon(Icons.save_outlined, color: Colors.white38),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 14),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  if (isHead)
                                                    Container(
                                                      margin: const EdgeInsets.only(right: 6),
                                                      padding: const EdgeInsets.symmetric(
                                                          horizontal: 6, vertical: 2),
                                                      decoration: BoxDecoration(
                                                        color: AppColors.accent.withValues(alpha: 0.2),
                                                        borderRadius: BorderRadius.circular(4),
                                                      ),
                                                      child: const Text(
                                                        'HEAD',
                                                        style: TextStyle(
                                                          fontSize: 10,
                                                          fontWeight: FontWeight.bold,
                                                          color: AppColors.accent,
                                                        ),
                                                      ),
                                                    ),
                                                  Flexible(
                                                    child: Text(
                                                      label,
                                                      style: const TextStyle(
                                                          fontWeight: FontWeight.bold, fontSize: 14),
                                                      overflow: TextOverflow.ellipsis,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              const SizedBox(height: 4),
                                              Text(
                                                '${_formatRelative(r.createdAt)} • ${(r.savSizeBytes / 1024).toStringAsFixed(0)} KB',
                                                style: const TextStyle(fontSize: 12, color: Colors.white60),
                                              ),
                                              const SizedBox(height: 8),
                                              Wrap(
                                                spacing: 8,
                                                runSpacing: 6,
                                                children: [
                                                  if (!isHead)
                                                    OutlinedButton.icon(
                                                      style: OutlinedButton.styleFrom(
                                                        visualDensity: VisualDensity.compact,
                                                      ),
                                                      onPressed: () => _restoreRevisionHere(r),
                                                      icon: const Icon(Icons.history, size: 15),
                                                      label: const Text('Ripristina qui'),
                                                    ),
                                                  OutlinedButton.icon(
                                                    style: OutlinedButton.styleFrom(
                                                      visualDensity: VisualDensity.compact,
                                                    ),
                                                    onPressed: () => _createBranch(
                                                      fromRevisionId: r.id,
                                                      sourceLabel: '$label (${_formatRelative(r.createdAt)})',
                                                    ),
                                                    icon: const Icon(Icons.call_split, size: 15),
                                                    label: const Text('Nuovo Branch da qui'),
                                                  ),
                                                ],
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.of(context).size.width >= 760;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.rom.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            Text(
              'Gestione Branch & Save Time Machine',
              style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Aggiorna',
            icon: const Icon(Icons.refresh),
            onPressed: _loadBranches,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.cloud_off, size: 48, color: Colors.white38),
                        const SizedBox(height: 12),
                        Text(_error!, textAlign: TextAlign.center),
                      ],
                    ),
                  ),
                )
              : isWide
                  ? Row(
                      children: [
                        SizedBox(
                          width: 300,
                          child: Container(
                            decoration: const BoxDecoration(
                              border: Border(right: BorderSide(color: Colors.white12)),
                            ),
                            child: _buildBranchesPanel(),
                          ),
                        ),
                        Expanded(child: _buildTimelinePanel()),
                      ],
                    )
                  : Column(
                      children: [
                        SizedBox(height: 220, child: _buildBranchesPanel()),
                        const Divider(height: 1),
                        Expanded(child: _buildTimelinePanel()),
                      ],
                    ),
    );
  }
}
