import 'package:material_ui/material_ui.dart';
import 'package:open_filex/open_filex.dart';

import '../../core/protocol/models.dart';
import '../../core/transfer/client.dart';
import '../controller.dart';
import '../strings.dart';

class TransfersSection extends StatelessWidget {
  const TransfersSection({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final inbound = c.inbound.values.where((s) => s.state != TransferState.pending).toList().reversed;
    if (c.outgoing.isEmpty && inbound.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Text(S.transfers, style: Theme.of(context).textTheme.titleMedium),
        const Spacer(),
        TextButton(onPressed: c.clearFinishedTransfers, child: const Text('Effacer les terminés')),
      ]),
      for (final o in c.outgoing) _OutgoingTile(item: o),
      for (final s in inbound)
        Card(
          child: ListTile(
            leading: const Icon(Icons.call_received),
            title: Text('De ${s.offer.senderName} · ${s.files.length} fichier(s)'),
            subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (!s.isFinal)
                LinearProgressIndicator(value: s.totalBytes == 0 ? null : s.bytesReceived / s.totalBytes),
              Text(_inboundLabel(s.state, s.error, s.bytesReceived, s.totalBytes)),
            ]),
            trailing: s.isFinal
                ? (s.state == TransferState.completed && s.files.first.savedPath != null
                    ? IconButton(
                        tooltip: 'Ouvrir',
                        icon: const Icon(Icons.open_in_new),
                        onPressed: () => OpenFilex.open(s.files.first.savedPath!))
                    : null)
                : IconButton(
                    tooltip: S.cancel, icon: const Icon(Icons.close), onPressed: () => c.cancelInbound(s.id)),
          ),
        ),
    ]);
  }

  static String _inboundLabel(TransferState st, String? err, int done, int total) => switch (st) {
        TransferState.completed => 'Reçu et vérifié (SHA-256) · ${formatBytes(total)}',
        TransferState.cancelled => 'Annulé',
        TransferState.failed => S.errorMessage(err),
        TransferState.refused => 'Refusé',
        TransferState.verifying => 'Vérification…',
        _ => '${formatBytes(done)} / ${formatBytes(total)}',
      };
}

class _OutgoingTile extends StatelessWidget {
  const _OutgoingTile({required this.item});
  final OutgoingItem item;

  @override
  Widget build(BuildContext context) {
    final s = item.last ?? item.transfer.snapshot;
    final active = !{OutgoingPhase.completed, OutgoingPhase.failed, OutgoingPhase.refused, OutgoingPhase.cancelled}
        .contains(s.phase);
    final names = item.transfer.files.map((f) => f.name).join(', ');
    return Card(
      child: ListTile(
        leading: const Icon(Icons.call_made),
        title: Text('Vers ${item.device.name}', overflow: TextOverflow.ellipsis),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(names, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (active) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(value: s.phase == OutgoingPhase.sending ? s.fraction : null),
          ],
          Text(_label(s)),
        ]),
        trailing: active
            ? IconButton(tooltip: S.cancel, icon: const Icon(Icons.close), onPressed: item.transfer.cancel)
            : Icon(s.phase == OutgoingPhase.completed ? Icons.check_circle : Icons.error_outline,
                semanticLabel: s.phase.name),
      ),
    );
  }

  static String _label(OutgoingProgress s) => switch (s.phase) {
        OutgoingPhase.preparing => 'Préparation (calcul SHA-256)…',
        OutgoingPhase.connecting => 'Connexion sécurisée…',
        OutgoingPhase.waitingForConsent => "En attente d'acceptation…",
        OutgoingPhase.sending => [
            '${(s.fraction * 100).toStringAsFixed(0)} %',
            '${formatBytes(s.bytesSent)} / ${formatBytes(s.totalBytes)}',
            if (s.rate != null) '${formatBytes(s.rate!)}/s',
            if (s.eta != null) 'reste ${_fmt(s.eta!)}',
          ].join(' · '),
        OutgoingPhase.verifying => 'Vérification…',
        OutgoingPhase.completed => 'Envoyé et vérifié · ${formatBytes(s.totalBytes)}',
        OutgoingPhase.refused => S.errorMessage(s.error ?? 'refused'),
        OutgoingPhase.cancelled => 'Annulé',
        OutgoingPhase.failed => '${S.errorMessage(s.error)}\nCode : ${s.error}${s.errorDetail == null ? '' : ' (${s.errorDetail})'}',
      };

  static String _fmt(Duration d) =>
      d.inMinutes > 0 ? '${d.inMinutes} min ${d.inSeconds % 60} s' : '${d.inSeconds} s';
}
