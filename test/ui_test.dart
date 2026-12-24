import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_share/app_controller.dart';
import 'package:offline_share/data/history.dart';
import 'package:offline_share/engine/connector.dart';
import 'package:offline_share/link/bridge.dart';
import 'package:offline_share/main.dart';
import 'package:offline_share/ui/chat_item_view.dart';
import 'package:offline_share/ui/chat_screen.dart';
import 'package:offline_share/ui/code_dialog.dart';
import 'package:offline_share/ui/find_screen.dart';
import 'package:offline_share/ui/home_screen.dart';
import 'package:offline_share/ui/send_screen.dart';
import 'package:offline_share/ui/settings_screen.dart';
import 'package:offline_share/ui/theme.dart';

const ali = 'aaaaaaaa1111', sara = 'bbbbbbbb2222';

ChatItem file(ItemState state, {int bytes = 0, bool mine = true}) => ChatItem(
  id: 'f',
  peer: ali,
  mine: mine,
  kind: ItemKind.file,
  text: 'shaadi.mp4',
  size: 1000 << 20,
  bytes: bytes,
  state: state,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = File('assets/fonts/FamiljenGrotesk.ttf').readAsBytesSync();
    await (FontLoader(
      'FamiljenGrotesk',
    )..addFont(Future.value(ByteData.sublistView(font)))).load();
  });
  late Directory tmp;
  final calls = <String>[];
  var wifi = true, permitted = true, batteryFree = true;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ui');
    calls.clear();
    wifi = permitted = batteryFree = true;
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  AppController controller() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('offline_share/methods'),
          (call) async {
            calls.add(call.method);
            return switch (call.method) {
              'status' => {
                'bluetooth': true,
                'wifi': wifi,
                'location': true,
                'permitted': permitted,
              },
              'requestPermissions' || 'enableBluetooth' => true,
              'batteryFree' => batteryFree,
              _ => null,
            };
          },
        );
    final h = History(
      File('${tmp.path}/h.json'),
      // Real file writes never finish under the test's fake clock.
      saveDelay: const Duration(hours: 1),
    );
    h.settings.addAll({'id': 'a' * 32, 'name': 'Mera phone'});
    h.peers[ali] = KnownPeer(ali, 'Ali ka phone', '');
    return AppController(Bridge(), h);
  }

  test('sizes and times read naturally', () {
    expect(sizeText(500), '500 B');
    expect(sizeText(1536), '1.5 KB');
    expect(sizeText(5 * 1024 * 1024 * 1024), '5.0 GB');
    expect(timeLeftText(100, 0), '');
    expect(timeLeftText(300, 10), '30 sec left');
    expect(timeLeftText(7500, 1), '2 hr 5 min left');
  });

  test('history survives a restart, unfinished files wait again', () async {
    final path = File('${tmp.path}/x.json');
    final h = History(path)..settings['name'] = 'سعد';
    h.add(file(ItemState.active, bytes: 5));
    await h.save();
    final again = History(path);
    await again.load();
    expect(again.settings['name'], 'سعد');
    expect(again['f']!.state, ItemState.waiting);
    expect(again['f']!.bytes, 5);
  });

  test('a damaged history file is kept aside, not overwritten', () async {
    final path = File('${tmp.path}/x.json')..writeAsStringSync('{oops');
    await History(path).load();
    expect(File('${path.path}.bad').existsSync(), isTrue);
  });

  ChatItem text(
    String id,
    String words, {
    bool mine = false,
    ItemState state = ItemState.done,
    DateTime? time,
    String? replyTo,
    String? quote,
  }) => ChatItem(
    id: id,
    peer: ali,
    mine: mine,
    kind: ItemKind.text,
    text: words,
    state: state,
    time: time,
    replyTo: replyTo,
    quote: quote,
  );

  void live(AppController app, {SlowReason? slow}) => app
    ..peerId = ali
    ..link = LinkState.connected
    ..slow = slow;

  Future<void> settle(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 700));
  }

  /// Closes the app before the test's clock is checked for leftovers.
  Future<void> close(WidgetTester t, AppController app) async {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(app.history.save);
    app.dispose();
    await t.pump(const Duration(seconds: 5));
  }

  void size(WidgetTester t, double w, double h) {
    t.view
      ..physicalSize = Size(w, h)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  testWidgets('a moving file shows progress, speed and time left', (t) async {
    final item = file(ItemState.active, bytes: 250 << 20)
      ..speed = 50.0 * (1 << 20);
    var paused = false;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatItemView(
            item,
            ItemActions(
              open: (_) {},
              togglePause: (_) => paused = true,
              cancel: (_) {},
              retry: (_) {},
              thumbnail: (_) async => null,
            ),
          ),
        ),
      ),
    );
    expect(find.textContaining('250 MB of 1000 MB'), findsOne);
    expect(find.textContaining('50 MB/s, 15 sec left'), findsOne);
    expect(
      t
          .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
          .widthFactor,
      .25,
    );
    await t.tap(find.byTooltip('Pause'));
    expect(paused, isTrue);
  });

  testWidgets('ticks say waiting, sent, delivered and seen', (t) async {
    Future<void> shows(ChatItem i, String label) async {
      await t.pumpWidget(
        MaterialApp(
          home: Ticks(i, color: Colors.black, seen: Colors.yellow),
        ),
      );
      expect(find.bySemanticsLabel(label), findsOne);
    }

    await shows(
      text('a', 'x', mine: true, state: ItemState.waiting),
      'Waiting',
    );
    await shows(
      text('a', 'x', mine: true, state: ItemState.waiting)..sent = true,
      'Sent',
    );
    await shows(text('a', 'x', mine: true), 'Delivered');
    await shows(text('a', 'x', mine: true)..seen = true, 'Seen');
    await shows(
      text('a', 'x', mine: true, state: ItemState.failed),
      'Not sent',
    );
  });

  testWidgets('a typed message appears and waits for a connection', (t) async {
    final app = controller();
    await t.pumpWidget(MaterialApp(home: ChatScreen(app, ali)));
    await t.enterText(find.byType(TextField), 'Salam');
    await t.pump();
    await t.tap(find.byTooltip('Send'));
    await settle(t);
    expect(find.text('Salam'), findsOne);
    expect(find.text('Not connected'), findsOne);
    expect(find.textContaining('Messages wait here until'), findsOne);
    expect(app.history.items.single.state, ItemState.waiting);
    await close(t, app);
  });

  testWidgets('the pairing code is shown and answered', (t) async {
    final app = controller();
    await t.pumpWidget(ShareApp(app));
    app.codeRequest = CodeRequest('012345', 'Ali ka phone');
    app.setSetting('theme', 'dark');
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.bySemanticsLabel('0 1 2 3 4 5'), findsOne);
    await t.tap(find.text('Yes, the codes match'));
    expect(await app.codeRequest!.answered, isTrue);
    app.codeRequest = null;
    await close(t, app);
  });

  testWidgets('home shows nearby phones, chats, unread and progress', (
    t,
  ) async {
    final app = controller();
    app.history.peers[sara] = KnownPeer(sara, 'Sara', '');
    app.history
      ..add(text('1', 'Salam'))
      ..add(text('2', 'Kidhar ho?'));
    app.nearby[ali.substring(0, 8)] = NearbyPhone(
      'x',
      ali.substring(0, 8),
      '?',
    );
    await t.pumpWidget(ShareApp(app));
    await settle(t);
    expect(find.text('Paas'), findsOne);
    expect(find.text('Near you'), findsOne);
    expect(find.text('Connect'), findsOne);
    expect(find.text('Kidhar ho?'), findsOne);
    expect(find.bySemanticsLabel(RegExp('2 unread')), findsOne);
    expect(find.text('No messages yet'), findsOne);

    app.history.add(file(ItemState.active, bytes: 100 << 20));
    live(app);
    app.setSetting('x', 1);
    await settle(t);
    expect(find.text('Connected'), findsOne);
    expect(find.text('Sending shaadi.mp4'), findsOne);
    expect(find.byType(TransferBar), findsOne);
    await close(t, app);
  });

  testWidgets('a deleted message is not the last one on home', (t) async {
    final app = controller();
    app.history
      ..add(text('1', 'Stays'))
      ..add(text('2', 'Gone')..deleted = true);
    await t.pumpWidget(ShareApp(app));
    await settle(t);
    expect(find.text('Stays'), findsOne);
    expect(find.text('Gone'), findsNothing);
    await close(t, app);
  });

  testWidgets('an empty home explains the first step', (t) async {
    final app = controller();
    app.history.peers.clear();
    await t.pumpWidget(ShareApp(app));
    await settle(t);
    expect(find.text('Start your first chat'), findsOne);
    await t.tap(find.text('New'));
    await settle(t);
    expect(find.text('Looking for phones'), findsOne);
    expect(find.textContaining('"Mera phone"'), findsNothing);
    await close(t, app);
  });

  testWidgets('home asks for permission only when its button is tapped', (
    t,
  ) async {
    permitted = false;
    final app = controller();
    await t.pumpWidget(ShareApp(app));
    await settle(t);
    expect(calls, isNot(contains('requestPermissions')));
    await t.tap(find.text('Allow'));
    await settle(t);
    expect(calls, contains('requestPermissions'));
    await close(t, app);
  });

  testWidgets('sending starts with a choice, then a phone', (t) async {
    final app = controller();
    await t.pumpWidget(ShareApp(app));
    await settle(t);
    await t.tap(find.text('Send files'));
    await settle(t);
    expect(find.text('What do you want to send?'), findsOne);
    final go = find.widgetWithText(FilledButton, 'Choose a phone');
    expect(t.widget<FilledButton>(go).onPressed, isNull);
    app.addShared([PickedFile('content://x', 'trip.jpg', 2048, 'image/jpeg')]);
    await settle(t);
    expect(find.text('1 file, 2.0 KB'), findsOne);
    await t.tap(go);
    await settle(t);
    expect(find.text('Find a phone'), findsOne);
    await close(t, app);
  });

  testWidgets('files shared from another app ask for a phone', (t) async {
    final app = controller();
    await t.pumpWidget(ShareApp(app));
    await settle(t);
    app
      ..sharedFromOutside = true
      ..addShared([PickedFile('content://x', 'trip.jpg', 2048, 'image/jpeg')]);
    await settle(t);
    await settle(t);
    expect(find.text('trip.jpg'), findsOne);
    expect(find.text('Choose a phone'), findsOne);
    await close(t, app);
  });

  testWidgets('a tapped notification opens its chat once', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final app = controller();
    app.history.add(text('1', 'Salam'));
    await t.pumpWidget(ShareApp(app));
    await settle(t);
    app
      ..chatToOpen = ali
      ..setSetting('x', 1);
    await settle(t);
    await settle(t);
    expect(find.byType(ChatScreen), findsOne);
    expect(app.unread(ali), 0);
    app
      ..chatToOpen = ali
      ..setSetting('x', 2);
    await settle(t);
    expect(app.chatToOpen, isNull);
    expect(find.byType(ChatScreen), findsOne);
    await close(t, app);
  });

  testWidgets('finding a phone while connected offers to disconnect', (
    t,
  ) async {
    final app = controller();
    live(app);
    await t.pumpWidget(MaterialApp(home: FindScreen(app)));
    await settle(t);
    expect(find.text('You are connected to Ali ka phone'), findsOne);
    expect(find.text('Disconnect from Ali ka phone'), findsOne);
    await close(t, app);
  });

  testWidgets('shared files go only to the phone that was chosen', (t) async {
    final app = controller();
    app.history.peers[sara] = KnownPeer(sara, 'Sara', '');
    await t.pumpWidget(ShareApp(app));
    await settle(t);
    app
      ..sharedFromOutside = true
      ..addShared([PickedFile('content://x', 'trip.jpg', 2048, 'image/jpeg')]);
    await settle(t);
    await settle(t);
    await t.tap(find.text('Choose a phone'));
    await settle(t);
    // Ali's phone connects by itself.
    live(app);
    app.setSetting('x', 1);
    await settle(t);
    expect(app.history.items, isEmpty);
    expect(find.byType(ChatScreen), findsNothing);
    await t.tap(find.text('Send to Ali ka phone'));
    await settle(t);
    expect(app.history.chat(ali).single.text, 'trip.jpg');
    expect(app.sharedFiles, isEmpty);
    await close(t, app);
  });

  testWidgets('a notification does not send picked files to its chat', (
    t,
  ) async {
    final app = controller();
    await t.pumpWidget(ShareApp(app));
    await settle(t);
    await t.tap(find.text('Send files'));
    await settle(t);
    app.addShared([PickedFile('content://x', 'trip.jpg', 2048, 'image/jpeg')]);
    await settle(t);
    app
      ..chatToOpen = ali
      ..setSetting('x', 1);
    await settle(t);
    await settle(t);
    expect(find.byType(ChatScreen), findsOne);
    expect(app.history.items, isEmpty);
    expect(app.sharedFiles, isEmpty);
    await close(t, app);
  });

  testWidgets('sharing again replaces what was picked before', (t) async {
    final app = controller();
    await t.pumpWidget(ShareApp(app));
    await settle(t);
    for (final name in ['one.jpg', 'two.jpg']) {
      app.shareIn([PickedFile('content://x', name, 2048, 'image/jpeg')], null);
      await settle(t);
      await settle(t);
    }
    expect(find.text('one.jpg'), findsNothing);
    expect(find.text('two.jpg'), findsOne);
    expect(app.sharedFiles.single.name, 'two.jpg');
    await close(t, app);
  });

  testWidgets('a press offers what fits the message', (t) async {
    final app = controller();
    app.history
      ..add(text('1', 'Theirs'))
      ..add(text('2', 'Mine', mine: true))
      ..add(file(ItemState.done));
    await t.pumpWidget(MaterialApp(home: ChatScreen(app, ali)));
    await settle(t);

    await t.longPress(find.text('Theirs'));
    await settle(t);
    for (final a in ['Reply', 'Forward', 'Copy', 'Delete']) {
      expect(find.text(a), findsOne);
    }
    await t.tap(find.text('Delete'));
    await settle(t);
    expect(find.text('Delete for me'), findsOne);
    expect(find.textContaining('Delete for me and'), findsNothing);
    await t.tap(find.text('Keep'));
    await settle(t);

    await t.longPress(find.text('shaadi.mp4'));
    await settle(t);
    expect(find.text('Copy'), findsNothing);
    await t.tap(find.text('Delete'));
    await settle(t);
    expect(find.textContaining('already saved on a phone stay'), findsOne);
    expect(find.text('Delete for me and Ali ka phone'), findsOne);
    await t.tap(find.text('Delete for me'));
    await settle(t);
    expect(find.text('shaadi.mp4'), findsNothing);
    await close(t, app);
  });

  testWidgets('a reply carries its quote, a tap on it goes back', (t) async {
    size(t, 360, 640);
    final app = controller();
    app.history.add(text('q', 'The very first question'));
    for (var n = 0; n < 60; n++) {
      app.history.add(text('n$n', 'Filler $n', mine: n.isEven));
    }
    await t.pumpWidget(MaterialApp(home: ChatScreen(app, ali)));
    await settle(t);
    await t.longPress(find.text('Filler 59'));
    await settle(t);
    await t.tap(find.text('Reply'));
    await settle(t);
    expect(find.byTooltip('Do not reply'), findsOne);
    await t.enterText(find.byType(TextField), 'An answer');
    await t.pump();
    await t.tap(find.byTooltip('Send'));
    await settle(t);
    expect(find.byTooltip('Do not reply'), findsNothing);
    expect(app.history.items.last.replyTo, 'n59');
    expect(app.history.items.last.quote, 'Filler 59');

    app.history.add(
      text('back', 'Old one', replyTo: 'q', quote: 'The very first question'),
    );
    app.setSetting('x', 1);
    await settle(t);
    await t.tap(find.text('The very first question'));
    for (var n = 0; n < 40; n++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    // The message itself is on screen now, the quote far below.
    expect(find.text('The very first question').hitTestable(), findsOne);
    expect(find.text('Old one'), findsNothing);
    await close(t, app);
  });

  testWidgets('forwarding asks for a phone and says when it goes', (t) async {
    final app = controller();
    app.history.peers[sara] = KnownPeer(sara, 'Sara', '');
    app.history.add(text('1', 'Theirs'));
    await t.pumpWidget(MaterialApp(home: ChatScreen(app, ali)));
    await settle(t);
    await t.longPress(find.text('Theirs'));
    await settle(t);
    await t.tap(find.text('Forward'));
    await settle(t);
    await t.tap(find.text('Sara'));
    await settle(t);
    expect(find.text('Goes to Sara when you are connected'), findsOne);
    expect(app.history.chat(sara).single.text, 'Theirs');
    await close(t, app);
  });

  testWidgets('the battery hint shows once and can be skipped', (t) async {
    batteryFree = false;
    final app = controller();
    await t.pumpWidget(ShareApp(app));
    await settle(t);
    expect(find.text('Open battery settings'), findsOne);
    await t.tap(find.text('Not now'));
    await settle(t);
    await app.refresh();
    await settle(t);
    expect(find.text('Open battery settings'), findsNothing);
    await close(t, app);
  });

  testWidgets('a voice message is recorded or dropped', (t) async {
    final app = controller();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('offline_share/methods'),
          (c) async {
            calls.add(c.method);
            return c.method == 'voiceStart' ? true : null;
          },
        );
    await t.pumpWidget(MaterialApp(home: ChatScreen(app, ali)));
    await settle(t);
    await t.tap(find.byTooltip('Record a voice message'));
    await settle(t);
    expect(find.text('Recording'), findsOne);
    await t.tap(find.text('Cancel'));
    await settle(t);
    expect(calls, contains('voiceStop'));
    expect(find.text('Recording'), findsNothing);
    expect(app.history.items, isEmpty);
    await close(t, app);
  });

  testWidgets('a slow chat says why and offers the way out', (t) async {
    size(t, 320, 568);
    final app = controller();
    live(app);
    await t.pumpWidget(MaterialApp(home: ChatScreen(app, ali)));
    await settle(t);
    expect(find.text('Connected, full speed'), findsOne);
    for (final (why, words, action) in [
      (SlowReason.settingUp, 'Connected, starting Wi-Fi', null),
      (SlowReason.wifiOffHere, 'Wi-Fi is off, so', 'Turn on'),
      (SlowReason.wifiOffThere, 'off on the other phone', null),
      (SlowReason.oldVersion, 'newest Paas', null),
      (SlowReason.failed, 'did not start', 'Try again'),
    ]) {
      app
        ..slow = why
        ..setSetting('x', why.name);
      await t.pump();
      expect(find.textContaining(words), findsOne);
      if (action != null) expect(find.text(action), findsOne);
      expect(t.takeException(), isNull);
    }
    await close(t, app);
  });

  for (final dark in [false, true]) {
    testWidgets('every screen fits a small phone at 2x text, dark: $dark', (
      t,
    ) async {
      size(t, 320, 568);
      batteryFree = false;
      final app = controller()..started = true;
      app.history.peers[sara] = KnownPeer(
        sara,
        'Sara with a very long name',
        '',
      );
      app.history
        ..add(text('0', 'Kal', time: DateTime(2026, 1, 2)))
        ..add(text('1', 'Theirs', replyTo: '0', quote: 'Kal ' * 20))
        ..add(
          file(ItemState.failed, mine: false)
            ..error = 'Phone mein jagah khatam',
        )
        ..add(
          ChatItem(
            id: 'g',
            peer: ali,
            mine: true,
            kind: ItemKind.file,
            text: 'a very long file name indeed.mp4',
            size: 1 << 30,
            bytes: 9 << 20,
            state: ItemState.active,
          )..speed = 9e6,
        );
      for (var i = 0; i < 8; i++) {
        app.nearby['$i'] = NearbyPhone('a$i', '$i', 'Phone number $i');
      }
      app.addShared([
        PickedFile(
          'content://x',
          'a long picture name.jpg',
          2048,
          'image/jpeg',
        ),
      ]);
      Future<void> show(Widget screen) async {
        await t.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            theme: buildTheme(dark ? Brightness.dark : Brightness.light),
            builder: (c, child) => MediaQuery(
              data: MediaQuery.of(c).copyWith(
                textScaler: const TextScaler.linear(2),
                disableAnimations: true,
              ),
              child: child!,
            ),
            home: screen,
          ),
        );
        await settle(t);
        expect(t.takeException(), isNull, reason: '$screen');
      }

      await show(HomeScreen(app));
      await show(SendScreen(app));
      await show(FindScreen(app));
      await show(SettingsScreen(app));
      await show(CodeOverlay(CodeRequest('012345', 'Sara with a long name')));
      app.takeShared();
      live(app, slow: SlowReason.wifiOffHere);
      await show(HomeScreen(app));
      await show(FindScreen(app));
      await show(SendScreen(app));
      await show(ChatScreen(app, ali));
      await t.longPress(find.text('a very long file name indeed.mp4'));
      await settle(t);
      await t.tap(find.text('Delete'));
      await settle(t);
      expect(t.takeException(), isNull);
      await close(t, app);
    });
  }
}
