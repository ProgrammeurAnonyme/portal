import 'package:material_ui/material_ui.dart';
import 'package:open_filex/open_filex.dart';

import '../../core/storage/history.dart';
import '../controller.dart';
import '../strings.dart';

/// History (F06) and, with [receivedOnly], the "Fichiers" inbox.
class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.controller, this.receivedOnly = false});
  final AppController controller;
  final bool receivedOnly;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  String _search = '';
  late Future<List<HistoryEntry>> _items;

  @override
  void initState() {
    super.initState();
    _reload();
    widget.controller.addListener(_reload);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_reload);
    super.dispose();
  }

  void _reload() {
    if (!mounted) return;
    setState(() => _items = widget.controller.history.list(search: _search).then((l) => widget.receivedOnly
        ? l.where((e) => e.direction == Direction.received && e.state == 'completed').toList()
        : l));
  }

  @override
  Widget build(BuildContext context) => Column(children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            Expanded(
              child: TextField(
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Rechercher par nom'),
                onChanged: (v) {
                  _search = v;
                  _reload();
                },
              ),
            ),
            if (!widget.receivedOnly)
              IconButton(
                tooltip: S.clearHistory,
                icon: const Icon(Icons.delete_sweep_outlined),
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text(S.clearHistory),
                      content: const Text(S.clearHistoryHelp),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text(S.cancel)),
                        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Effacer')),
                      ],
                    ),
                  );
                  if (ok == true) {
                    await widget.controller.history.clear();
                    _reload();
                  }
                },
              ),
          ]),
        ),
        Expanded(
          child: FutureBuilder<List<HistoryEntry>>(
            future: _items,
            builder: (context, snap) {
              final items = snap.data ?? const [];
              if (items.isEmpty) {
                return Center(child: Text(widget.receivedOnly ? 'Aucun fichier reçu' : 'Historique vide'));
              }
              return ListView.builder(
                itemCount: items.length,
                itemBuilder: (context, i) {
                  final e = items[i];
                  final sent = e.direction == Direction.sent;
                  return ListTile(
                    leading: Icon(sent ? Icons.call_made : Icons.call_received,
                        semanticLabel: sent ? 'Envoyé' : 'Reçu'),
                    title: Text(e.fileName, overflow: TextOverflow.ellipsis),
                    subtitle: Text([
                      '${sent ? 'Vers' : 'De'} ${e.deviceName}',
                      _date(e.date),
                      if (e.size > 0) formatBytes(e.size),
                      _state(e.state),
                    ].join(' · ')),
                    onTap: e.path == null ? null : () => OpenFilex.open(e.path!),
                  );
                },
              );
            },
          ),
        ),
      ]);

  static String _date(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year} '
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  static String _state(String s) => switch (s) {
        'completed' => 'Terminé',
        'cancelled' => 'Annulé',
        'refused' => 'Refusé',
        'failed' => 'Échoué',
        _ => s,
      };
}
