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
import 'package:offline_share/ui/discover_screen.dart';
import 'package:offline_share/ui/theme.dart';

ChatItem file(ItemState state, {int bytes = 0, bool mine = true}) => ChatItem(
  id: 'f',
  peer: 'p',
  mine: mine,
  kind: ItemKind.file,
  text: 'shaadi.mp4',
  size: 1000 << 20,
  bytes: bytes,
  state: state,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('ui'));
  tearDown(() => tmp.deleteSync(recursive: true));

  AppController controller() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('offline_share/methods'),
          (_) async => null,
        );
    final h = History(
      File('${tmp.path}/h.json'),
      // Real file writes never finish under the test's fake clock.
      saveDelay: const Duration(hours: 1),
    );
    h.settings.addAll({'id': 'a' * 32, 'name': 'Mera phone'});
    h.peers['p'] = KnownPeer('p', 'Ali ka phone', '');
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
    expect(find.textContaining('250 MB / 1000 MB'), findsOne);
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

  testWidgets('a typed message appears and waits for a connection', (t) async {
    final app = controller();
    await t.pumpWidget(MaterialApp(home: ChatScreen(app, 'p')));
    await t.enterText(find.byType(TextField), 'Salam');
    await t.pump();
    await t.tap(find.byTooltip('Send'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('Salam'), findsOne);
    expect(find.text('Not connected'), findsOne);
    expect(app.history.items.single.state, ItemState.waiting);
    await t.runAsync(app.history.save);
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
    await t.runAsync(app.history.save);
  });

  testWidgets('home offers Send and Receive, sending starts with a choice', (
    t,
  ) async {
    final app = controller();
    await t.pumpWidget(ShareApp(app));
    expect(find.text('Receive'), findsOne);
    await t.tap(find.text('Send'));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.text('What do you want to send?'), findsOne);
    final go = find.widgetWithText(FilledButton, 'Choose a phone');
    expect(t.widget<FilledButton>(go).onPressed, isNull);
    app.addShared([PickedFile('content://x', 'trip.jpg', 2048, 'image/jpeg')]);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.text('trip.jpg'), findsOne);
    expect(find.text('1 file, 2.0 KB'), findsOne);
    expect(t.widget<FilledButton>(go).onPressed, isNotNull);
    await t.runAsync(app.history.save);
  });

  for (final sending in [true, false]) {
    testWidgets('radar fits a small phone, sending: $sending', (t) async {
      t.view
        ..physicalSize = const Size(320, 560)
        ..devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final app = controller()
        ..started = true
        ..ready = true
        ..bluetoothOn = true
        ..wifiOn = true;
      await t.pumpWidget(
        MaterialApp(home: DiscoverScreen(app, sending: sending)),
      );
      await t.pump(const Duration(milliseconds: 100));
      app
        ..permitted = true
        ..ready = true
        ..bluetoothOn = true
        ..wifiOn = true
        ..problem = null;
      for (var i = 0; i < 8; i++) {
        app.nearby['$i'] = NearbyPhone('a$i', '$i', 'Phone number $i');
      }
      app.setSetting('x', 1);
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      expect(t.takeException(), isNull);
      expect(
        find.text(sending ? 'Tap a phone to send' : 'Ready to receive'),
        findsOne,
      );
      expect(find.text('Phone number 7'), sending ? findsOne : findsNothing);
      await t.pumpWidget(const SizedBox());
      await t.runAsync(app.history.save);
    });
  }

  testWidgets('a slow chat says why and offers the way out', (t) async {
    t.view
      ..physicalSize = const Size(320, 560)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final app = controller()
      ..peerId = 'p'
      ..link = LinkState.connected;
    await t.pumpWidget(MaterialApp(home: ChatScreen(app, 'p')));
    expect(find.text('Fast, direct Wi-Fi'), findsOne);
    for (final (why, words, action) in [
      (SlowReason.wifiOffHere, 'Wi-Fi is off, so', 'Turn on'),
      (SlowReason.wifiOffThere, 'off on the other phone', null),
      (SlowReason.oldVersion, 'newest Offline Share', null),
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
    await t.runAsync(app.history.save);
  });

  testWidgets('fits a small phone with large text', (t) async {
    t.view
      ..physicalSize = const Size(320, 560)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final app = controller();
    app.history
      ..add(
        file(ItemState.failed, mine: false)..error = 'Phone mein jagah khatam',
      )
      ..add(file(ItemState.active, bytes: 9 << 20)..speed = 9e6);
    await t.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(320, 560),
          textScaler: TextScaler.linear(1.6),
        ),
        child: MaterialApp(home: ChatScreen(app, 'p')),
      ),
    );
    expect(t.takeException(), isNull);
    await t.runAsync(app.history.save);
  });
}
