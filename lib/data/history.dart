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
    this.replyTo,
    this.quote,
    this.read = false,
    this.readAcked = false,
    this.seen = false,
    this.deleted = false,
    this.deletePending = false,
    this.deletedAt,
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
    replyTo: j['replyTo'] as String?,
    quote: j['quote'] as String?,
    // Version 1 did not keep these: what it received counts as read.
    read: j['read'] as bool? ?? true,
    readAcked: j['readAcked'] as bool? ?? true,
    seen: j['seen'] as bool? ?? false,
    deleted: j['deleted'] as bool? ?? false,
    deletePending: j['deletePending'] as bool? ?? false,
    deletedAt: j['deletedAt'] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(j['deletedAt'] as int),
    time: DateTime.fromMillisecondsSinceEpoch(j['time'] as int),
  );

  final String id, peer;
  final bool mine;
  final ItemKind kind;

  /// The message, or the file's name.
  String text;

  /// The message that this one answers, and the start of its text.
  String? replyTo, quote;

  /// Received: opened on this phone, and the other phone knows.
  bool read, readAcked;

  /// Sent: opened on the other phone.
  bool seen;

  /// Hidden, but remembered so that it does not come back. Pending while
  /// the other phone still has to delete it too.
  bool deleted, deletePending;
  DateTime? deletedAt;
  int size, bytes;

  /// Where the file is on this phone: a path or a content address.
  String? source;
  ItemState state;
  String? error;
  final DateTime time;

  /// Live only, never saved.
  double speed = 0;

  /// Handed to the connection, not yet confirmed. Never saved.
  bool sent = false;

  bool get isUnread =>
      !mine && !read && !deleted && (!isFile || state == ItemState.done);

  /// One line for lists, quotes and notifications.
  String get summary => switch (kind) {
    ItemKind.text => text,
    ItemKind.image => 'Photo: $text',
    ItemKind.video => 'Video: $text',
    ItemKind.voice => 'Voice message',
    ItemKind.file => 'File: $text',
  };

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
    'replyTo': ?replyTo,
    'quote': ?quote,
    'read': read,
    'readAcked': readAcked,
    if (seen) 'seen': true,
    if (deleted) 'deleted': true,
    if (deletePending) 'deletePending': true,
    if (deletedAt case final at?) 'deletedAt': at.millisecondsSinceEpoch,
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
      final old = DateTime.now().subtract(const Duration(days: 30));
      for (final i in j['items'] as List) {
        final item = ChatItem.fromJson(i as Map<String, dynamic>);
        if (item.deleted &&
            !item.deletePending &&
            (item.deletedAt ?? item.time).isBefore(old)) {
          continue;
        }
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
      if (i.peer == peer && !i.deleted) i,
  ];

  int unread(String peer) =>
      items.where((i) => i.peer == peer && i.isUnread).length;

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
    // A save that failed must not stop this one.
    return _saving = _saving.catchError((_) {}).then((_) async {
      final next = File('${_file.path}.new');
      await next.writeAsString(data, flush: true);
      await next.rename(_file.path);
    });
  }
}
