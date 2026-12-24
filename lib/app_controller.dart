import 'dart:async';
import 'dart:convert';
import 'dart:math';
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
  AppController(this.bridge, this.history, {this.now = DateTime.now});
  final DateTime Function() now;
  final Bridge bridge;
  final History history;

  LinkState link = LinkState.idle;

  /// What each open screen needs. The one opened last decides.
  final _claims = <Object, Finding>{};
  Finding get finding => _claims.values.lastOrNull ?? Finding.off;
  bool _askAgain = false, _refreshAgain = false;
  bool started = false;
  bool ready = false, bluetoothOn = false, wifiOn = false, locationOn = true;
  bool permitted = true;

  /// Why the current connection is on slow Bluetooth, null on Wi-Fi.
  SlowReason? slow;
  String? peerId, notice, problem;

  /// The chat that is open, whether or not the app is in front.
  String? _chatOpen;
  String? get chatOpen => _chatOpen;
  bool _inFront = false;
  String? get chatOnScreen => _inFront ? _chatOpen : null;
  bool get inFront => _inFront;

  /// A chat to show because its notification was tapped.
  String? chatToOpen;

  /// The phone being looked for after the connection was lost.
  String? _awaited;
  int _search = 0;

  Timer? _meeting;
  bool _wantsAuto = false;
  DateTime? _autoPause;
  final _autoRefused = <String>{};

  /// A quiet try ended because the phones no longer know each other.
  bool _codeWanted = false;
  CodeRequest? codeRequest;
  final nearby = <String, NearbyPhone>{};

  /// Shared in from another app, waiting for a chat to be opened.
  List<PickedFile> sharedFiles = [];
  String? sharedText;

  bool get hasShare => sharedFiles.isNotEmpty || sharedText != null;

  /// Counts shares, so that a screen only clears up its own.
  int shareNumber = 0;

  /// Screens on which a phone is being chosen. No phone connects by itself
  /// meanwhile.
  final choosing = <Object>{};

  void shareIn(List<PickedFile> files, String? text) {
    shareNumber++;
    sharedFiles = files;
    sharedText = text;
    sharedFromOutside = true;
    notifyListeners();
  }

  /// Set when another app shared something, until the send screen opens.
  bool sharedFromOutside = false;

  PeerSession? _session;
  StreamSubscription<void>? _heard;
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
    final last = history.settings['livePeer'] as String?;
    if (last != null && history.peers.containsKey(last)) {
      resumeLast();
    } else {
      // Android may have restarted the service with nothing left to keep.
      unawaited(bridge.call<void>('setBusy', {'text': null}));
    }
    await refresh();
    started = true;
    notifyListeners();
  }

  /// Looks again for the phone that was connected when the app was stopped.
  void resumeLast() {
    final last = history.settings['livePeer'] as String?;
    if (last == null || !history.peers.containsKey(last)) return;
    if (link != LinkState.idle) return;
    peerId = last;
    _startedLink = history.settings['liveStarted'] == true;
    unawaited(_reconnect(last));
  }

  /// The app came to the front or went behind. Coming to the front counts as
  /// opening it, which also ends the effect of an earlier Disconnect.
  void setInFront(bool front) {
    if (front == _inFront) return;
    _inFront = front;
    if (front) {
      _wantsAuto = true;
      _autoPause = null;
      _autoRefused.clear();
      if (_chatOpen case final peer?) _watch(peer);
    } else {
      _meeting?.cancel();
      _meeting = null;
      unawaited(history.save());
    }
    if (started) unawaited(refresh());
  }

  void openChat(String peer) {
    _chatOpen = peer;
    if (_inFront) _watch(peer);
  }

  void closeChat(String peer) {
    if (_chatOpen == peer) _chatOpen = null;
  }

  void _watch(String peer) {
    unawaited(bridge.call<void>('clearNotifications', {'peer': peer}));
    markRead(peer);
  }

  void markRead(String peer) {
    var changed = false;
    for (final i in history.items) {
      if (i.peer != peer || !i.isUnread) continue;
      i.read = changed = true;
      if (isConnected && peer == peerId) _session?.sendSeen(i.id);
    }
    if (!changed) return;
    history.changed();
    // Often called while a screen is being built.
    scheduleMicrotask(notifyListeners);
  }

  /// Whether to say that Android may cut off a closed app. Asked once.
  bool batteryHint = false;

  void closeBatteryHint() {
    batteryHint = false;
    setSetting('batteryAsked', true);
  }

  Future<void> openBatterySettings() async {
    try {
      await bridge.call<void>('openBatterySettings');
    } on Object catch (e) {
      notice = errorText(e);
      notifyListeners();
    }
  }

  Future<void> _checkBattery() async {
    final due =
        history.peers.isNotEmpty && history.settings['batteryAsked'] != true;
    final hint = due && await bridge.call<bool>('batteryFree') == false;
    if (hint == batteryHint) return;
    batteryHint = hint;
    notifyListeners();
  }

  int unread(String peer) => history.unread(peer);

  /// Connects to a known phone nearby without being asked. The one with the
  /// latest chat wins, and of two phones the one with the smaller id calls.
  void _autoConnect() {
    if (_meeting != null || !_mayMeet) return;
    _meeting = Timer(const Duration(seconds: 2), () {
      _meeting = null;
      final phone = _bestNearby();
      if (phone == null) return;
      if (myId.compareTo(phone.$1) < 0) {
        unawaited(_meet(phone.$1, phone.$2));
      } else {
        _meeting = Timer(const Duration(seconds: 8), () {
          _meeting = null;
          if (nearbyById(phone.$1) case final p?) {
            unawaited(_meet(phone.$1, p));
          }
        });
      }
    });
  }

  bool get _mayMeet =>
      _inFront &&
      _wantsAuto &&
      ready &&
      link == LinkState.idle &&
      codeRequest == null &&
      choosing.isEmpty &&
      !hasShare &&
      (_autoPause == null || now().isAfter(_autoPause!));

  (String, NearbyPhone)? _bestNearby() {
    final latest = <String, DateTime>{
      for (final i in history.items) i.peer: i.time,
    };
    final near = [
      for (final id in history.peers.keys)
        if (!_autoRefused.contains(id))
          if (nearbyById(id) case final p?) (id, p),
    ];
    final never = DateTime(0);
    near.sort(
      (a, b) => (latest[b.$1] ?? never).compareTo(latest[a.$1] ?? never),
    );
    return near.firstOrNull;
  }

  Future<void> _meet(String id, NearbyPhone phone) async {
    if (!_mayMeet) return;
    _codeWanted = false;
    if (await connectTo(phone, quiet: true)) return;
    if (_codeWanted) _autoRefused.add(id);
    _autoPause = now().add(const Duration(seconds: 15));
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
      if (s['permitted'] case final bool ok) permitted = ok;
      bluetoothOn = s['bluetooth'] == true;
      wifiOn = s['wifi'] == true;
      locationOn = s['location'] == true;
      ready = permitted && bluetoothOn && locationOn;
      problem = null;
      if (ready && (link == LinkState.idle || link == LinkState.reconnecting)) {
        // Looking for phones is for people who look at the screen.
        await (_mustBeVisible
            ? bridge.call<void>('startVisible', {'id': myId, 'name': myName})
            : bridge.call<void>('stopVisible'));
        await bridge.call<void>(_mustScan ? 'startScan' : 'stopScan');
      }
    } on Object catch (e) {
      problem = errorText(e);
    } finally {
      _refreshing = false;
      notifyListeners();
    }
    unawaited(_checkBattery().catchError((_) {}));
    if (_refreshAgain) {
      final again = _askAgain;
      _refreshAgain = _askAgain = false;
      await refresh(ask: again);
    }
  }

  Finding get _wanted => _inFront ? finding : Finding.off;
  bool _seeking = false;
  bool get _mustScan => _wanted.searching || _seeking;
  bool get _mustBeVisible =>
      _wanted.visible || (link == LinkState.reconnecting && !_startedLink);

  /// Screens claim the radios while open and release them when they close.
  /// A screen that opened later keeps its claim when an older one closes.
  void startFinding(Finding mode, Object owner, {bool ask = true}) {
    _claims
      ..remove(owner)
      ..[owner] = mode;
    unawaited(refresh(ask: ask));
  }

  void stopFinding(Object owner) {
    if (_claims.remove(owner) != null) unawaited(refresh());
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
        _autoConnect();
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
      case 'bluetooth':
        unawaited(refresh());
      case 'visibleFailed':
        problem = 'Other phones cannot see this one. Turn Bluetooth off and on again.';
        notifyListeners();
      case 'scanFailed':
        problem = 'Searching stopped. Turn Bluetooth off and on again.';
        notifyListeners();
      case 'disconnect':
        unawaited(disconnect());
      case 'reply':
        final peer = e['peer']! as String;
        if (!history.peers.containsKey(peer)) return;
        markRead(peer);
        sendText(peer, e['text']! as String);
        // The app may be stopped right after this.
        unawaited(history.save());
      case 'openChat':
        chatToOpen = e['peer']! as String;
        notifyListeners();
      case 'shared':
        shareIn([
          for (final m in e['files']! as List<Object?>)
            PickedFile.fromMap(m! as Map<Object?, Object?>),
        ], e['text'] as String?);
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

  Future<bool> connectTo(NearbyPhone phone, {bool quiet = false}) async {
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
      return await _connect(pipe, initiator: true, quiet: quiet);
    } on Object catch (e) {
      if (attempt == _attempt) _failed(quiet ? null : errorText(e));
      return false;
    }
  }

  /// Back to looking for the lost phone, or to nothing.
  void _failed(String? message) {
    if (_awaited == null) return _toIdle(message);
    link = LinkState.reconnecting;
    peerId = _awaited;
    if (message != null) notice = message;
    notifyListeners();
    // Connecting stopped it.
    if (_mustScan) {
      unawaited(bridge.call<void>('startScan').catchError((_) {}));
    }
  }

  /// [quiet] tries never bother anyone with a code or a failure.
  Future<bool> _connect(
    Duplex pipe, {
    required bool initiator,
    bool quiet = false,
  }) async {
    // While a chat is live, only its own phone may come back in.
    final liveWith = _session == null ? null : peerId;
    // A call during a live chat changes nothing until it is accepted.
    var attempt = liveWith == null ? ++_attempt : _attempt;
    var taken = liveWith == null, asked = false;
    if (taken) link = LinkState.connecting;
    notifyListeners();
    try {
      final paired = await pair(
        onlyKnown: quiet,
        raw: pipe,
        initiator: initiator,
        myId: myId,
        myName: myName,
        knownSecret: (id) async {
          final s = history.peers[id]?.secret;
          return s == null ? null : base64Decode(s);
        },
        confirm: (code, name) async {
          if (liveWith != null || !_inFront) return false;
          asked = true;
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
      // The other phone has saved its half already, so this comes first,
      // whether or not the connection is wanted.
      if (taken || history.peers.containsKey(paired.peerId)) {
        history.peers[paired.peerId] = KnownPeer(
          paired.peerId,
          paired.peerName,
          base64Encode(paired.secret),
        );
        history.changed();
      }
      if (attempt != _attempt ||
          (liveWith != null && paired.peerId != liveWith)) {
        await paired.channel.close();
        return false;
      }
      attempt = ++_attempt;
      taken = true;
      link = LinkState.connecting;
      await _session?.close();
      _session = null;
      if (attempt != _attempt) {
        await paired.channel.close();
        return false;
      }
      link = LinkState.connecting;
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
      if (quiet && e is CodeNeeded) _codeWanted = true;
      if (taken && attempt == _attempt && _session == null) {
        // Somebody else's call that led to nothing is not worth a word.
        _failed(quiet || (!initiator && !asked) ? null : errorText(e));
      }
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
    _awaited = null;
    _wantsAuto = true;
    history.settings['livePeer'] = peer;
    history.settings['liveStarted'] = initiator;
    history.changed();
    slow = c.slow;
    link = LinkState.connected;
    notice = null;
    unawaited(bridge.call<void>('stopScan').catchError((_) {}));
    unawaited(
      bridge.call<void>('setBusy', {'text': 'Connected to ${peerName(peer)}'}),
    );
    _heard = session.events.listen(_onSession);
    unawaited(session.done.then((_) => _onClosed(session)));
    for (final item in history.items) {
      if (item.peer != peer) continue;
      if (item.mine && item.deletePending) {
        session.sendDelete(item.id);
      } else if (item.mine && item.isOpen) {
        unawaited(_dispatch(session, item));
      } else if (!item.mine && item.read && !item.readAcked) {
        session.sendSeen(item.id);
      }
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
    if (!item.isFile) {
      item.sent = true;
      return session.sendText(
        item.id,
        item.text,
        replyTo: item.replyTo,
        quote: item.quote,
      );
    }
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
      case TextReceived(:final id, :final text, :final replyTo, :final quote):
        if (history[id] != null) return;
        history.add(
          ChatItem(
            id: id,
            peer: peer,
            mine: false,
            kind: ItemKind.text,
            text: text,
            state: ItemState.done,
            replyTo: replyTo,
            quote: quote,
          ),
        );
        _arrived(history[id]!);
      case TextDelivered(:final id):
        final item = history[id];
        if (item == null || item.state == ItemState.done) return;
        _update(id, (i) => i.state = ItemState.done);
        _delivered(item);
      case Seen(:final id):
        _update(id, (i) {
          if (i.mine) i.seen = true;
        });
      case SeenConfirmed(:final id):
        _update(id, (i) => i.readAcked = true);
      case Deleted(:final id):
        final item = history[id];
        // Only what they sent is theirs to delete.
        if (item == null || item.mine || item.peer != peer) return;
        unawaited(_dropPart(item));
        _hide(item);
        unawaited(
          bridge.call<void>('removeNotification', {'peer': peer, 'id': id}),
        );
      case DeleteConfirmed(:final id):
        _update(id, (i) => i.deletePending = false);
      case FileOffered(:final id, :final name, :final size, :final kind):
        if (history[id] case final old?) {
          // Deleted here while the phones were apart.
          if (old.deleted) unawaited(_session?.cancel(id));
          if (!old.mine && !old.deleted) old.state = ItemState.waiting;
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
        if (item == null || !item.isOpen) return;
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
        if (history[id] case final item? when !item.deleted) {
          item.mine ? _delivered(item) : _arrived(item);
        }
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

  void _arrived(ChatItem item) {
    if (chatOnScreen == item.peer) return markRead(item.peer);
    unawaited(
      bridge.call<void>('notifyMessage', {
        'peer': item.peer,
        'name': peerName(item.peer),
        'id': item.id,
        'text': item.summary,
      }),
    );
  }

  void _delivered(ChatItem item) {
    if (chatOnScreen == item.peer) return;
    unawaited(
      bridge.call<void>('notifySent', {
        'peer': item.peer,
        'name': peerName(item.peer),
        'text': 'Delivered: ${item.summary}',
      }),
    );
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
    _awaited = null;
    if (history.settings.remove('livePeer') != null) history.changed();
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
      i.sent = false;
      if (i.state == ItemState.active) i.state = ItemState.waiting;
      i.speed = 0;
    }
    _speed.clear();
    history.changed();
    if (session.peerLeft) {
      _wantsAuto = false;
      return _toIdle('${peerName(peerId!)} disconnected');
    }
    unawaited(_reconnect(peerId!));
  }

  static const _steadySearch = Duration(minutes: 3);
  static const _longSearch = Duration(minutes: 30);

  /// Whoever connected first looks for the other phone, which stays visible.
  /// Constantly at first, then for a moment each minute to spare the battery.
  Future<void> _reconnect(String id) async {
    final search = ++_search;
    bool over() => _awaited != id || search != _search;
    _awaited = id;
    link = LinkState.reconnecting;
    unawaited(
      bridge.call<void>('setBusy', {'text': 'Looking for ${peerName(id)}'}),
    );
    notifyListeners();
    // Joining Wi-Fi may still be under way and cannot be interrupted.
    await bridge.leave().timeout(const Duration(seconds: 3)).catchError((_) {});
    if (over()) return;
    // Screens may want to find other phones meanwhile.
    unawaited(refresh());
    final began = now();
    bool steady() => _inFront || now().difference(began) < _steadySearch;
    var visible = false;
    while (now().difference(began) < _longSearch) {
      if (_startedLink) {
        await _seek(id, Duration(seconds: steady() ? 8 : 10), over);
      } else if (!visible) {
        try {
          await bridge.call<void>('startVisible', {'id': myId, 'name': myName});
          visible = true;
        } on Object catch (_) {
          // Bluetooth may be off for now.
        }
      }
      if (over()) return;
      for (var rest = 0; rest < (steady() ? 2 : 50); rest += 2) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (over()) return;
      }
    }
    final name = peerName(id);
    _toIdle('$name is out of reach. Unfinished files continue next time.');
    if (_inFront) return;
    unawaited(
      bridge.call<void>('notifySent', {
        'peer': id,
        'name': name,
        'text': 'Out of reach. Unfinished files continue next time.',
      }),
    );
  }

  Future<void> _seek(String id, Duration time, bool Function() over) async {
    // The other phone may be connecting to this one right now.
    if (link != LinkState.reconnecting) return;
    // Its address changes, so an old sighting is of no use.
    nearby.remove(id.substring(0, min(8, id.length)));
    _seeking = true;
    try {
      await bridge.call<void>('startScan');
      for (var n = 0; n < time.inSeconds * 2 && !over(); n++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (nearbyById(id) != null) break;
      }
      _seeking = false;
      if (!_mustScan) await bridge.call<void>('stopScan');
    } on Object catch (_) {
    } finally {
      _seeking = false;
    }
    final phone = nearbyById(id);
    if (over() || phone == null || link != LinkState.reconnecting) return;
    _codeWanted = false;
    if (await connectTo(phone, quiet: true) || over()) return;
    if (_codeWanted) _toIdle('Connect to ${peerName(id)} again with a code');
  }

  Future<void> disconnect() async {
    _attempt++;
    _search++;
    _awaited = null;
    _wantsAuto = false;
    final session = _session;
    _session = null;
    await session?.leave();
    for (final i in history.items) {
      i.sent = false;
      if (i.state == ItemState.active) i.state = ItemState.waiting;
      i.speed = 0;
    }
    _toIdle(null);
  }

  /// A longer text would not fit into one message.
  static const _longestText = 20000;

  void sendText(String peer, String text, {ChatItem? replyTo}) {
    if (text.length > _longestText) {
      var end = _longestText;
      // Emoji take two places and must stay whole.
      if (text.codeUnitAt(end - 1) & 0xFC00 == 0xD800) end--;
      sendText(peer, text.substring(0, end), replyTo: replyTo);
      return sendText(peer, text.substring(end));
    }
    final item = ChatItem(
      id: newId(),
      peer: peer,
      mine: true,
      kind: ItemKind.text,
      text: text,
      replyTo: replyTo?.id,
      quote: replyTo == null ? null : _start(replyTo.summary),
    );
    history.add(item);
    final s = _session;
    if (isConnected && peer == peerId && s != null) {
      unawaited(_dispatch(s, item));
    }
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

  static String _start(String text) =>
      text.length <= 120 ? text : '${text.substring(0, 119)}…';

  /// Sends the same again, to be delivered once that phone is connected.
  void forward(ChatItem item, String peer) {
    if (!item.isFile) return sendText(peer, item.text);
    final source = item.source;
    if (source != null) {
      return sendFiles(peer, [
        PickedFile(source, item.text, item.size, ''),
      ], kind: item.kind);
    }
    history.add(
      ChatItem(
        id: newId(),
        peer: peer,
        mine: true,
        kind: item.kind,
        text: item.text,
        size: item.size,
        state: ItemState.failed,
        error: 'This file is no longer on this phone',
      ),
    );
    notifyListeners();
  }

  /// Removes what has arrived of a file that nobody waits for any more.
  Future<void> _dropPart(ChatItem item) async {
    if (item.mine || !item.isFile || item.state == ItemState.done) return;
    if (isValidTransferId(item.id)) await _store.discard(item.id);
  }

  void _hide(ChatItem item) {
    item
      ..deleted = true
      ..deletedAt = now()
      ..read = true
      ..text = ''
      ..quote = null
      ..source = null;
    if (item.isOpen) item.state = ItemState.cancelled;
    history.changed();
    notifyListeners();
  }

  /// Saved files stay where they are.
  Future<void> deleteForMe(ChatItem item) async {
    await (item.isFile && item.isOpen ? cancel(item) : _dropPart(item));
    _hide(item);
  }

  /// Reaches the other phone now, or when it is connected again.
  Future<void> deleteForBoth(ChatItem item) async {
    if (!item.mine) return;
    item.deletePending = true;
    await deleteForMe(item);
    if (item.peer == peerId && isConnected) _session?.sendDelete(item.id);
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
    }
    await _dropPart(item);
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
    _meeting?.cancel();
    _search++;
    _awaited = null;
    final session = _session;
    _session = null;
    unawaited(_heard?.cancel());
    unawaited(session?.close());
    super.dispose();
  }
}
