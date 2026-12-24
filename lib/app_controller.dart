import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'data/history.dart';
import 'engine/connector.dart';
import 'engine/duplex.dart';
import 'engine/file_store.dart';
import 'engine/pairing.dart';
import 'engine/session.dart';
import 'link/bridge.dart';

/// Whether this phone can be found, is looking for others, or both.
enum Finding {
  off,
  send,
  receive,
  both;

  bool get visible => this == receive || this == both;
  bool get searching => this == send || this == both;
}

enum LinkState { idle, connecting, connected, reconnecting }

class NearbyPhone {
  NearbyPhone(this.address, this.shortId, this.name) : seen = DateTime.now();
  final String address, shortId, name;
  final DateTime seen;
}

/// Shown on both phones while people compare the code.
class CodeRequest {
  CodeRequest(this.code, this.peerName);
  final String code, peerName;
  final _answer = Completer<bool>();
  Future<bool> get answered => _answer.future;
  void answer(bool ok) {
    if (!_answer.isCompleted) _answer.complete(ok);
  }
}

String newId() =>
    randomBytes(16).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

class AppController extends ChangeNotifier {
  AppController(this.bridge, this.history);
  final Bridge bridge;
  final History history;

  LinkState link = LinkState.idle;
  Finding finding = Finding.off;
  Object? _findingOwner;
  bool _askAgain = false, _refreshAgain = false;
  bool started = false;
  bool ready = false, bluetoothOn = false, wifiOn = false, locationOn = true;
  bool permitted = true;

  /// Why the current connection is on slow Bluetooth, null on Wi-Fi.
  SlowReason? slow;
  String? peerId, notice, problem;
  CodeRequest? codeRequest;
  final nearby = <String, NearbyPhone>{};

  /// Shared in from another app, waiting for a chat to be opened.
  List<PickedFile> sharedFiles = [];
  String? sharedText;

  /// Set when another app shared something, until the send screen opens.
  bool sharedFromOutside = false;

  PeerSession? _session;
  late FileStore _store;
  bool _startedLink = false, _refreshing = false;
  int _attempt = 0;
  Timer? _paint, _sweep;
  final _speed = <String, (DateTime, int)>{};

  String get myId => history.settings['id'] as String;
  String get myName => history.settings['name'] as String;
  bool get fast => isConnected && slow == null;
  bool get isConnected => link == LinkState.connected;
  String peerName(String id) => history.peers[id]?.name ?? 'Phone';

  Future<void> start() async {
    final model = (await bridge.status())['model'] as String?;
    history.settings['id'] ??= newId();
    history.settings['name'] ??= model ?? 'My phone';
    history.changed();
    _store = FileStore(
      Directory((await bridge.call<String>('inbox'))!),
      startHash: bridge.startHash,
    );
    bridge.events.listen(_onNative);
    _sweep = Timer.periodic(const Duration(seconds: 3), (_) {
      final old = DateTime.now().subtract(const Duration(seconds: 12));
      final before = nearby.length;
      nearby.removeWhere((_, p) => p.seen.isBefore(old));
      if (nearby.length != before) notifyListeners();
    });
    await refresh();
    started = true;
  }

  /// Checks permissions and radios, then becomes visible and starts looking.
  Future<void> refresh({bool ask = false}) async {
    if (_refreshing) {
      _refreshAgain = true;
      _askAgain |= ask;
      return;
    }
    _refreshing = true;
    try {
      if (ask) {
        permitted = await bridge.call<bool>('requestPermissions') ?? false;
        if (permitted) await bridge.call<bool>('enableBluetooth');
      }
      final s = await bridge.status();
      bluetoothOn = s['bluetooth'] == true;
      wifiOn = s['wifi'] == true;
      locationOn = s['location'] == true;
      ready = permitted && bluetoothOn && locationOn;
      problem = null;
      if (ready && link == LinkState.idle) {
        await (finding.visible
            ? bridge.call<void>('startVisible', {'id': myId, 'name': myName})
            : bridge.call<void>('stopVisible'));
        await bridge.call<void>(finding.searching ? 'startScan' : 'stopScan');
      }
    } on Object catch (e) {
      problem = errorText(e);
    } finally {
      _refreshing = false;
      notifyListeners();
    }
    if (_refreshAgain) {
      final again = _askAgain;
      _refreshAgain = _askAgain = false;
      await refresh(ask: again);
    }
  }

