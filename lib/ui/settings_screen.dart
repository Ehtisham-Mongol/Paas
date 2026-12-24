import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen(this.app, {super.key});
  final AppController app;
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final _name = TextEditingController(text: widget.app.myName);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _saveName() {
    final n = _name.text.trim();
    if (n.isNotEmpty && n != widget.app.myName) {
      widget.app.setSetting('name', n);
    }
    FocusScope.of(context).unfocus();
  }

  Future<void> _forget(String id, String name) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Remove $name?'),
        content: const Text(
          'This deletes the chat history on this phone. Received files stay in Downloads.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Keep'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (yes == true) widget.app.forget(id);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Settings')),
    body: ListenableBuilder(
      listenable: widget.app,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(20),
        children: [
          TextField(
            controller: _name,
            maxLength: 20,
            decoration: InputDecoration(
              labelText: 'This phone\'s name',
              helperText: 'Other people see this name',
              suffixIcon: IconButton(
                tooltip: 'Save name',
                icon: const Icon(Icons.check),
                onPressed: _saveName,
              ),
            ),
            onSubmitted: (_) => _saveName(),
          ),
          const SizedBox(height: 24),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'system', label: Text('System')),
              ButtonSegment(value: 'light', label: Text('Light')),
              ButtonSegment(value: 'dark', label: Text('Dark')),
            ],
            selected: {
              widget.app.history.settings['theme'] as String? ?? 'system',
            },
            onSelectionChanged: (s) => widget.app.setSetting('theme', s.first),
          ),
          const SizedBox(height: 24),
          const ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('Received files'),
            subtitle: Text('Download / Offline Share'),
          ),
          for (final p in widget.app.history.peers.values)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(p.name),
              subtitle: const Text('Connects without a code'),
              trailing: IconButton(
                tooltip: 'Remove ${p.name}',
                icon: const Icon(Icons.delete_outline),
                onPressed: () => _forget(p.id, p.name),
              ),
            ),
        ],
      ),
    ),
  );
}
