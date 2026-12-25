import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../data/history.dart';
import 'logo.dart';

enum _Do { reply, forward, copy, delete }

/// The menu of a pressed message.
Future<void> showMessageActions(
  BuildContext context,
  AppController app,
  ChatItem item,
  Offset at, {
  required void Function(ChatItem) reply,
}) async {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  PopupMenuItem<_Do> entry(_Do value, IconData icon, String label) =>
      PopupMenuItem(
        value: value,
        child: Row(
          children: [
            Icon(icon, size: 20),
            const SizedBox(width: 12),
            Flexible(child: Text(label)),
          ],
        ),
      );
  final chosen = await showMenu<_Do>(
    context: context,
    position: RelativeRect.fromRect(at & Size.zero, Offset.zero & overlay.size),
    items: [
      entry(_Do.reply, Icons.reply, 'Reply'),
      if (!item.isFile || item.mine || item.state == ItemState.done)
        entry(_Do.forward, Icons.forward, 'Forward'),
      if (!item.isFile) entry(_Do.copy, Icons.copy, 'Copy'),
      entry(_Do.delete, Icons.delete_outline, 'Delete'),
    ],
  );
  if (chosen == null || !context.mounted) return;
  switch (chosen) {
    case _Do.reply:
      reply(item);
    case _Do.copy:
      await Clipboard.setData(ClipboardData(text: item.text));
    case _Do.forward:
      await _forward(context, app, item);
    case _Do.delete:
      await _delete(context, app, item);
  }
}

Future<void> _forward(
  BuildContext context,
  AppController app,
  ChatItem item,
) async {
  final peer = await showModalBottomSheet<KnownPeer>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('Forward to', style: Theme.of(c).textTheme.titleLarge),
          ),
          for (final p in app.history.peers.values)
            ListTile(
              leading: PhoneShape(p.name, height: 40),
              title: Text(p.name),
              onTap: () => Navigator.pop(c, p),
            ),
        ],
      ),
    ),
  );
  if (peer == null || !context.mounted) return;
  app.forward(item, peer.id);
  if (app.isConnected && app.peerId == peer.id) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text('Goes to ${peer.name} when you are connected')),
  );
}

Future<void> _delete(
  BuildContext context,
  AppController app,
  ChatItem item,
) async {
  final name = app.peerName(item.peer);
  final both = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(item.isFile ? 'Delete this file?' : 'Delete this message?'),
      content: item.isFile
          ? const Text(
              'It leaves the chat. Copies already saved on a phone stay there.',
            )
          : null,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: const Text('Keep'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: const Text('Delete for me'),
        ),
        if (item.mine)
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text('Delete for me and $name'),
          ),
      ],
    ),
  );
  if (both == null) return;
  await (both ? app.deleteForBoth(item) : app.deleteForMe(item));
}