  /// Screens claim the radios while open and release them when they close.
  /// A screen that opened later keeps its claim when an older one closes.
  void startFinding(Finding mode, Object owner) {
    finding = mode;
    _findingOwner = owner;
    if (link == LinkState.idle) nearby.clear();
    unawaited(refresh(ask: true));
  }

  void stopFinding(Object owner) {
    if (_findingOwner != owner) return;
    finding = Finding.off;
    _findingOwner = null;
    unawaited(refresh());
  }

  void _onNative(Map<Object?, Object?> e) {
    switch (e['e']) {
      case 'peer':
        final p = NearbyPhone(
          e['address']! as String,
          e['short']! as String,
          e['name']! as String,
        );
        final fresh = !nearby.containsKey(p.shortId);
        nearby[p.shortId] = p;
        if (fresh) notifyListeners();
      case 'incoming':
        final pipe = BluetoothPipe(bridge, e['pipe']! as int);
        if (link == LinkState.connecting) {
          unawaited(pipe.close());
        } else {
          unawaited(_connect(pipe, initiator: false));
        }
      case 'wifi':
        wifiOn = e['on'] == true;
        _wifiCameOn();
        notifyListeners();
      case 'visibleFailed':
        problem = 'Other phones cannot see this one. Turn Bluetooth off and on again.';
        notifyListeners();
      case 'scanFailed':
        problem = 'Searching stopped. Turn Bluetooth off and on again.';
        notifyListeners();
      case 'shared':
        sharedFiles = [
          for (final m in e['files']! as List<Object?>)
            PickedFile.fromMap(m! as Map<Object?, Object?>),
        ];
        sharedText = e['text'] as String?;
        sharedFromOutside = true;
        notifyListeners();
    }
  }

  /// Connects again to move an ongoing chat to Wi-Fi. Files continue where
  /// they stopped, and the other phone follows by itself.
  void retryWifi() {
    if (isConnected && !fast) unawaited(_session?.close());
  }

  void _wifiCameOn() {
    if (!wifiOn || !isConnected || slow != SlowReason.wifiOffHere) return;
    final session = _session;
    // Wi-Fi Direct needs a moment after the switch.
    Timer(const Duration(seconds: 2), () {
      if (wifiOn && _session == session) retryWifi();
    });
  }

  NearbyPhone? nearbyById(String id) =>
      id.length < 8 ? null : nearby[id.substring(0, 8)];

  Future<bool> connectTo(NearbyPhone phone) async {
    if (link == LinkState.connecting || isConnected) return false;
    final attempt = ++_attempt;
    link = LinkState.connecting;
    notifyListeners();
    try {
      await bridge.call<void>('stopScan');
      final pipe = await bridge.openPipe(phone.address);
      if (attempt != _attempt) {
        await pipe.close();
        return false;
      }
      return await _connect(pipe, initiator: true);
    } on Object catch (e) {
      if (attempt == _attempt) _toIdle(errorText(e));
      return false;
    }
  }

