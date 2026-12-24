import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../data/history.dart';
import '../engine/connector.dart';
import '../link/bridge.dart';
import 'chat_item_view.dart';
import 'motion.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen(this.app, this.peer, {super.key});
  final AppController app;
  final String peer;
  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _text = TextEditingController();
  bool _recording = false;
  String? _playing;
  final _opened = DateTime.now();
  AppController get app => widget.app;
  Bridge get bridge => app.bridge;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => app.startFinding(Finding.both, this),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final (files, text) = app.takeShared();
      if (files.isNotEmpty) app.sendFiles(widget.peer, files);
      if (text != null) _text.text = text;
    });
  }

  @override
  void dispose() {
    if (_recording)
      unawaited(bridge.call<String>('voiceStop', {'keep': false}));
    if (_playing != null) unawaited(bridge.call<void>('voiceStopPlaying'));
    scheduleMicrotask(() => app.stopFinding(this));
    _text.dispose();
    super.dispose();
  }

  void _say(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(e is String ? e : errorText(e))));
  }

  Future<void> _guard(Future<void> Function() work) async {
    try {
      await work();
    } on Object catch (e) {
      _say(e);
    }
  }

  void _send() {
    final t = _text.text.trim();
    if (t.isEmpty) return;
    app.sendText(widget.peer, t);
    _text.clear();
  }

  Future<void> _pick({required bool images}) => _guard(() async {
    app.sendFiles(widget.peer, await bridge.pickFiles(images: images));
  });

  Future<void> _voice() => _guard(() async {
    if (!_recording) {
      final started = await bridge.call<bool>('voiceStart') ?? false;
      if (!mounted) return;
      setState(() => _recording = started);
      return;
    }
    setState(() => _recording = false);
    final path = await bridge.call<String>('voiceStop', {'keep': true});
    if (path == null) return _say('That voice message was too short');
    app.sendFiles(widget.peer, [
      PickedFile(
        path,
        path.split('/').last,
        await File(path).length(),
        'audio/mp4',
      ),
    ], kind: ItemKind.voice);
  });

  Future<void> _dropVoice() => _guard(() async {
    setState(() => _recording = false);
    await bridge.call<String>('voiceStop', {'keep': false});
  });

  Future<void> _open(ChatItem i) => _guard(() async {
    if (i.kind != ItemKind.voice) {
      return bridge.call<void>('openFile', {'source': i.source});
    }
    if (_playing == i.id) {
      setState(() => _playing = null);
      return bridge.call<void>('voiceStopPlaying');
    }
    await bridge.call<void>('voicePlay', {'path': i.source});
    if (mounted) setState(() => _playing = i.id);
  });

  (String, IconData) get _status {
    if (app.peerId != widget.peer || app.link == LinkState.idle) {
      return ('Not connected', Icons.link_off);
    }
    return switch (app.link) {
      LinkState.connecting => ('Connecting', Icons.sync),
      LinkState.reconnecting => ('Reconnecting', Icons.sync),
      _ when app.slow == SlowReason.settingUp => (
        'Connected, starting Wi-Fi',
        Icons.wifi_find,
      ),
      _ when app.fast => ('Fast, direct Wi-Fi', Icons.wifi),
      _ => ('Slow, Bluetooth only', Icons.bluetooth),
    };
  }

  /// Says why the chat is slow and what to do about it.
  Widget _slowBar() {
    final live = app.isConnected && app.peerId == widget.peer;
    final (String, String?, VoidCallback?)? say = switch (live
        ? app.slow
        : null) {
      null || SlowReason.settingUp => null,
      SlowReason.wifiOffHere => (
        'Wi-Fi is off, so files are slow. Turn it on for full speed. No internet is used.',
        'Turn on',
        () => _guard(() => bridge.call<void>('openWifiSettings')),
      ),
      SlowReason.wifiOffThere => (
        'Wi-Fi is off on the other phone, so files are slow. Turn it on there for full speed.',
        null,
        null,
      ),
      SlowReason.oldVersion => (
        'Install the newest Offline Share on both phones for full speed.',
        null,
        null,
      ),
      SlowReason.failed => (
        'The fast Wi-Fi link did not start, so files are slow.',
        'Try again',
        app.retryWifi,
      ),
    };
    if (say == null) return const SizedBox.shrink();
    final (text, action, go) = say;
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: scheme.secondaryContainer,
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: scheme.onSecondaryContainer),
            ),
          ),
          if (action != null) TextButton(onPressed: go, child: Text(action)),
        ],
      ),
    );
  }

  Widget? _connectButton() {
    if (app.link == LinkState.connecting) return null;
    final live = app.peerId == widget.peer && app.link != LinkState.idle;
    if (live) {
      return TextButton(
        onPressed: app.disconnect,
        child: const Text('Disconnect'),
      );
    }
    final phone = app.nearbyById(widget.peer);
    if (phone == null || app.link != LinkState.idle) return null;
    return TextButton(
      onPressed: () => app.connectTo(phone),
      child: const Text('Connect'),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app,
    builder: (context, _) {
      final items = app.history.chat(widget.peer);
      final (status, icon) = _status;
      return Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(app.peerName(widget.peer)),
              Row(
                key: ValueKey(status),
                children: [
                  Icon(icon, size: 14),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      status,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [?_connectButton()],
        ),
        body: SafeArea(
          child: Column(
            children: [
              _slowBar(),
              Expanded(
                child: items.isEmpty
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(32),
                          child: Text('Write a message or attach a file below'),
                        ),
                      )
                    : ListView.builder(
                        reverse: true,
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        itemCount: items.length,
                        itemBuilder: (context, n) {
                          final i = items[items.length - 1 - n];
                          return Arrive(
                            key: ValueKey(i.id),
                            // Only what arrives while watching moves.
                            animate: i.time.isAfter(_opened),
                            fromRight: i.mine,
                            child: ChatItemView(
                              i,
                              ItemActions(
                                open: _open,
                                togglePause: app.togglePause,
                                cancel: app.cancel,
                                retry: app.retry,
                                thumbnail: (s) =>
                                    bridge.call('thumbnail', {'source': s}),
                              ),
                              playing: _playing == i.id,
                            ),
                          );
                        },
                      ),
              ),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: _recording ? _recordingBar() : _composer(),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _recordingBar() => Padding(
    padding: const EdgeInsets.all(8),
    child: Row(
      children: [
        const SizedBox(width: 12),
        Icon(Icons.mic, color: Theme.of(context).colorScheme.error),
        const SizedBox(width: 8),
        const Expanded(child: Text('Recording')),
        TextButton(onPressed: _dropVoice, child: const Text('Cancel')),
        FilledButton(onPressed: _voice, child: const Text('Send')),
      ],
    ),
  );

  Widget _composer() => Padding(
    padding: const EdgeInsets.fromLTRB(4, 4, 8, 8),
    child: Row(
      children: [
        IconButton(
          tooltip: 'Send files',
          icon: const Icon(Icons.attach_file),
          onPressed: () => _pick(images: false),
        ),
        IconButton(
          tooltip: 'Send photos and videos',
          icon: const Icon(Icons.photo_library_outlined),
          onPressed: () => _pick(images: true),
        ),
        Expanded(
          child: TextField(
            controller: _text,
            minLines: 1,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              hintText: 'Message',
              filled: true,
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.all(Radius.circular(22)),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        ValueListenableBuilder(
          valueListenable: _text,
          builder: (_, v, _) => v.text.trim().isEmpty
              ? IconButton(
                  tooltip: 'Record a voice message',
                  icon: const Icon(Icons.mic_none),
                  onPressed: _voice,
                )
              : IconButton.filled(
                  tooltip: 'Send',
                  icon: const Icon(Icons.send),
                  onPressed: _send,
                ),
        ),
      ],
    ),
  );
}
