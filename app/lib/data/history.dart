import 'dart:async';
import 'dart:convert';
import 'dart:io';

enum ItemKind { text, file, image, video, voice }

enum ItemState { waiting, active, paused, done, failed, cancelled }

class ChatItem {
  ChatItem({
    required this.id,
    required this.peer,
    required this.mine,
    required this.kind,
    required this.text,
    this.size = 0,
    this.bytes = 0,
    this.source,
    this.state = ItemState.waiting,
    this.error,
    DateTime? time,
  }) : time = time ?? DateTime.now();

  factory ChatItem.fromJson(Map<String, dynamic> j) => ChatItem(
    id: j['id'] as String,
    peer: j['peer'] as String,
    mine: j['mine'] as bool,
    kind: ItemKind.values.byName(j['kind'] as String),
    text: j['text'] as String,
    size: j['size'] as int,
    bytes: j['bytes'] as int,
    source: j['source'] as String?,
    state: ItemState.values.byName(j['state'] as String),
    error: j['error'] as String?,
    time: DateTime.fromMillisecondsSinceEpoch(j['time'] as int),
  );

  final String id, peer;
  final bool mine;
  final ItemKind kind;

  /// The message, or the file's name.
  final String text;
  int size, bytes;

  /// Where the file is on this phone: a path or a content address.
  String? source;
  ItemState state;
  String? error;
  final DateTime time;

  /// Live only, never saved.
  double speed = 0;

  bool get isFile => kind != ItemKind.text;
  bool get isOpen =>
      state == ItemState.waiting ||
      state == ItemState.active ||
      state == ItemState.paused;

  Map<String, dynamic> toJson() => {
    'id': id,
    'peer': peer,
    'mine': mine,
    'kind': kind.name,
    'text': text,
    'size': size,
    'bytes': bytes,
    'source': source,
    'state': state.name,
    'error': error,
    'time': time.millisecondsSinceEpoch,
  };
}

class KnownPeer {
  KnownPeer(this.id, this.name, this.secret);
  final String id;
  String name;

  /// Base64 key that lets this phone reconnect without a code.
  String secret;
}

/// Chats, known phones and settings, kept in one file on this phone.
class History {
  History(this._file, {this.saveDelay = const Duration(seconds: 1)});
  final Duration saveDelay;
  final File _file;
  final items = <ChatItem>[];
  final peers = <String, KnownPeer>{};
  final settings = <String, dynamic>{};
  final _byId = <String, ChatItem>{};
  Timer? _timer;
  Future<void> _saving = Future.value();

  Future<void> load() async {
    if (!await _file.exists()) return;
    try {
      final j = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      settings.addAll(j['settings'] as Map<String, dynamic>);
      for (final p in j['peers'] as List) {
        peers[p['id'] as String] = KnownPeer(
          p['id'] as String,
          p['name'] as String,
          p['secret'] as String,
        );
      }
      for (final i in j['items'] as List) {
        final item = ChatItem.fromJson(i as Map<String, dynamic>);
        if (item.state == ItemState.active) item.state = ItemState.waiting;
        items.add(item);
        _byId[item.id] = item;
      }
    } on Object catch (_) {
      // Keep an unreadable file for recovery instead of overwriting it.
      await _file.rename('${_file.path}.bad');
    }
  }

  ChatItem? operator [](String id) => _byId[id];

  void add(ChatItem item) {
    items.add(item);
    _byId[item.id] = item;
    changed();
  }

  void removeChat(String peer) {
    items.removeWhere((i) => i.peer == peer);
    _byId.removeWhere((_, i) => i.peer == peer);
    changed();
  }

  List<ChatItem> chat(String peer) => [
    for (final i in items)
      if (i.peer == peer) i,
  ];

  /// Saves soon; many changes in a row are written once.
  void changed() => _timer ??= Timer(saveDelay, save);

  Future<void> save() {
    _timer?.cancel();
    _timer = null;
    final data = jsonEncode({
      'settings': settings,
      'peers': [
        for (final p in peers.values)
          {'id': p.id, 'name': p.name, 'secret': p.secret},
      ],
      'items': items,
    });
    return _saving = _saving.then((_) async {
      final next = File('${_file.path}.new');
      await next.writeAsString(data, flush: true);
      await next.rename(_file.path);
    });
  }
}
