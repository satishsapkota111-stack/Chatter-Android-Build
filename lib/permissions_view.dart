import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

class PermissionsView extends StatefulWidget {
  const PermissionsView({super.key});

  @override
  State<PermissionsView> createState() => _PermissionsViewState();
}

class _PermissionsViewState extends State<PermissionsView> with WidgetsBindingObserver {
  static const _permissions = <Permission>[
    Permission.photos,
    Permission.videos,
    Permission.audio,
    Permission.camera,
    Permission.microphone,
    Permission.notification,
  ];
  final Map<Permission, PermissionStatus> _statuses = {};
  bool _loading = true;
  bool _openingSettings = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final values = await Future.wait(_permissions.map((permission) => permission.status));
    if (!mounted) return;
    setState(() {
      for (var i = 0; i < _permissions.length; i++) {
        _statuses[_permissions[i]] = values[i];
      }
      _loading = false;
    });
  }

  bool _granted(PermissionStatus? status) =>
      status?.isGranted == true || status?.isLimited == true || status?.isProvisional == true;

  String _statusText(PermissionStatus? status) {
    if (status == null) return 'Checking…';
    if (status.isGranted) return 'Allowed';
    if (status.isLimited) return 'Limited access';
    if (status.isProvisional) return 'Allowed provisionally';
    if (status.isRestricted) return 'Restricted by Android';
    if (status.isPermanentlyDenied) return 'Blocked — enable in Android settings';
    return 'Not allowed';
  }

  Future<void> _change(Permission permission, bool enabled) async {
    if (_openingSettings) return;
    if (enabled) {
      final result = await permission.request();
      if (result.isPermanentlyDenied || result.isRestricted) {
        await _openSettings();
      } else {
        await _refresh();
      }
    } else {
      // Android does not let an app revoke its own runtime permissions.
      // Send the user to the operating-system permission controls instead.
      await _openSettings();
    }
  }

  Future<void> _openSettings() async {
    if (_openingSettings) return;
    _openingSettings = true;
    try {
      await openAppSettings();
    } finally {
      _openingSettings = false;
    }
  }

  Widget _permissionTile({
    required Permission permission,
    required IconData icon,
    required String title,
    required String detail,
  }) {
    final status = _statuses[permission];
    return SwitchListTile(
      secondary: Icon(icon),
      title: Text(title),
      subtitle: Text('$detail\n${_statusText(status)}'),
      value: _granted(status),
      onChanged: _loading ? null : (value) => _change(permission, value),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 28),
      children: [
        Text('Permissions', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        const Text('Choose which device features Chatter can use. If you deny a permission, the related feature stays unavailable until you allow it again. You can change these choices here or in Android settings.'),
        const SizedBox(height: 16),
        if (_loading) const LinearProgressIndicator(),
        _permissionTile(permission: Permission.photos, icon: Icons.photo_library_outlined, title: 'Photos', detail: 'Needed to choose and send photos from your gallery. Android may offer selected-photo access.'),
        _permissionTile(permission: Permission.videos, icon: Icons.video_library_outlined, title: 'Videos', detail: 'Needed to choose and send videos from your gallery.'),
        _permissionTile(permission: Permission.audio, icon: Icons.audio_file_outlined, title: 'Audio library', detail: 'Needed to browse audio stored in your media library.'),
        const Divider(),
        _permissionTile(permission: Permission.camera, icon: Icons.camera_alt_outlined, title: 'Camera', detail: 'Needed for taking photos and camera-based calling features.'),
        _permissionTile(permission: Permission.microphone, icon: Icons.mic_none, title: 'Microphone', detail: 'Needed for voice messages and calls.'),
        _permissionTile(permission: Permission.notification, icon: Icons.notifications_outlined, title: 'Notifications', detail: 'Needed to alert you about new messages and calls.'),
        const Divider(height: 28),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.folder_open_outlined),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Files and device storage', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      const Text('App storage: Available. Chatter keeps private app data in protected storage on this phone; Android does not require a separate storage permission for it.'),
                      const SizedBox(height: 6),
                      const Text('Attachments: Android opens its system file picker and grants access only to the file you select. Photos, videos and audio library access are controlled by the switches above.'),
                      const SizedBox(height: 6),
                      Text('No unrestricted “All files” access is requested.', style: Theme.of(context).textTheme.labelMedium?.copyWith(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w700)),
                    ],
                  ),
                ),
                Icon(Icons.check_circle_outline, color: Theme.of(context).colorScheme.primary),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(onPressed: _openSettings, icon: const Icon(Icons.settings_outlined), label: const Text('Open Android app permissions')),
        TextButton(onPressed: _refresh, child: const Text('Refresh permission status')),
      ],
    );
  }
}
