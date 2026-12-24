import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../link/bridge.dart';
import 'chat_screen.dart';
import 'discover_screen.dart';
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
  final _next = GlobalKey();
  AppController get app => widget.app;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _pick({required bool images}) async {
    try {
      app.addShared(await app.bridge.pickFiles(images: images));
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(errorText(e))));
    }
  }

  void _go() {
    final message = _text.text.trim();
    app.sharedText = message.isEmpty ? null : message;
    if (app.isConnected) {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (_) => ChatScreen(app, app.peerId!)),
        (r) => r.isFirst,
      );
      return;
    }
    final box = _next.currentContext!.findRenderObject()! as RenderBox;
    Navigator.of(context).push(
      RevealRoute<void>(
        box.localToGlobal(box.size.center(Offset.zero)),
        (_) => DiscoverScreen(app, sending: true),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    onPopInvokedWithResult: (popped, _) {
      if (popped) Future.microtask(app.takeShared);
    },
    child: ListenableBuilder(
      listenable: Listenable.merge([app, _text]),
      builder: (context, _) {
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
                        decoration: InputDecoration(
                          hintText: 'Write a message',
                          filled: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide.none,
                          ),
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
                        key: _next,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(56),
                          textStyle: Theme.of(context).textTheme.titleMedium,
                        ),
                        onPressed: ready ? _go : null,
                        child: Text(
                          app.isConnected
                              ? 'Send to ${app.peerName(app.peerId!)}'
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
    ),
  );
}

class _Pick extends StatelessWidget {
  const _Pick(this.label, this.icon, this.onTap);
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.primaryContainer,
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
                Icon(icon, size: 32, color: scheme.onPrimaryContainer),
                const SizedBox(height: 14),
                Text(
                  label,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: scheme.onPrimaryContainer,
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
