import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import 'logo.dart';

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
          ExcludeSemantics(
            child: Text(
              'This phone\'s name',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _name,
            maxLength: 20,
            decoration: InputDecoration(
              hintText: 'This phone\'s name',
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
            subtitle: Text('Download / Paas'),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Stay connected when closed'),
            subtitle: const Text(
              'Set Paas to "Not optimized" or "Unrestricted" in the battery settings',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: widget.app.openBatterySettings,
          ),
          if (widget.app.history.peers.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 16, bottom: 4),
              child: Text(
                'Known phones',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          for (final p in widget.app.history.peers.values)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: PhoneShape(p.name, height: 40),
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
