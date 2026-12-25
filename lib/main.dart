import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'app_controller.dart';
import 'data/history.dart';
import 'link/bridge.dart';
import 'ui/chat_screen.dart';
import 'ui/code_dialog.dart';
import 'ui/home_screen.dart';
import 'ui/send_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final dir = await getApplicationSupportDirectory();
  final history = History(File('${dir.path}/history.json'));
  await history.load();
  final app = AppController(Bridge(), history);
  runApp(ShareApp(app));
  unawaited(app.start());
}

class ShareApp extends StatefulWidget {
  const ShareApp(this.app, {super.key});
  final AppController app;
  @override
  State<ShareApp> createState() => _ShareAppState();
}

class _ShareAppState extends State<ShareApp> with WidgetsBindingObserver {
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  final _navigator = GlobalKey<NavigatorState>();
  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    app.addListener(_showNotice);
    _setInFront(WidgetsBinding.instance.lifecycleState);
  }

  @override
  void dispose() {
    app.removeListener(_showNotice);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _showNotice() {
    if (app.sharedFromOutside) {
      app.sharedFromOutside = false;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _navigator.currentState?.pushAndRemoveUntil(
          MaterialPageRoute<void>(builder: (_) => SendScreen(app)),
          (r) => r.isFirst,
        ),
      );
      WidgetsBinding.instance.scheduleFrame();
    }
    if (app.chatToOpen case final peer?) {
      app.chatToOpen = null;
      if (app.chatOpen != peer && app.history.peers.containsKey(peer)) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _navigator.currentState?.pushAndRemoveUntil(
            MaterialPageRoute<void>(builder: (_) => ChatScreen(app, peer)),
            (r) => r.isFirst,
          ),
        );
        WidgetsBinding.instance.scheduleFrame();
      }
    }
    final notice = app.notice;
    if (notice == null) return;
    app.clearNotice();
    _messenger.currentState?.showSnackBar(SnackBar(content: Text(notice)));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _setInFront(state);
  }

  /// A dialog or the notification shade on top leaves the app in front.
  void _setInFront(AppLifecycleState? state) => app.setInFront(
    state == AppLifecycleState.resumed || state == AppLifecycleState.inactive,
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app,
    builder: (context, _) => MaterialApp(
      title: 'Paas',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: _messenger,
      navigatorKey: _navigator,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: switch (app.history.settings['theme']) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      },
      home: HomeScreen(app),
      builder: (context, child) => Stack(
        children: [
          child!,
          Positioned.fill(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 260),
              child: switch (app.codeRequest) {
                final r? => CodeOverlay(r, key: ObjectKey(r)),
                null => const SizedBox.shrink(),
              },
            ),
          ),
        ],
      ),
    ),
  );
}
