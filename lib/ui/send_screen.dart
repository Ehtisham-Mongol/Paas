import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../link/bridge.dart';
import 'chat_screen.dart';
import 'find_screen.dart';
import 'motion.dart';
import 'theme.dart';

/// Step one of sending: choose what to send.
class SendScreen extends StatefulWidget {
  const SendScreen(this.app, {super.key});
  final AppController app;
  @override
  State<SendScreen> createState() => _SendScreenState();
}

class _SendScreenState extends State<SendScreen> {
  late final _text = TextEditingController(text: widget.app.sharedText);
  AppController get app => widget.app;

  late final int _share = app.shareNumber;

  @override
  void initState() {
    super.initState();
    app.choosing.add(this);
    _share;
  }

  @override
  void dispose() {
    app.choosing.remove(this);
    // Picked for nobody. A newer share belongs to the screen that shows it.
    if (app.shareNumber == _share) scheduleMicrotask(app.takeShared);
    _text.dispose();
    super.dispose();
  }

  Future<void> _pick({required bool images}) async {
    try {
      app.addShared(await app.bridge.pickFiles(images: images));
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(errorText(e))));
    }
  }

  /// [peer] is the one on the button.
  void _go(String? peer) {
    final message = _text.text.trim();
    app.sharedText = message.isEmpty ? null : message;
    if (peer != null) {
      final share = app.takeShared();
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: (_) => ChatScreen(app, peer, share: share),
        ),
        (r) => r.isFirst,
      );
      return;
    }
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => FindScreen(app)));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([app, _text]),
    builder: (context, _) {
      final peer = app.isConnected ? app.peerId : null;
      final files = app.sharedFiles;
      final total = files.fold(0, (sum, f) => sum + f.size);
      final ready = files.isNotEmpty || _text.text.trim().isNotEmpty;
      return Scaffold(
        appBar: AppBar(title: const Text('What do you want to send?')),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: _Pick(
                            'Photos and videos',
                            Icons.photo_library_outlined,
                            () => _pick(images: true),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _Pick(
                            'Files',
                            Icons.folder_open_outlined,
                            () => _pick(images: false),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _text,
                      minLines: 2,
                      maxLines: 6,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: const InputDecoration(
                        hintText: 'Write a message',
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final f in files)
                      Arrive(
                        key: ObjectKey(f),
                        child: ListTile(
                          contentPadding: const EdgeInsets.only(left: 4),
                          leading: Icon(
                            f.mime.startsWith('image/')
                                ? Icons.image_outlined
                                : f.mime.startsWith('video/')
                                ? Icons.movie_outlined
                                : Icons.insert_drive_file_outlined,
                          ),
                          title: Text(
                            f.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(sizeText(f.size)),
                          trailing: IconButton(
                            tooltip: 'Remove ${f.name}',
                            icon: const Icon(Icons.close),
                            onPressed: () => app.removeShared(f),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (files.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          '${files.length} ${files.length == 1 ? 'file' : 'files'}, ${sizeText(total)}',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(56),
                        textStyle: Theme.of(context).textTheme.titleMedium,
                      ),
                      onPressed: ready ? () => _go(peer) : null,
                      child: Text(
                        peer != null
                            ? 'Send to ${app.peerName(peer)}'
                            : 'Choose a phone',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _Pick extends StatelessWidget {
  const _Pick(this.label, this.icon, this.onTap);
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final c = PaasColors.of(context);
    return Material(
      color: c.them,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 116),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 32, color: c.onThem),
                const SizedBox(height: 14),
                Text(
                  label,
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(color: c.onThem),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