  Future<bool> _connect(Duplex pipe, {required bool initiator}) async {
    // While a chat is live, only its own phone may come back in.
    final liveWith = _session == null ? null : peerId;
    final attempt = ++_attempt;
    if (liveWith == null) link = LinkState.connecting;
    notifyListeners();
    try {
      final paired = await pair(
        raw: pipe,
        initiator: initiator,
        myId: myId,
        myName: myName,
        knownSecret: (id) async {
          final s = history.peers[id]?.secret;
          return s == null ? null : base64Decode(s);
        },
        confirm: (code, name) async {
          if (liveWith != null) return false;
          final request = codeRequest = CodeRequest(code, name);
          notifyListeners();
          try {
            return await request.answered;
          } finally {
            if (codeRequest == request) codeRequest = null;
            notifyListeners();
          }
        },
      );
      if (liveWith != null && paired.peerId != liveWith) {
        await paired.channel.close();
        return false;
      }
      await _session?.close();
      _session = null;
      link = LinkState.connecting;
      history.peers[paired.peerId] = KnownPeer(
        paired.peerId,
        paired.peerName,
        base64Encode(paired.secret),
      );
      history.changed();
      peerId = paired.peerId;
      notifyListeners();
      final c = await openLink(
        paired,
        initiator: initiator,
        wifi: bridge,
        aead: bridge,
      );
      if (attempt != _attempt) {
        await c.duplex.close();
        return false;
      }
      _attach(c, initiator);
      return true;
    } on Object catch (e) {
      if (codeRequest != null) codeRequest = null;
      if (attempt == _attempt && _session == null) _toIdle(errorText(e));
      return false;
    }
  }

  void _attach(Connected c, bool initiator) {
    final peer = peerId!;
    final session = _session = PeerSession(
      c.duplex,
      frames: c.frames,
      store: _store,
      freeSpace: () async => (await bridge.call<int>('freeSpace'))!,
      isComplete: (id) {
        final i = history[id];
        return i != null && !i.mine && i.state == ItemState.done;
      },
      // Small pieces keep chat quick on slow Bluetooth.
      chunkSize: c.fast ? 512 * 1024 : 4 * 1024,
      inFlight: c.fast ? 4 : 1,
    );
    _startedLink = initiator;
    slow = c.slow;
    link = LinkState.connected;
    notice = null;
    unawaited(bridge.call<void>('stopScan').catchError((_) {}));
    unawaited(
      bridge.call<void>('setBusy', {'text': 'Connected to ${peerName(peer)}'}),
    );
    session.events.listen(_onSession);
    unawaited(session.done.then((_) => _onClosed(session)));
    for (final item in history.chat(peer)) {
      if (item.mine && item.isOpen) unawaited(_dispatch(session, item));
    }
    if (c.caps case final caps?) {
      unawaited(_moveToWifi(session, caps, initiator));
    }
    // It may have been switched on while the phones were connecting.
    _wifiCameOn();
    notifyListeners();
  }

  /// The chat already runs over Bluetooth meanwhile.
  Future<void> _moveToWifi(
    PeerSession session,
    Map<String, dynamic> caps,
    bool initiator,
  ) async {
    final why = await moveToWifi(
      session,
      caps,
      initiator: initiator,
      wifi: bridge,
      aead: bridge,
    );
    if (_session != session) return;
    slow = why;
    _wifiCameOn();
    notifyListeners();
  }

  Future<void> _dispatch(PeerSession session, ChatItem item) async {
    if (!item.isFile) return session.sendText(item.id, item.text);
    try {
      final source = await bridge.openSource(item.source!);
      if (session.isClosed || !item.isOpen) {
        await source.close();
        return;
      }
      item.size = source.length;
      session.sendFile(item.id, source, name: item.text, kind: item.kind.name);
      if (item.state == ItemState.paused) session.setPaused(item.id, true);
    } on Object catch (_) {
      item
        ..state = ItemState.failed
        ..error = 'This file is no longer on this phone';
      history.changed();
      notifyListeners();
    }
  }

