import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import '../../core/discovery/discovery.dart';
import '../../core/transfer/client.dart';
import '../controller.dart';
import '../strings.dart';
import 'consent_dialog.dart';
import 'history_page.dart';
import 'settings_page.dart';
import 'transfers.dart';

class PortalShell extends StatefulWidget {
  const PortalShell({super.key, required this.controller});
  final AppController controller;

  @override
  State<PortalShell> createState() => _PortalShellState();
}

class _PortalShellState extends State<PortalShell> {
  int _tab = 0;
  bool _dialogOpen = false;
  StreamSubscription<dynamic>? _shareSub;

  AppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_onChange);
    if (Platform.isAndroid) {
      // Partager > Portal (ACTION_SEND / ACTION_SEND_MULTIPLE).
      ReceiveSharingIntent.instance.getInitialMedia().then(_onShared);
      _shareSub = ReceiveSharingIntent.instance.getMediaStream().listen(_onShared);
    }
  }

  @override
  void dispose() {
    c.removeListener(_onChange);
    _shareSub?.cancel();
    super.dispose();
  }

  void _onChange() {
    if (!mounted) return;
    setState(() {});
    _maybeShowConsent();
  }

  Future<void> _maybeShowConsent() async {
    if (_dialogOpen || c.consentQueue.isEmpty) return;
    final req = c.consentQueue.first;
    _dialogOpen = true;
    final d = await showConsentDialog(context, req, c);
    c.answer(req, d);
    _dialogOpen = false;
    if (mounted) _maybeShowConsent();
  }

  void _onShared(List<SharedMediaFile> files) {
    if (files.isEmpty) return;
    final local = files.map((f) => LocalFile(f.path)).toList();
    ReceiveSharingIntent.instance.reset();
    _chooseRecipient(local);
  }

  Future<void> _pickAndSend([DiscoveredDevice? target]) async {
    final picked = await FilePicker.pickFiles(dialogTitle: S.sendFiles);
    if (picked.isEmpty) return;
    final files = [
      for (final f in picked)
        f.path != null
            ? LocalFile(f.path!, displayName: f.name)
            : LocalFile.source(name: f.name, length: f.xFile.length, openRead: () => f.xFile.openRead())
    ];
    await _chooseRecipient(files, target);
  }

  Future<void> _chooseRecipient(List<LocalFile> files, [DiscoveredDevice? target]) async {
    final device = target ??
        await showModalBottomSheet<DiscoveredDevice>(
          context: context,
          showDragHandle: true,
          builder: (ctx) => _RecipientSheet(controller: c, files: files),
        );
    if (device != null) {
      c.send(device, files);
      setState(() => _tab = 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      _HomePage(controller: c, onPick: _pickAndSend, onDrop: _chooseRecipient),
      HistoryPage(controller: c, receivedOnly: true),
      HistoryPage(controller: c),
      SettingsPage(controller: c),
    ];
    const dest = [
      (Icons.home_outlined, Icons.home, S.home),
      (Icons.folder_outlined, Icons.folder, S.files),
      (Icons.history_outlined, Icons.history, S.history),
      (Icons.settings_outlined, Icons.settings, S.settings),
    ];
    final wide = MediaQuery.sizeOf(context).width >= 720;
    final body = SafeArea(child: pages[_tab]);
    if (wide) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            labelType: NavigationRailLabelType.all,
            leading: const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text(S.appName, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
            ),
            destinations: [
              for (final d in dest)
                NavigationRailDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: Text(d.$3)),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: body),
        ]),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text(S.appName)),
      body: body,
      floatingActionButton: _tab == 0
          ? FloatingActionButton.extended(
              onPressed: _pickAndSend,
              icon: const Icon(Icons.upload_file),
              label: const Text(S.sendFiles),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          for (final d in dest) NavigationDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: d.$3),
        ],
      ),
    );
  }
}

