import 'package:material_ui/material_ui.dart';

import '../../core/identity/identity.dart';
import '../../core/protocol/models.dart';
import '../controller.dart';
import '../strings.dart';

/// First-reception consent: sender, number of files, total size, and the
/// three actions of the spec. Optional fingerprint comparison, no code.
Future<ConsentDecision> showConsentDialog(
    BuildContext context, ConsentRequest req, AppController c) async {
  final s = req.session;
  final names = s.offer.files.map((f) => f.name).toList();
  final result = await showDialog<ConsentDecision>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.download),
      title: Text(S.incomingTitle(s.offer.senderName)),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${names.length} fichier(s) · ${formatBytes(s.totalBytes)}'),
          const SizedBox(height: 8),
          for (final n in names.take(5)) Text('• $n', overflow: TextOverflow.ellipsis),
          if (names.length > 5) Text('… et ${names.length - 5} autre(s)'),
          const SizedBox(height: 16),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text("Vérifier l'empreinte (facultatif)"),
            children: [
              Text('${S.fingerprint} de ${s.offer.senderName} : ${formatDisplayFingerprint(s.peer.publicKey)}'),
              Text('Mon empreinte : ${c.identity.displayFingerprint}'),
              const SizedBox(height: 4),
              const Text("Comparez avec l'écran de l'autre appareil (Réglages).",
                  style: TextStyle(fontSize: 12)),
            ],
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, ConsentDecision.refuse), child: const Text(S.refuse)),
        TextButton(onPressed: () => Navigator.pop(ctx, ConsentDecision.acceptOnce), child: const Text(S.acceptOnce)),
        FilledButton(onPressed: () => Navigator.pop(ctx, ConsentDecision.alwaysAllow), child: const Text(S.alwaysAllow)),
      ],
    ),
  );
  return result ?? ConsentDecision.refuse;
}