  void _onSession(SessionEvent e) {
    final peer = peerId!;
    switch (e) {
      case TextReceived(:final id, :final text):
        if (history[id] != null) return;
        history.add(
          ChatItem(
            id: id,
            peer: peer,
            mine: false,
            kind: ItemKind.text,
            text: text,
            state: ItemState.done,
          ),
        );
      case TextDelivered(:final id):
        _update(id, (i) => i.state = ItemState.done);
      case FileOffered(:final id, :final name, :final size, :final kind):
        if (history[id] case final old?) {
          if (!old.mine) old.state = ItemState.waiting;
        } else {
          history.add(
            ChatItem(
              id: id,
              peer: peer,
              mine: false,
              kind: ItemKind.values.asNameMap()[kind] ?? ItemKind.file,
              text: name,
              size: size,
            ),
          );
        }
      case FileProgress(:final id, :final bytes):
        final item = history[id];
        if (item == null) return;
        item.bytes = bytes;
        if (item.state != ItemState.paused) item.state = ItemState.active;
        _measure(item);
        return _paintSoon();
      case FilePaused(:final id, :final paused):
        _update(id, (i) {
          if (!i.isOpen) return;
          i.state = paused ? ItemState.paused : ItemState.active;
          i.speed = 0;
        });
      case FileDone(:final id, :final file):
        _update(id, (i) {
          i
            ..state = ItemState.done
            ..bytes = i.size
            ..speed = 0;
          if (file != null) {
            i.source = file.path;
            unawaited(bridge.call<String>('publish', {'path': file.path}));
          }
        });
        _speed.remove(id);
      case FileFailed(:final id, :final reason):
        _update(
          id,
          (i) => i
            ..state = ItemState.failed
            ..error = reason,
        );
      case FileCancelled(:final id):
        _update(id, (i) => i.state = ItemState.cancelled);
    }
    notifyListeners();
  }

  void _update(String id, void Function(ChatItem) change) {
    final item = history[id];
    if (item == null || item.peer != peerId) return;
    change(item);
    history.changed();
  }

  void _measure(ChatItem item) {
    final now = DateTime.now();
    final last = _speed[item.id];
    if (last == null) {
      _speed[item.id] = (now, item.bytes);
      return;
    }
    final ms = now.difference(last.$1).inMilliseconds;
    if (ms < 700) return;
    final current = (item.bytes - last.$2) * 1000 / ms;
    item.speed = item.speed == 0 ? current : item.speed * .6 + current * .4;
    _speed[item.id] = (now, item.bytes);
  }

  /// Progress arrives far more often than the screen needs it.
  void _paintSoon() => _paint ??= Timer(const Duration(milliseconds: 120), () {
    _paint = null;
    notifyListeners();
  });

  void _toIdle(String? message) {
    link = LinkState.idle;
    if (message != null) notice = message;
    codeRequest?.answer(false);
    codeRequest = null;
    unawaited(bridge.call<void>('setBusy', {'text': null}));
    unawaited(bridge.leave().catchError((_) {}));
    notifyListeners();
    unawaited(refresh());
  }