class _HomePage extends StatefulWidget {
  const _HomePage({required this.controller, required this.onPick, required this.onDrop});
  final AppController controller;
  final Future<void> Function([DiscoveredDevice?]) onPick;
  final Future<void> Function(List<LocalFile>, [DiscoveredDevice?]) onDrop;

  @override
  State<_HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<_HomePage> {
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (c.networkError != null)
          Card(
            color: theme.colorScheme.errorContainer,
            child: ListTile(
              leading: const Icon(Icons.wifi_off),
              title: Text(c.networkError!),
              trailing: TextButton(onPressed: c.startNetwork, child: const Text('Réessayer')),
            ),
          ),
        if (Platform.isMacOS)
          DropTarget(
            onDragEntered: (_) => setState(() => _dragging = true),
            onDragExited: (_) => setState(() => _dragging = false),
            onDragDone: (d) {
              setState(() => _dragging = false);
              final files = d.files
                  .where((f) => f.path.isNotEmpty && FileSystemEntity.isFileSync(f.path))
                  .map((f) => LocalFile(f.path))
                  .toList();
              if (files.isNotEmpty) widget.onDrop(files);
            },
            child: Semantics(
              button: true,
              label: '${S.dropHere}, ${S.orChoose}',
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => widget.onPick(),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  height: 180,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                        color: _dragging ? theme.colorScheme.primary : theme.colorScheme.outlineVariant,
                        width: _dragging ? 3 : 1.5),
                    color: _dragging ? theme.colorScheme.primaryContainer : null,
                  ),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(Icons.file_download_outlined, size: 48, color: theme.colorScheme.primary),
                    const SizedBox(height: 8),
                    Text(S.dropHere, style: theme.textTheme.titleMedium),
                    Text(S.orChoose, style: theme.textTheme.bodySmall),
                  ]),
                ),
              ),
            ),
          ),
        const SizedBox(height: 16),
        Row(children: [
          Text(S.devices, style: theme.textTheme.titleMedium),
          const Spacer(),
          if (!c.settings.visible)
            const Chip(avatar: Icon(Icons.visibility_off, size: 16), label: Text('Invisible')),
        ]),
        const SizedBox(height: 8),
        if (c.devices.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Row(children: [
                  SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                  SizedBox(width: 12),
                  Expanded(child: Text(S.searching)),
                ]),
                const SizedBox(height: 8),
                Text(S.noDevicesHelp, style: theme.textTheme.bodySmall),
              ]),
            ),
          )
        else
          for (final d in c.devices)
            Card(
              child: ListTile(
                minVerticalPadding: 12,
                leading: Icon(d.platform == 'macos' ? Icons.laptop_mac : Icons.phone_android),
                title: Text(d.name),
                subtitle: Text(
                    '${d.platform == 'macos' ? 'Mac' : 'Android'} · ${c.trust[d.deviceId] != null ? 'Approuvé' : 'Non approuvé'}'),
                trailing: const Icon(Icons.send),
                onTap: () => widget.onPick(d),
              ),
            ),
        const SizedBox(height: 16),
        TransfersSection(controller: c),
        const SizedBox(height: 80),
      ],
    );
  }
}

class _RecipientSheet extends StatelessWidget {
  const _RecipientSheet({required this.controller, required this.files});
  final AppController controller;
  final List<LocalFile> files;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('${S.chooseRecipient} · ${files.length} fichier(s)',
                  style: Theme.of(context).textTheme.titleMedium),
            ),
            if (controller.devices.isEmpty)
              const Padding(padding: EdgeInsets.all(16), child: Text(S.searching)),
            for (final d in controller.devices)
              ListTile(
                leading: Icon(d.platform == 'macos' ? Icons.laptop_mac : Icons.phone_android),
                title: Text(d.name),
                onTap: () => Navigator.pop(context, d),
              ),
            const SizedBox(height: 16),
          ]),
        ),
      );
}
