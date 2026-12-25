import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import 'chat_screen.dart';
import 'home_screen.dart' show obstacle;
import 'logo.dart';
import 'motion.dart';
import 'theme.dart';

/// Finds phones nearby and can be found by them, both at once.
class FindScreen extends StatefulWidget {
  const FindScreen(this.app, {super.key});
  final AppController app;
  @override
  State<FindScreen> createState() => _FindScreenState();
}

class _FindScreenState extends State<FindScreen> {
  String? _chosen;
  bool _left = false;
  late bool _wasConnected = app.isConnected;
  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    app
      ..choosing.add(this)
      ..addListener(_onChange);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => app.startFinding(Finding.both, this),
    );
  }

  @override
  void dispose() {
    app
      ..choosing.remove(this)
      ..removeListener(_onChange);
    scheduleMicrotask(() => app.stopFinding(this));
    super.dispose();
  }

  void _onChange() {
    if (app.link == LinkState.idle) _chosen = null;
    // Only a connection made while looking leads on to its chat.
    if (!app.isConnected) _wasConnected = false;
    if (!app.isConnected || _wasConnected || _left || !mounted) return;
    // What was picked goes to the phone that was tapped, not to one that
    // happened to connect.
    final chosen = _chosen;
    if (app.hasShare && (chosen == null || !app.peerId!.startsWith(chosen))) {
      return;
    }
    _openChat();
  }

  void _openChat() {
    _left = true;
    final share = app.hasShare ? app.takeShared() : null;
    unawaited(
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: (_) => ChatScreen(app, app.peerId!, share: share),
        ),
        (r) => r.isFirst,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Find a phone')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: app,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          children: _content(context),
        ),
      ),
    ),
  );

  List<Widget> _content(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final c = PaasColors.of(context);
    final wall = obstacle(app);
    final busy = app.link == LinkState.connecting;
    final phones = app.nearby.values.toList()
      ..sort((a, b) => a.shortId.compareTo(b.shortId));
    Widget title(String s) => Text(
      s,
      style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
    );
    final mark = Align(
      alignment: Alignment.centerLeft,
      child: LinkMark(
        busy ? Nearness.close : Nearness.apart,
        height: 96,
        searching: wall == null && !busy && !app.isConnected,
      ),
    );
    if (app.isConnected) {
      final name = app.peerName(app.peerId!);
      return [
        const Align(
          alignment: Alignment.centerLeft,
          child: LinkMark(Nearness.together, height: 96),
        ),
        const SizedBox(height: 24),
        title('You are connected to $name'),
        const SizedBox(height: 8),
        const Text('Paas connects two phones at a time.'),
        const SizedBox(height: 16),
        if (app.hasShare) ...[
          FilledButton(
            onPressed: _openChat,
            child: Text('Send to $name', textAlign: TextAlign.center),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: app.disconnect,
            child: Text('Disconnect from $name', textAlign: TextAlign.center),
          ),
        ] else
          FilledButton(
            onPressed: app.disconnect,
            child: Text('Disconnect from $name', textAlign: TextAlign.center),
          ),
      ];
    }
    if (wall case (final words, final action, final go)) {
      return [
        mark,
        const SizedBox(height: 24),
        title('Not ready yet'),
        const SizedBox(height: 8),
        Text(words),
        const SizedBox(height: 16),
        FilledButton(onPressed: go, child: Text(action)),
        if (!app.permitted)
          TextButton(
            onPressed: () => app.bridge.call<void>('openAppSettings'),
            child: const Text('Nothing happens? Open app settings'),
          ),
      ];
    }
    return [
      mark,
      const SizedBox(height: 24),
      title(
        busy
            ? 'Connecting'
            : phones.isEmpty
            ? 'Looking for phones'
            : 'Tap a phone to connect',
      ),
      const SizedBox(height: 8),
      Text(
        busy
            ? 'New phones show a code first. Check that both codes match.'
            : 'Open Paas on the other phone and keep it close. '
                  'It sees this phone as "${app.started ? app.myName : ''}".',
      ),
      if (app.started && !app.wifiOn) ...[
        const SizedBox(height: 14),
        const Text('Turn on Wi-Fi for fast files. No internet is used.'),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () => app.bridge.call<void>('openWifiSettings'),
            child: const Text('Turn on Wi-Fi'),
          ),
        ),
      ],
      const SizedBox(height: 16),
      for (final p in phones)
        Arrive(
          key: ValueKey(p.shortId),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Material(
              color: c.ground,
              borderRadius: BorderRadius.circular(18),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: busy
                    ? null
                    : () {
                        _chosen = p.shortId;
                        unawaited(app.connectTo(p));
                      },
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      PhoneShape(
                        p.name,
                        outlined: true,
                        live: busy && _chosen == p.shortId,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          p.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: text.titleMedium,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
    ];
  }
}
