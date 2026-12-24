import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../data/history.dart';
import 'chat_screen.dart';
import 'discover_screen.dart';
import 'motion.dart';
import 'send_screen.dart';
import 'settings_screen.dart';
import 'theme.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen(this.app, {super.key});
  final AppController app;

  void _chat(BuildContext context, String peer) =>
      Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => ChatScreen(app, peer)));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app,
    builder: (context, _) {
      final last = <String, ChatItem>{
        for (final i in app.history.items) i.peer: i,
      };
      final chats = app.history.peers.values.toList()
        ..sort((a, b) {
          final x = last[a.id]?.time, y = last[b.id]?.time;
          if (x == null || y == null) return x == y ? 0 : (x == null ? 1 : -1);
          return y.compareTo(x);
        });
      return Scaffold(
        appBar: AppBar(
          title: const Text('Offline Share'),
          actions: [
            IconButton(
              tooltip: 'Settings',
              icon: const Icon(Icons.settings_outlined),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => SettingsScreen(app)),
              ),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            _ChoicePanel(
              title: 'Send',
              detail: 'Photos, videos, files and messages',
              icon: Icons.arrow_upward_rounded,
              color: Palette.peacock,
              ink: Colors.white,
              outward: true,
              open: (_) => SendScreen(app),
            ),
            const SizedBox(height: 12),
            _ChoicePanel(
              title: 'Receive',
              detail: 'Let a nearby phone find this one',
              icon: Icons.arrow_downward_rounded,
              color: Palette.marigold,
              ink: Palette.ink,
              outward: false,
              open: (_) => app.isConnected
                  ? ChatScreen(app, app.peerId!)
                  : DiscoverScreen(app, sending: false),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeOut,
              child: app.isConnected
                  ? Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        tileColor: Theme.of(context)
                            .colorScheme
                            .primaryContainer,
                        leading: const Icon(Icons.link),
                        title: Text(
                          'Connected to ${app.peerName(app.peerId!)}',
                        ),
                        subtitle: const Text('Tap to open the chat'),
                        onTap: () => _chat(context, app.peerId!),
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
            if (chats.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 28, 4, 4),
                child: Text(
                  'Recent',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              for (final c in chats)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: CircleAvatar(
                    child: Text(c.name.isEmpty ? '?' : c.name.characters.first),
                  ),
                  title: Text(c.name),
                  subtitle: Text(
                    last[c.id]?.text ?? 'No messages yet',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: last[c.id] == null
                      ? null
                      : Text(clockText(last[c.id]!.time)),
                  onTap: () => _chat(context, c.id),
                ),
            ],
          ],
        ),
      );
    },
  );
}

class _ChoicePanel extends StatefulWidget {
  const _ChoicePanel({
    required this.title,
    required this.detail,
    required this.icon,
    required this.color,
    required this.ink,
    required this.outward,
    required this.open,
  });
  final String title, detail;
  final IconData icon;
  final Color color, ink;
  final bool outward;
  final WidgetBuilder open;
  @override
  State<_ChoicePanel> createState() => _ChoicePanelState();
}

class _ChoicePanelState extends State<_ChoicePanel> {
  bool _down = false;

  void _open() {
    final box = context.findRenderObject()! as RenderBox;
    final origin = box.localToGlobal(
      Offset(box.size.width - 52, box.size.height / 2),
    );
    Navigator.of(context).push(RevealRoute<void>(origin, widget.open));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      child: AnimatedScale(
        scale: _down ? .97 : 1,
        duration: const Duration(milliseconds: 120),
        child: Material(
          color: widget.color,
          borderRadius: BorderRadius.circular(24),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: _open,
            onHighlightChanged: (v) => setState(() => _down = v),
            child: Stack(
              children: [
                Positioned.fill(
                  child: SignalRings(
                    color: widget.ink,
                    outward: widget.outward,
                    fromRight: 52,
                    reach: 170,
                    innerRadius: 30,
                    period: const Duration(seconds: 6),
                  ),
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: 176,
                    minWidth: double.infinity,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(22),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FittedBox(
                                child: Text(
                                  widget.title,
                                  style: text.displayMedium?.copyWith(
                                    color: widget.ink,
                                    fontWeight: FontWeight.w700,
                                    height: 1,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                widget.detail,
                                style: text.bodyLarge?.copyWith(
                                  color: widget.ink,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 16),
                        Container(
                          width: 60,
                          height: 60,
                          decoration: BoxDecoration(
                            color: widget.ink,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            widget.icon,
                            color: widget.color,
                            size: 32,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
