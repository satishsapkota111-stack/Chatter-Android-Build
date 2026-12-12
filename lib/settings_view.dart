import 'package:flutter/material.dart';

class _SettingsView extends StatelessWidget {
  const _SettingsView({required this.themeMode, required this.onThemeModeChanged});

  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeModeChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 32),
      children: [
        Text('Settings', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        Text('Make Mickey Chatbox feel the way you like.', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant)),
        const SizedBox(height: 22),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [Icon(Icons.palette_outlined, color: colors.primary), const SizedBox(width: 10), const Text('Appearance', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17))]),
              const SizedBox(height: 8),
              RadioListTile<ThemeMode>(contentPadding: EdgeInsets.zero, title: const Text('System default'), subtitle: const Text('Follow your phone settings'), value: ThemeMode.system, groupValue: themeMode, onChanged: onThemeModeChanged == null ? null : (value) => onThemeModeChanged!(value!)),
              RadioListTile<ThemeMode>(contentPadding: EdgeInsets.zero, title: const Text('Light mode'), value: ThemeMode.light, groupValue: themeMode, onChanged: onThemeModeChanged == null ? null : (value) => onThemeModeChanged!(value!)),
              RadioListTile<ThemeMode>(contentPadding: EdgeInsets.zero, title: const Text('Dark mode'), value: ThemeMode.dark, groupValue: themeMode, onChanged: onThemeModeChanged == null ? null : (value) => onThemeModeChanged!(value!)),
            ]),
          ),
        ),
        const SizedBox(height: 12),
        Card(child: ListTile(leading: const Icon(Icons.lock_outline), title: const Text('Privacy and security'), subtitle: const Text('Manage local data, encrypted backups and account deletion'), trailing: const Icon(Icons.chevron_right), onTap: () => ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Open Privacy from the main menu to manage these controls.'))))),
        Card(child: const ListTile(leading: Icon(Icons.phone_android_outlined), title: Text('About Mickey Chatbox'), subtitle: Text('Your conversations and attachments stay stored on your device.'))),
      ],
    );
  }
}
