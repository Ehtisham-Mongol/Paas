import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../data/history.dart';
import '../engine/connector.dart';
import '../link/bridge.dart';
import 'chat_item_view.dart';
import 'logo.dart';
import 'message_actions.dart';
import 'motion.dart';
import 'theme.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen(this.app, this.peer, {this.share, super.key});
  final AppController app;

  /// Files and text that were picked for this person, sent once.
  final (List<PickedFile>, String?)? share;
  final String peer;
  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  final _typing = FocusNode();
  ChatItem? _replyTo;
  String? _marked;
  Timer? _unmark;
  bool _recording = false;
  String? _playing;
  final _opened = DateTime.now();
  AppController get app => widget.app;
  Bridge get bridge => app.bridge;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      app
        ..startFinding(Finding.both, this)
        ..openChat(widget.peer);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.share == null) return;
      final (files, text) = widget.share!;
      if (files.isNotEmpty) app.sendFiles(widget.peer, files);
      if (text != null) app.sendText(widget.peer, text);
    });
  }

  @override
  void dispose() {
    if (_recording) {
      unawaited(bridge.call<String>('voiceStop', {'keep': false}));
    }
    if (_playing != null) unawaited(bridge.call<void>('voiceStopPlaying'));
    app.closeChat(widget.peer);
    scheduleMicrotask(() => app.stopFinding(this));
    _unmark?.cancel();
    _scroll.dispose();
    _typing.dispose();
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
    app.sendText(widget.peer, t, replyTo: _replyTo);
    _text.clear();
    setState(() => _replyTo = null);
  }

  void _reply(ChatItem item) {
    setState(() => _replyTo = item);
    _typing.requestFocus();
  }

  /// Older messages are built only while scrolling, so this goes up until
  /// the one it looks for is there.
  Future<void> _jump(String id) async {
    final item = app.history[id];
    if (item == null || item.deleted) {
      return _say('That message is no longer on this phone');
    }
    final key = GlobalObjectKey(item);
    for (var n = 0; n < 200 && key.currentContext == null; n++) {
      final at = _scroll.position;
      if (at.pixels >= at.maxScrollExtent) break;
      _scroll.jumpTo(
        min(at.pixels + at.viewportDimension * .8, at.maxScrollExtent),
      );
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    final found = key.currentContext;
    if (found == null || !found.mounted) return;
    await Scrollable.ensureVisible(
      found,
      alignment: .5,
      duration: stillMotion(context)
          ? Duration.zero
          : const Duration(milliseconds: 250),
    );
    if (!mounted) return;
    setState(() => _marked = id);
    _unmark?.cancel();
    _unmark = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _marked = null);
    });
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

  bool get _live => app.peerId == widget.peer && app.link != LinkState.idle;

  String get _status {
    if (!_live) return 'Not connected';
    return switch (app.link) {
      LinkState.connecting => 'Connecting',
      LinkState.reconnecting => 'Looking for this phone',
      _ when app.slow == SlowReason.settingUp => 'Connected, starting Wi-Fi',
      _ when app.fast => 'Connected, full speed',
      _ => 'Connected, slow for files',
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
        'Install the newest Paas on both phones for full speed.',
        null,
        null,
      ),
      SlowReason.failed => (
        'The fast Wi-Fi link did not start, so files are slow.',
        'Try again',
        app.retryWifi,
      ),
    };
    if (say != null) return _strip(say.$1, say.$2, say.$3);
    if (_live) return const SizedBox.shrink();
    final phone = app.nearbyById(widget.peer);
    final name = app.peerName(widget.peer);
    if (phone != null && app.link == LinkState.idle) {
      return _strip('$name is nearby.', 'Connect', () => app.connectTo(phone));
    }
    return _strip(
      'Messages wait here until $name is near with Paas open.',
      null,
      null,
    );
  }

  Widget _strip(String text, String? action, VoidCallback? go) => Container(
    width: double.infinity,
    color: PaasColors.of(context).ground,
    padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
    // Large text gets the whole width, and never more than a third of the
    // screen.
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height / 3,
    ),
    child: SingleChildScrollView(
      child: MediaQuery.textScalerOf(context).scale(10) > 13
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text),
                if (action != null)
                  TextButton(onPressed: go, child: Text(action)),
              ],
            )
          : Row(
              children: [
                Expanded(child: Text(text)),
                if (action != null)
                  TextButton(onPressed: go, child: Text(action)),
              ],
            ),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app,
    builder: (context, _) {
      final items = app.history.chat(widget.peer);
      final name = app.peerName(widget.peer);
      return Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          toolbarHeight: 64,
          title: Row(
            children: [
              LinkMark(
                _live ? nearnessOf(app.link) : Nearness.apart,
                height: 36,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      _status,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: PaasColors.of(context).muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            if (_live)
              PopupMenuButton<void>(
                tooltip: 'More',
                itemBuilder: (_) => [
                  PopupMenuItem(
                    onTap: app.disconnect,
                    child: Text(
                      app.isConnected ? 'Disconnect' : 'Stop looking',
                    ),
                  ),
                ],
              ),
          ],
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
                          child: Text(
                            'Write a message or attach a file below',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    : ListView.builder(
                        reverse: true,
                        controller: _scroll,
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        itemCount: items.length,
                        itemBuilder: (context, n) {
                          final i = items[items.length - 1 - n];
                          final older = n + 1 < items.length
                              ? items[items.length - 2 - n]
                              : null;
                          final newDay =
                              older == null ||
                              daysBetween(older.time, i.time) != 0;
                          final quoted = app.history[i.replyTo ?? ''];
                          return Column(
                            key: GlobalObjectKey(i),
                            children: [
                              if (newDay) _Day(i.time),
                              Arrive(
                                // Only what arrives while watching moves.
                                animate: i.time.isAfter(_opened),
                                fromRight: i.mine,
                                child: ChatItemView(
                                  i,
                                  _actions,
                                  playing: _playing == i.id,
                                  marked: _marked == i.id,
                                  quoteFrom: quoted == null
                                      ? null
                                      : quoted.mine
                                      ? 'You'
                                      : name,
                                ),
                              ),
                            ],
                          );
                        },
                      ),
              ),
              if (_replyTo case final item? when !item.deleted) _replyBar(item),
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

  late final _actions = ItemActions(
    open: _open,
    togglePause: app.togglePause,
    cancel: app.cancel,
    retry: app.retry,
    thumbnail: (s) => bridge.call('thumbnail', {'source': s}),
    jump: _jump,
    menu: (item, at) =>
        unawaited(showMessageActions(context, app, item, at, reply: _reply)),
  );

  Widget _replyBar(ChatItem item) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 4, 0),
    child: Row(
      children: [
        Expanded(
          child: Quote(
            from: item.mine ? 'You' : app.peerName(widget.peer),
            text: item.summary,
            line: Theme.of(context).colorScheme.primary,
          ),
        ),
        IconButton(
          tooltip: 'Do not reply',
          icon: const Icon(Icons.close),
          onPressed: () => setState(() => _replyTo = null),
        ),
      ],
    ),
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
            focusNode: _typing,
            minLines: 1,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              hintText: 'Message',
              isDense: true,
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

class _Day extends StatelessWidget {
  const _Day(this.time);
  final DateTime time;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 14, 12, 8),
    child: Text(
      dayText(time),
      style: Theme.of(context).textTheme.bodySmall
          ?.copyWith(color: PaasColors.of(context).muted),
    ),
  );
}
