import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../controller.dart';
import '../strings.dart';

const appVersion = '0.2.0';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final trusted = c.trust.devices;
    return ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: [
      ListTile(
        leading: const Icon(Icons.badge_outlined),
        title: const Text(S.deviceName),
        subtitle: Text(c.deviceName),
        onTap: () async {
          final ctl = TextEditingController(text: c.deviceName);
          final v = await showDialog<String>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text(S.deviceName),
              content: TextField(controller: ctl, autofocus: true, maxLength: 60),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text(S.cancel)),
                FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('OK')),
              ],
            ),
          );
          if (v != null) await c.setDeviceName(v);
        },
      ),
      SwitchListTile(
        secondary: const Icon(Icons.visibility_outlined),
        title: const Text(S.visibility),
        value: c.settings.visible,
        onChanged: c.setVisible,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.verified_user_outlined),
        title: const Text(S.autoReceive),
        value: c.settings.autoReceive,
        onChanged: c.setAutoReceive,
      ),
      ListTile(
        leading: const Icon(Icons.folder_open),
        title: const Text(S.receiveFolder),
        subtitle: Text(c.receiveDirectory),
        onTap: Platform.isMacOS
            ? () async {
                final uri = await FilePicker.pickDirectory(dialogTitle: S.receiveFolder);
                if (uri != null && uri.scheme == 'file') c.setReceiveDirectory(uri.toFilePath());
              }
            : null,
      ),
      ListTile(
        leading: const Icon(Icons.fingerprint),
        title: const Text('Mon empreinte'),
        subtitle: Text(c.identity.displayFingerprint),
      ),
      const Divider(),
      const ListTile(title: Text(S.trustedDevices)),
      if (trusted.isEmpty) const ListTile(subtitle: Text('Aucun appareil approuvé.')),
      for (final t in trusted)
        ListTile(
          leading: Icon(t.platform == 'macos' ? Icons.laptop_mac : Icons.phone_android),
          title: Text(t.name),
          subtitle: Text('Approuvé le ${t.approvedAt.day}/${t.approvedAt.month}/${t.approvedAt.year}'),
          trailing: Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
            Tooltip(
              message: 'Réception automatique',
              child: Switch(value: t.autoAccept, onChanged: (v) => c.setDeviceAutoAccept(t.deviceId, v)),
            ),
            TextButton(onPressed: () => c.revoke(t.deviceId), child: const Text(S.revoke)),
          ]),
        ),
      const Divider(),
      const ExpansionTile(
        leading: Icon(Icons.help_outline),
        title: Text(S.networkHelp),
        childrenPadding: EdgeInsets.all(16),
        children: [
          Text("• Les deux appareils doivent être sur le même réseau Wi-Fi et avoir Portal ouvert.\n"
              "• Les réseaux invités, l'« isolation des clients », certains VPN et pare-feu empêchent "
              'la découverte ou le transfert. Portal ne contourne pas ces protections.\n'
              "• Sur Mac, autorisez Portal dans Réglages Système > Confidentialité > Réseau local.\n"
              '• Internet n’est pas nécessaire.'),
        ],
      ),
      const ListTile(leading: Icon(Icons.info_outline), title: Text(S.version), subtitle: Text(appVersion)),
    ]);
  }
}
