import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../data/history.dart';
import 'chat_item_view.dart';
import 'chat_screen.dart';
import 'find_screen.dart';
import 'logo.dart';
import 'send_screen.dart';
import 'settings_screen.dart';
import 'theme.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen(this.app, {super.key});
  final AppController app;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      // Permissions are asked for by a button here, not out of nowhere.
      (_) => app.startFinding(Finding.both, this, ask: false),
    );
  }

  @override
  void dispose() {
    scheduleMicrotask(() => app.stopFinding(this));
    super.dispose();
  }

  void _open(Widget screen) => unawaited(
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen)),
  );

  void _chat(String peer) => _open(ChatScreen(app, peer));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app,
    builder: (context, _) {
      final last = <String, ChatItem>{}, moving = <String, ChatItem>{};
      for (final i in app.history.items) {
        if (i.deleted) continue;
        last[i.peer] = i;
        if (i.isFile && i.state == ItemState.active) moving[i.peer] = i;
      }
      final chats = app.history.peers.values.toList()
        ..sort((a, b) {
          final x = last[a.id]?.time, y = last[b.id]?.time;
          if (x == null || y == null) return x == y ? 0 : (x == null ? 1 : -1);
          return y.compareTo(x);
        });
      return Scaffold(
        appBar: AppBar(
          toolbarHeight: 68,
          titleSpacing: 18,
          title: Row(
            children: [
              const LinkMark(Nearness.together, height: 30),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'Paas',
                  style: Theme.of(context).textTheme.headlineMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          actions: [
            IconButton(
              tooltip: 'Settings',
              icon: const Icon(Icons.settings_outlined),
              onPressed: () => _open(SettingsScreen(app)),
            ),
            const SizedBox(width: 8),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.only(bottom: 16),
                  children: [
                    _NearPanel(app, chat: _chat, find: _find),
                    if (app.batteryHint) _BatteryHint(app),
                    if (chats.isEmpty)
                      const _FirstStep()
                    else
                      for (final p in chats)
                        _ChatRow(
                          p,
                          last: last[p.id],
                          moving: moving[p.id],
                          unread: app.unread(p.id),
                          live: app.isConnected && app.peerId == p.id,
                          onTap: () => _chat(p.id),
                        ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(54),
                    textStyle: Theme.of(context).textTheme.titleMedium,
                  ),
                  onPressed: () => _open(SendScreen(app)),
                  child: const Text('Send files'),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  void _find() => _open(FindScreen(app));
}

/// What keeps phones from finding each other, with the way out.
(String, String, VoidCallback)? obstacle(AppController app) {
  void fix() => app.refresh(ask: true);
  if (!app.permitted) {
    return (
      'Allow nearby devices, so phones can find each other.',
      'Allow',
      fix,
    );
  }
  if (!app.started) return null;
  if (!app.bluetoothOn) {
    return (
      'Bluetooth is off. Phones need it to find each other.',
      'Turn on',
      fix,
    );
  }
  if (!app.locationOn) {
    return (
      'Location is off. This version of Android needs it to find phones.',
      'Turn on',
      () => app.bridge.call<void>('openLocationSettings'),
    );
  }
  if (app.problem case final p?) return (p, 'Try again', fix);
  return null;
}

class _NearPanel extends StatelessWidget {
  const _NearPanel(this.app, {required this.chat, required this.find});
  final AppController app;
  final void Function(String peer) chat;
  final VoidCallback find;

  @override
  Widget build(BuildContext context) {
    final c = PaasColors.of(context);
    final text = Theme.of(context).textTheme;
    final peer = app.link == LinkState.idle ? null : app.peerId;
    final known = [
      for (final p in app.history.peers.values)
        if (p.id != peer)
          if (app.nearbyById(p.id) case final n?) (p, n),
    ];
    final wall = obstacle(app);
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 4, 14, 10),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: c.ground,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Near you',
            style: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
          if (wall case (final words, final action, final go)) ...[
            const SizedBox(height: 6),
            Text(words),
            const SizedBox(height: 10),
            FilledButton(onPressed: go, child: Text(action)),
          ] else ...[
            const SizedBox(height: 12),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (peer != null && app.history.peers.containsKey(peer))
                    _Near(
                      name: app.peerName(peer),
                      state: switch (app.link) {
                        LinkState.connected => 'Connected',
                        LinkState.connecting => 'Connecting',
                        _ => 'Looking',
                      },
                      mark: LinkMark(
                        nearnessOf(app.link),
                        height: 54,
                        letter: initial(app.peerName(peer)),
                      ),
                      onTap: () => chat(peer),
                    ),
                  for (final (p, n) in known)
                    _Near(
                      name: p.name,
                      state: 'Connect',
                      mark: PhoneShape(p.name, outlined: true, height: 54),
                      onTap: app.link == LinkState.connecting || app.isConnected
                          ? () => chat(p.id)
                          : () {
                              unawaited(app.connectTo(n));
                              chat(p.id);
                            },
                    ),
                  _Near(
                    name: 'New',
                    state: 'Find a phone',
                    mark: const PhoneShape(
                      '',
                      icon: Icons.add,
                      outlined: true,
                      height: 54,
                    ),
                    onTap: find,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Near extends StatelessWidget {
  const _Near({
    required this.name,
    required this.state,
    required this.mark,
    required this.onTap,
  });
  final String name, state;
  final Widget mark;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 72, maxWidth: 132),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Column(
            children: [
              mark,
              const SizedBox(height: 6),
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
              Text(
                state,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: PaasColors.of(context).muted),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _FirstStep extends StatelessWidget {
  const _FirstStep();
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Start your first chat',
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        const Text(
          'Open Paas on another phone close by, then tap New on either one. '
          'Messages and files go straight between the phones, without internet.',
        ),
      ],
    ),
  );
}

class _BatteryHint extends StatelessWidget {
  const _BatteryHint(this.app);
  final AppController app;
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.fromLTRB(14, 0, 14, 10),
    padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
    decoration: BoxDecoration(
      border: Border.all(color: PaasColors.of(context).line),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Android may cut your chats off to save battery. To stay connected '
          'with the app closed, set Paas to "Not optimized" or "Unrestricted".',
        ),
        Wrap(
          children: [
            TextButton(
              onPressed: () {
                app.closeBatteryHint();
                unawaited(app.openBatterySettings());
              },
              child: const Text('Open battery settings'),
            ),
            TextButton(
              onPressed: app.closeBatteryHint,
              child: const Text('Not now'),
            ),
          ],
        ),
      ],
    ),
  );
}

class _ChatRow extends StatelessWidget {
  const _ChatRow(
    this.peer, {
    required this.last,
    required this.moving,
    required this.unread,
    required this.live,
    required this.onTap,
  });
  final KnownPeer peer;
  final ChatItem? last, moving;
  final int unread;
  final bool live;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = PaasColors.of(context);
    final text = Theme.of(context).textTheme;
    final small = text.bodySmall?.copyWith(color: c.muted);
    final time = last?.time;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        child: Row(
          children: [
            PhoneShape(peer.name, live: live),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          peer.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (time != null)
                        Text(
                          daysBetween(time, DateTime.now()) == 0
                              ? clockText(time)
                              : dayText(time),
                          style: small,
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      if (moving == null && last != null && last!.mine) ...[
                        Ticks(last!, color: c.muted, seen: c.me),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(
                          moving != null
                              ? '${moving!.mine ? 'Sending' : 'Receiving'} ${moving!.text}'
                              : last?.summary ?? 'No messages yet',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: unread > 0
                              ? const TextStyle(fontWeight: FontWeight.w600)
                              : TextStyle(color: c.muted),
                        ),
                      ),
                      if (unread > 0)
                        Semantics(
                          label: '$unread unread',
                          excludeSemantics: true,
                          child: Container(
                            margin: const EdgeInsets.only(left: 8),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: PaasColors.lemon,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '$unread',
                              style: text.labelMedium?.copyWith(
                                color: PaasColors.onLemon,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (moving case final m? when m.size > 0) ...[
                    const SizedBox(height: 7),
                    TransferBar(
                      m.bytes / m.size,
                      color: Theme.of(context).colorScheme.primary,
                      track: c.line,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
