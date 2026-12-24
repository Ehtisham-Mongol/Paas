// Draws every screen to .superpowers/shots, to look at them without a phone:
//   flutter test --update-goldens tool/shots.dart
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:offline_share/app_controller.dart';
import 'package:offline_share/data/history.dart';
import 'package:offline_share/engine/connector.dart';
import 'package:offline_share/link/bridge.dart';
import 'package:offline_share/ui/chat_screen.dart';
import 'package:offline_share/ui/code_dialog.dart';
import 'package:offline_share/ui/find_screen.dart';
import 'package:offline_share/ui/home_screen.dart';
import 'package:offline_share/ui/send_screen.dart';
import 'package:offline_share/ui/settings_screen.dart';
import 'package:offline_share/ui/theme.dart';

const ali = 'aaaaaaaa1111', sara = 'bbbbbbbb2222', bilal = 'cccccccc3333';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    Future<void> font(String family, String path) async {
      final bytes = File(path).readAsBytesSync();
      await (FontLoader(
        family,
      )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    }

    await font('FamiljenGrotesk', 'assets/fonts/FamiljenGrotesk.ttf');
    final root = Platform.environment['FLUTTER_ROOT']!;
    await font(
      'MaterialIcons',
      '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
  });

  for (final dark in [false, true]) {
    testWidgets('screens, dark: $dark', (t) async {
      t.view
        ..physicalSize = const Size(780, 1688)
        ..devicePixelRatio = 2;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('offline_share/methods'),
            (c) async => c.method == 'status'
                ? {
                    'bluetooth': true,
                    'wifi': true,
                    'location': true,
                    'permitted': true,
                  }
                : null,
          );
      final h = History(
        File('${Directory.systemTemp.path}/none.json'),
        saveDelay: const Duration(hours: 1),
      );
      h.settings.addAll({'id': '5' * 32, 'name': 'Hamza'});
      h.peers[ali] = KnownPeer(ali, 'Ali', '');
      h.peers[sara] = KnownPeer(sara, 'Sara', '');
      h.peers[bilal] = KnownPeer(bilal, 'Bilal', '');
      final app = AppController(Bridge(), h)..started = true;
      final now = DateTime.now();
      final day = DateTime(now.year, now.month, now.day, 14, 5);
      ChatItem say(
        String id,
        String peer,
        String text,
        int minute, {
        bool mine = false,
        String? quote,
      }) => ChatItem(
        id: id,
        peer: peer,
        mine: mine,
        kind: ItemKind.text,
        text: text,
        state: ItemState.done,
        time: day.add(Duration(minutes: minute)),
        replyTo: quote == null ? null : '1',
        quote: quote,
        read: peer == ali,
      );
      h
        ..add(say('b', bilal, 'Assignment bhej do please', -2000)..read = true)
        ..add(say('s1', sara, 'Kal milte hain', -60))
        ..add(say('s2', sara, 'Notes le aana', -58))
        ..add(say('1', ali, 'Can you send the trip video?', 0))
        ..add(
          say(
            '2',
            ali,
            'Yes, sending it now',
            1,
            mine: true,
            quote: 'Can you send the trip video?',
          )..seen = true,
        )
        ..add(
          ChatItem(
            id: 'f',
            peer: ali,
            mine: true,
            kind: ItemKind.video,
            text: 'northern-areas.mp4',
            size: 840 << 20,
            bytes: 512 << 20,
            state: ItemState.active,
            time: day.add(const Duration(minutes: 2)),
          )..speed = 38e6,
        )
        ..add(say('3', ali, 'Great, thank you!', 3))
        ..add(say('4', ali, 'Tell me when it is there', 4, mine: true));
      app.nearby[sara.substring(0, 8)] = NearbyPhone(
        'x',
        sara.substring(0, 8),
        'Sara',
      );

      Future<void> shot(String name, Widget screen) async {
        await t.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            debugShowCheckedModeBanner: false,
            theme: buildTheme(dark ? Brightness.dark : Brightness.light),
            home: screen,
          ),
        );
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        await t.pump(const Duration(seconds: 1));
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
            '../.superpowers/shots/$name${dark ? '-dark' : ''}.png',
          ),
        );
      }

      app
        ..peerId = ali
        ..link = LinkState.connected
        ..slow = null;
      await shot('home', HomeScreen(app));
      await shot('chat', ChatScreen(app, ali));
      await t.longPress(find.text('Great, thank you!'));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile(
          '../.superpowers/shots/menu${dark ? '-dark' : ''}.png',
        ),
      );
      await shot('settings', SettingsScreen(app));
      app
        ..peerId = null
        ..link = LinkState.idle
        ..slow = SlowReason.settingUp;
      await shot('find', FindScreen(app));
      app.addShared([
        PickedFile('content://x', 'trip.jpg', 2 << 20, 'image/jpeg'),
      ]);
      await shot('send', SendScreen(app));
      await shot('code', CodeOverlay(CodeRequest('482913', 'Sara')));
      h.peers.clear();
      h.items.clear();
      await shot('first', HomeScreen(app));
      await t.pumpWidget(const SizedBox());
      await t.runAsync(h.save);
      app.dispose();
      await t.pump(const Duration(seconds: 5));
      t.view.reset();
    });
  }
}
