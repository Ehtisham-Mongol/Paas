import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../app_controller.dart';
import 'chat_screen.dart';
import 'motion.dart';
import 'theme.dart';

/// Looks for receivers when sending, or waits to be found when receiving.
class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen(this.app, {required this.sending, super.key});
  final AppController app;
  final bool sending;
  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends State<DiscoverScreen> {
  String? _chosen;
  bool _left = false;
  AppController get app => widget.app;
  Color get _ground => widget.sending ? Palette.peacock : Palette.marigold;
  Color get _ink => widget.sending ? Colors.white : Palette.ink;

  @override
  void initState() {
    super.initState();
    app.addListener(_onChange);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => app.startFinding(
        widget.sending ? Finding.send : Finding.receive,
        this,
      ),
    );
  }

  @override
  void dispose() {
    app.removeListener(_onChange);
    scheduleMicrotask(() => app.stopFinding(this));
    super.dispose();
  }

  void _onChange() {
    if (app.link == LinkState.idle) _chosen = null;
    if (!app.isConnected || _left || !mounted) return;
    _left = true;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => ChatScreen(app, app.peerId!)),
      (r) => r.isFirst,
    );
  }

  void _connect(NearbyPhone p) {
    _chosen = p.shortId;
    unawaited(app.connectTo(p));
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: Theme.of(context).copyWith(
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: _ink,
          foregroundColor: _ground,
          minimumSize: const Size(64, 48),
        ),
      ),
    ),
    child: Scaffold(
      backgroundColor: _ground,
      appBar: AppBar(
        backgroundColor: _ground,
        foregroundColor: _ink,
        title: Text(widget.sending ? 'Send' : 'Receive'),
      ),
      body: SafeArea(
        child: DefaultTextStyle.merge(
          style: TextStyle(color: _ink),
          child: ListenableBuilder(
            listenable: app,
            builder: (context, _) => Column(
              children: [
                Expanded(child: _field(context)),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 250),
                    child: _message(context),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _field(BuildContext context) {
    final phones = widget.sending
        ? (app.nearby.values.toList()
            ..sort((a, b) => a.shortId.compareTo(b.shortId)))
        : <NearbyPhone>[];
    final busy = app.link == LinkState.connecting;
    return LayoutBuilder(
      builder: (context, box) {
        const w = 112.0, h = 104.0;
        final cx = box.maxWidth / 2, cy = box.maxHeight / 2;
        final rx = max(0.0, min(cx - w / 2 - 4, 170.0));
        final ry = max(0.0, min(cy - h / 2 - 4, 210.0));
        final shown = phones.take(6).toList();
        return Stack(
          children: [
            if (app.ready || !app.started)
              Positioned.fill(
                child: SignalRings(
                  color: _ink,
                  outward: widget.sending,
                  innerRadius: 44,
                ),
              ),
            Align(
              child: Container(
                width: 88,
                height: 88,
                decoration: BoxDecoration(color: _ink, shape: BoxShape.circle),
                child: Icon(
                  widget.sending
                      ? Icons.arrow_upward_rounded
                      : Icons.arrow_downward_rounded,
                  size: 44,
                  color: _ground,
                ),
              ),
            ),
            for (final (n, p) in shown.indexed)
              () {
                final angle = -pi / 2 + .5 + n * 2 * pi / max(shown.length, 3);
                final chosen = busy && _chosen == p.shortId;
                // The chosen phone moves next to this one while connecting.
                final pull = chosen ? .62 : 1.0;
                return AnimatedPositioned(
                  key: ValueKey(p.shortId),
                  duration: const Duration(milliseconds: 450),
                  curve: Curves.easeInOutCubic,
                  width: w,
                  height: h,
                  left: cx - w / 2 + cos(angle) * rx * pull,
                  top: cy - h / 2 + sin(angle) * ry * pull,
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 250),
                    opacity: busy && !chosen ? .25 : 1,
                    child: _Phone(
                      p.name,
                      ink: _ink,
                      ground: _ground,
                      onTap: busy ? null : () => _connect(p),
                    ),
                  ),
                );
              }(),
            if (phones.length > 6)
              Align(
                alignment: Alignment.bottomCenter,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final p in phones.skip(6))
                        Padding(
                          padding: const EdgeInsets.all(4),
                          child: ActionChip(
                            label: Text(p.name),
                            onPressed: busy ? null : () => _connect(p),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _message(BuildContext context) {
    Widget say(String title, String detail, [String? action, VoidCallback? go]) =>
        SizedBox(
          key: ValueKey(title),
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  color: _ink,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(detail),
              if (action != null) ...[
                const SizedBox(height: 14),
                FilledButton(onPressed: go, child: Text(action)),
              ],
            ],
          ),
        );
    void fix() => app.refresh(ask: true);
    if (!app.permitted) {
      return say(
        'Permission needed',
        'Allow nearby devices so phones can find each other. If nothing appears, allow it in the phone\'s app settings.',
        'Allow',
        fix,
      );
    }
    if (app.started && !app.bluetoothOn) {
      return say(
        'Bluetooth is off',
        'Phones find each other over Bluetooth.',
        'Turn on Bluetooth',
        fix,
      );
    }
    if (!app.locationOn) {
      return say(
        'Location is off',
        'This version of Android needs it to find nearby phones.',
        'Turn on location',
        () => app.bridge.call<void>('openLocationSettings'),
      );
    }
    if (app.problem case final p?) {
      return say('Something went wrong', p, 'Try again', fix);
    }
    if (app.link == LinkState.connecting) {
      return say(
        'Connecting',
        'If your phone asks to join a Wi-Fi network, tap Connect.',
      );
    }
    if (app.started && !app.wifiOn) {
      return say(
        'Wi-Fi is off',
        'Turn it on for fast transfers. No internet is used.',
        'Turn on Wi-Fi',
        () => app.bridge.call<void>('openWifiSettings'),
      );
    }
    if (!widget.sending) {
      return say(
        'Ready to receive',
        app.started
            ? 'On the other phone, tap Send and pick "${app.myName}".'
            : 'On the other phone, tap Send.',
      );
    }
    return app.nearby.isEmpty
        ? say(
            'Looking for phones',
            'On the other phone, open Offline Share and tap Receive.',
          )
        : say('Tap a phone to send', 'You will both check a short code first.');
  }
}

class _Phone extends StatelessWidget {
  const _Phone(
    this.name, {
    required this.ink,
    required this.ground,
    required this.onTap,
  });
  final String name;
  final Color ink, ground;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: stillMotion(context) ? 1 : 0, end: 1),
    duration: const Duration(milliseconds: 600),
    curve: Curves.elasticOut,
    builder: (_, v, child) => Transform.scale(scale: v, child: child),
    child: Semantics(
      button: true,
      label: 'Send to $name',
      excludeSemantics: true,
      child: InkResponse(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircleAvatar(
              radius: 30,
              backgroundColor: ink,
              child: Icon(Icons.smartphone, color: ground, size: 30),
            ),
            const SizedBox(height: 6),
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: ink, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