  Future<void> _onClosed(PeerSession session) async {
    if (_session != session) return;
    _session = null;
    for (final i in history.chat(peerId!)) {
      if (i.state == ItemState.active) i.state = ItemState.waiting;
      i.speed = 0;
    }
    _speed.clear();
    history.changed();
    if (session.peerLeft) return _toIdle('The other phone disconnected');
    // Whoever connected first tries again; the other phone stays visible.
    link = LinkState.reconnecting;
    notifyListeners();
    // Joining Wi-Fi may still be under way and cannot be interrupted.
    await bridge.leave().timeout(const Duration(seconds: 3)).catchError((_) {});
    final attempt = _attempt, id = peerId!;
    final giveUp = DateTime.now().add(const Duration(minutes: 3));
    while (attempt == _attempt && DateTime.now().isBefore(giveUp)) {
      if (_startedLink) {
        nearby.clear();
        try {
          await bridge.call<void>('startScan');
        } on Object catch (_) {}
        for (var n = 0; n < 16 && nearbyById(id) == null; n++) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
        final phone = nearbyById(id);
        if (attempt != _attempt) return;
        if (phone != null) {
          try {
            await bridge.call<void>('stopScan');
            final pipe = await bridge.openPipe(phone.address);
            if (await _connect(pipe, initiator: true)) return;
            if (_attempt != attempt + 1) return;
            // That try failed and went idle; carry on from here.
            if (link == LinkState.idle) {
              link = LinkState.reconnecting;
              _attempt = attempt;
              notifyListeners();
            }
          } on Object catch (_) {}
        }
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    if (attempt == _attempt)
      _toIdle(
        'Connection lost. Connect again and the transfer will continue where it stopped.',
      );
  }

  Future<void> disconnect() async {
    _attempt++;
    final session = _session;
    _session = null;
    await session?.leave();
    for (final i in history.items) {
      if (i.state == ItemState.active) i.state = ItemState.waiting;
      i.speed = 0;
    }
    _toIdle(null);
  }

  void sendText(String peer, String text) {
    final item = ChatItem(
      id: newId(),
      peer: peer,
      mine: true,
      kind: ItemKind.text,
      text: text,
    );
    history.add(item);
    if (isConnected && peer == peerId) _session?.sendText(item.id, text);
    notifyListeners();
  }

  void sendFiles(String peer, List<PickedFile> files, {ItemKind? kind}) {
    for (final f in files) {
      final item = ChatItem(
        id: newId(),
        peer: peer,
        mine: true,
        kind:
            kind ??
            (f.mime.startsWith('image/')
                ? ItemKind.image
                : f.mime.startsWith('video/')
                ? ItemKind.video
                : ItemKind.file),
        text: f.name,
        size: f.size,
        source: f.source,
      );
      history.add(item);
      final s = _session;
      if (isConnected && peer == peerId && s != null) {
        unawaited(_dispatch(s, item));
      }
    }
    notifyListeners();
  }

  void togglePause(ChatItem item) {
    final pause = item.state != ItemState.paused;
    item
      ..state = pause ? ItemState.paused : ItemState.waiting
      ..speed = 0;
    if (item.peer == peerId) _session?.setPaused(item.id, pause);
    history.changed();
    notifyListeners();
  }

  Future<void> cancel(ChatItem item) async {
    item.state = ItemState.cancelled;
    if (item.peer == peerId && _session != null) {
      await _session!.cancel(item.id);
    } else if (!item.mine) {
      await _store.discard(item.id);
    }
    history.changed();
    notifyListeners();
  }

  void retry(ChatItem item) {
    item
      ..state = ItemState.waiting
      ..error = null
      ..bytes = 0;
    final s = _session;
    if (isConnected && item.peer == peerId && s != null) {
      unawaited(_dispatch(s, item));
    }
    history.changed();
    notifyListeners();
  }

  void forget(String peer) {
    if (peer == peerId) unawaited(disconnect());
    history.peers.remove(peer);
    history.removeChat(peer);
    notifyListeners();
  }

  void setSetting(String key, Object value) {
    history.settings[key] = value;
    history.changed();
    notifyListeners();
    if (key == 'name') unawaited(refresh());
  }

  void addShared(List<PickedFile> files) {
    sharedFiles = [...sharedFiles, ...files];
    notifyListeners();
  }

  void removeShared(PickedFile file) {
    sharedFiles = [...sharedFiles]..remove(file);
    notifyListeners();
  }

  void clearNotice() => notice = null;

  /// Hands over whatever another app shared in, once.
  (List<PickedFile>, String?) takeShared() {
    final taken = (sharedFiles, sharedText);
    if (sharedFiles.isEmpty && sharedText == null) return taken;
    sharedFiles = [];
    sharedText = null;
    notifyListeners();
    return taken;
  }

  @override
  void dispose() {
    _paint?.cancel();
    _sweep?.cancel();
    unawaited(_session?.close());
    super.dispose();
  }
}
