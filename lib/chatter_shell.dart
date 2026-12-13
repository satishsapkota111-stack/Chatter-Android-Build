import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:video_player/video_player.dart';
import 'package:url_launcher/url_launcher.dart';

import 'attachment_vault.dart';
import 'direct_file_transfer.dart';
import 'backup_service.dart';
import 'live_chat_session.dart';
import 'local_vault.dart';
import 'push_notification_service.dart';
import 'settings_view.dart';
import 'permissions_view.dart';

Future<void> _disposeDialogControllers(List<TextEditingController> controllers) async {
  // showDialog completes as the reverse route animation starts. Keep controllers
  // alive until the outgoing dialog subtree has finished leaving the overlay.
  await Future<void>.delayed(const Duration(milliseconds: 300));
  for (final controller in controllers) {
    controller.dispose();
  }
}

SupabaseClient? get _availableSupabaseClient {
  try {
    return Supabase.instance.client;
  } catch (_) {
    return null;
  }
}


class ChatterShell extends StatefulWidget {
  const ChatterShell({super.key, required this.store, this.themeMode = ThemeMode.system, this.onThemeModeChanged});

  final ChatStore store;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeModeChanged;

  @override
  State<ChatterShell> createState() => _ChatterShellState();
}

class _Chat {
  _Chat(this.name, {this.peerId, this.preview = 'Start a conversation', this.nickname = '', this.draft = '', List<String>? messages})
      : messages = messages ?? <String>[];

  factory _Chat.fromMap(Map<String, dynamic> value) => _Chat(
        value['name'] as String,
        preview: value['preview'] as String? ?? 'Start a conversation',
        nickname: value['nickname'] as String? ?? '',
        draft: value['draft'] as String? ?? '',
        messages: (value['messages'] as List<dynamic>? ?? <dynamic>[]).cast<String>(),
        peerId: value['peer_id'] as String?,
      );

  String name;
  String? peerId;
  String nickname;
  String get displayName => nickname.trim().isEmpty ? name : nickname.trim();
  String preview;
  String draft;
  final List<String> messages;

  Map<String, dynamic> toMap() => <String, dynamic>{'name': name, 'nickname': nickname, 'preview': preview, 'draft': draft, 'messages': messages, 'peer_id': peerId};
}

class _ChatterShellState extends State<ChatterShell> {
  int _tab = 0;
  final List<_Chat> _chats = [];
  final List<String> _contacts = [];
  final Map<String, String> _contactIdsByName = {};
  final TextEditingController _search = TextEditingController();
  final TextEditingController _chatSearch = TextEditingController();

  @override
  void initState() {
    super.initState();
    _contacts.addAll(widget.store.loadContacts());
    _chats.addAll(widget.store.loadChats().map(_Chat.fromMap));
    _loadDirectoryContacts();
  }

  Future<void> _saveChats() => widget.store.saveChats(_chats.map((chat) => chat.toMap()).toList());

  Future<void> _loadDirectoryContacts() async {
    final client = _availableSupabaseClient;
    if (client == null) return;
    try {
      final rows = await client.rpc('list_my_contacts');
      final directoryRows = (rows as List).cast<Map<String, dynamic>>();
      for (final row in directoryRows) {
        final name = (row['display_name'] as String? ?? '').trim();
        final id = row['id'] as String?;
        if (name.isNotEmpty && id != null) _contactIdsByName[name.toLowerCase()] = id;
      }
      final names = directoryRows.map((row) => (row['display_name'] as String? ?? '').trim()).where((name) => name.isNotEmpty).toList();
      final merged = [..._contacts];
      for (final name in names) {
        if (!merged.any((item) => item.toLowerCase() == name.toLowerCase())) merged.add(name);
      }
      if (merged.length != _contacts.length) {
        await widget.store.saveContacts(merged);
        if (mounted) setState(() { _contacts..clear()..addAll(merged); });
      }
    } catch (_) {
      // Offline use remains available; the local encrypted contact list is preserved.
    }
  }

  Future<String?> _requestBackupPassphrase({required bool confirm}) async {
    final password = TextEditingController();
    final repeated = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(confirm ? 'Protect your backup' : 'Unlock your backup'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: password, obscureText: true, decoration: const InputDecoration(labelText: 'Backup passphrase')),
            if (confirm) TextField(controller: repeated, obscureText: true, decoration: const InputDecoration(labelText: 'Confirm passphrase')),
            const SizedBox(height: 8),
            const Text('Use at least 12 characters. Mickey Chatbox cannot recover a forgotten backup passphrase.'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            if (password.text.trim().length < 12) return;
            if (confirm && password.text != repeated.text) return;
            Navigator.pop(context, password.text);
          }, child: Text(confirm ? 'Create backup' : 'Unlock')) ,
        ],
      ),
    );
    await _disposeDialogControllers([password, repeated]);
    if (result == null || result.trim().length < 12) return null;
    return result;
  }

  static const String _backupAttachmentPrefix = '@mickey-attachment:';

  Map<String, dynamic>? _backupAttachmentMetadata(String message) {
    if (!message.startsWith(_backupAttachmentPrefix)) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(message.substring(_backupAttachmentPrefix.length)) as Map);
    } catch (_) {
      return null;
    }
  }

  Future<void> _exportEncryptedBackup() async {
    final passphrase = await _requestBackupPassphrase(confirm: true);
    if (passphrase == null || !mounted) return;
    File? exportFile;
    final temporaryFiles = <File>[];
    try {
      final chats = widget.store.loadChats();
      final found = <String, Map<String, dynamic>>{};
      for (final chat in chats) {
        final messages = chat['messages'];
        if (messages is! List) continue;
        for (final message in messages.whereType<String>()) {
          final metadata = _backupAttachmentMetadata(message);
          final id = metadata?['id'];
          if (metadata != null && id is String && id.isNotEmpty) found[id] = metadata;
        }
      }
      final attachments = <ChatterBackupAttachment>[];
      var totalBytes = 0;
      for (final metadata in found.values) {
        final temp = await AttachmentVault.decryptToTemporary(metadata);
        temporaryFiles.add(temp);
        final bytes = await temp.readAsBytes();
        totalBytes += bytes.length;
        if (totalBytes > EncryptedBackupService.maxAttachmentBytes) {
          throw const FormatException('Attachments exceed the 18 MB backup safety limit. Back up larger files separately.');
        }
        attachments.add(ChatterBackupAttachment(
          id: metadata['id'] as String,
          name: metadata['name'] as String? ?? 'Attachment',
          kind: metadata['kind'] as String? ?? 'file',
          bytes: bytes,
        ));
      }
      final bytes = await EncryptedBackupService.encrypt(
        contacts: widget.store.loadContacts(),
        chats: chats,
        attachments: attachments,
        passphrase: passphrase,
      );
      final directory = await getTemporaryDirectory();
      exportFile = File('${directory.path}/chatter-backup-${DateTime.now().millisecondsSinceEpoch}.chatterbackup');
      await exportFile.writeAsBytes(bytes, flush: true);
      await SharePlus.instance.share(ShareParams(
        files: [XFile(exportFile.path)],
        subject: 'Mickey Chatbox encrypted backup',
        text: 'This backup includes conversations and their attachments. Keep your passphrase separate from the file.',
      ));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Backup export failed: $error')));
    } finally {
      for (final file in temporaryFiles) {
        try { if (await file.exists()) await file.delete(); } catch (_) {}
      }
      try {
        if (exportFile != null && await exportFile.exists()) await exportFile.delete();
      } catch (_) {
        // The encrypted export can be removed by normal temporary-file cleanup.
      }
    }
  }

  Future<void> _importEncryptedBackup() async {
    PlatformFile? selectedFile;
    try {
      selectedFile = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['chatterbackup'],
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open backup picker: $error')));
      return;
    }
    if (selectedFile == null || !mounted) return;
    late final Uint8List bytes;
    try {
      if (selectedFile.path != null) {
        final backupFile = File(selectedFile.path!);
        final size = await backupFile.length();
        if (size > EncryptedBackupService.maxBackupBytes) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Backup file exceeds the 36 MB safety limit.')));
          return;
        }
        bytes = await backupFile.readAsBytes();
      } else {
        bytes = await selectedFile.readAsBytes();
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not read backup file: $error')));
      return;
    }
    if (!mounted) return;
    final passphrase = await _requestBackupPassphrase(confirm: false);
    if (passphrase == null || !mounted) return;
    final stagedAttachments = <Map<String, dynamic>>[];
    final temporaryFiles = <File>[];
    try {
      final backup = await EncryptedBackupService.decrypt(bytes: bytes, passphrase: passphrase);
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Restore this backup?'),
          content: Text(
            'Restoring replaces your contacts and chat history and restores ${backup.attachments.length} attachment(s). Existing local data will be replaced.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Replace local data')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;

      final restoredById = <String, Map<String, dynamic>>{};
      final directory = await getTemporaryDirectory();
      for (final attachment in backup.attachments) {
        final temp = File('${directory.path}/chatter-restore-${DateTime.now().microsecondsSinceEpoch}-${attachment.id.hashCode}.tmp');
        temporaryFiles.add(temp);
        await temp.writeAsBytes(attachment.bytes, flush: true);
        final metadata = await AttachmentVault.save(
          sourcePath: temp.path,
          fileName: attachment.name,
          originalSize: attachment.bytes.length,
          kind: attachment.kind,
        );
        stagedAttachments.add(metadata);
        restoredById[attachment.id] = metadata;
      }

      final restoredChats = backup.chats.map((chat) {
        final copy = Map<String, dynamic>.from(chat);
        final messages = (copy['messages'] as List).cast<String>().map((message) {
          final oldMetadata = _backupAttachmentMetadata(message);
          final oldId = oldMetadata?['id'];
          if (oldMetadata == null || oldId is! String) return message;
          final replacement = restoredById[oldId];
          if (replacement == null) {
            throw FormatException('A conversation references a missing attachment: ${oldMetadata['name'] ?? oldId}');
          }
          return '$_backupAttachmentPrefix${jsonEncode(replacement)}';
        }).toList();
        copy['messages'] = messages;
        return copy;
      }).toList();

      await widget.store.replaceAll(contacts: backup.contacts, chats: restoredChats);
      if (!mounted) return;
      setState(() {
        _contacts..clear()..addAll(backup.contacts);
        _chats..clear()..addAll(restoredChats.map(_Chat.fromMap));
        _tab = 0;
      });
      stagedAttachments.clear();
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Encrypted backup and attachments restored on this device.')));
    } catch (error) {
      for (final metadata in stagedAttachments) {
        try { await AttachmentVault.deleteStoredAttachment(metadata); } catch (_) {}
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Backup restore failed. Existing conversations were kept: $error')));
    } finally {
      for (final file in temporaryFiles) {
        try { if (await file.exists()) await file.delete(); } catch (_) {}
      }
    }
  }

  Future<void> _deleteAccount() async {
    final client = _availableSupabaseClient;
    final user = client?.auth.currentUser;
    final email = user?.email;
    if (client == null || user == null || email == null || email.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Sign in with a verified email address to delete your account.')));
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Permanently delete your account?'),
        content: const Text('This deletes your Mickey Chatbox account and account-directory profile. Your encrypted chats and attachments stored only on this device will also be cleared after server deletion succeeds. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await client.auth.resetPasswordForEmail(email);
    } on AuthException {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not send the account-deletion verification email. Try again shortly.')));
      return;
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not request email verification. Check your connection and try again.')));
      return;
    }
    if (!mounted) return;

    final codeController = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Verify account deletion'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('A fresh six-digit code was requested for $email. Enter it to permanently delete this account.'),
            const SizedBox(height: 12),
            TextField(
              controller: codeController,
              autofocus: true,
              keyboardType: TextInputType.number,
              maxLength: 6,
              decoration: const InputDecoration(labelText: 'Email verification code'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final value = codeController.text.trim();
              if (RegExp(r'^\d{6}$').hasMatch(value)) Navigator.pop(dialogContext, value);
            },
            child: const Text('Verify and delete'),
          ),
        ],
      ),
    );
    await _disposeDialogControllers([codeController]);
    if (code == null || !mounted) return;
    try {
      await client.auth.verifyOTP(email: email, token: code, type: OtpType.recovery);
      try { await PushNotificationService.instance.unregisterForSignOut(); } catch (_) {}
      final response = await client.functions.invoke('delete-account', body: <String, dynamic>{});
      if (response.status < 200 || response.status >= 300) throw Exception('The server did not confirm account deletion.');
      final payload = response.data;
      if (payload is! Map || payload['deleted'] != true) throw Exception('The server did not confirm account deletion.');

      await widget.store.clearAllData();
      try { await AttachmentVault.clearAll(); } catch (_) {}
      await client.auth.signOut();
      if (!mounted) return;
      setState(() {
        _contacts.clear();
        _chats.clear();
        _chatSearch.clear();
        _search.clear();
        _tab = 0;
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Your account was deleted and local Mickey Chatbox data was cleared.')));
    } on AuthException {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The email code is invalid or expired. Request a new code and try again.')));
    } on FunctionException catch (error) {
      final details = error.details;
      final message = details is Map && details['error'] is String
          ? details['error'] as String
          : 'Account deletion was not completed. Your local data was kept.';
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Account deletion was not confirmed. Your local data was kept.')));
    }
  }

  Future<void> _clearLocalData() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete local Mickey Chatbox data?'),
        content: const Text('This permanently clears contacts and chat history stored on this device. It cannot remove screenshots or copies held by other people.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete data')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      // Clear and refresh the primary chat UI before touching attachment storage.
      // Platform storage plugins can be slow or unavailable in tests; they must
      // never delay the visible completion of deleting contacts and conversations.
      await widget.store.clearAllData();
      if (!mounted) return;
      setState(() {
        _contacts.clear();
        _chats.clear();
        _chatSearch.clear();
        _search.clear();
        _tab = 0;
      });

      try {
        await AttachmentVault.clearAll();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Local contacts, chats and attachments deleted.')),
        );
      } catch (_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Contacts and chats deleted, but some attachment files could not be cleared. Please retry after restarting Mickey Chatbox.')),
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not delete local data: $error')));
    }
  }

  @override
  void dispose() {
    _search.dispose();
    _chatSearch.dispose();
    super.dispose();
  }

  Future<void> _findAndAddUser() => _addContact();

  Future<void> _addContact() async {
    final client = _availableSupabaseClient;
    if (client == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Sign in to search Chatter users.')));
      return;
    }
    final controller = TextEditingController();
    List<Map<String, dynamic>> results = [];
    bool searching = false;
    String? errorText;
    Future<void> runSearch(StateSetter refresh) async {
      final q = controller.text.trim();
      if (q.length < 3) { refresh(() => errorText = 'Enter at least 3 characters.'); return; }
      refresh(() { searching = true; errorText = null; });
      try {
        final rows = await client.rpc('search_users', params: {'search_query': q});
        refresh(() { results = (rows as List).cast<Map<String, dynamic>>(); searching = false; });
      } catch (e) { refresh(() { searching = false; errorText = 'Search failed: $e'; }); }
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: const Text('Find people'),
          content: SizedBox(
            width: 420, height: 430,
            child: Column(children: [
              TextField(
                controller: controller, autofocus: true,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => runSearch(refresh),
                decoration: InputDecoration(
                  labelText: 'Email, username, phone or token ID',
                  suffixIcon: IconButton(icon: const Icon(Icons.search), onPressed: () => runSearch(refresh)),
                ),
              ),
              const SizedBox(height: 10),
              if (searching) const LinearProgressIndicator(),
              if (errorText != null) Padding(padding: const EdgeInsets.all(8), child: Text(errorText!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
              Expanded(child: results.isEmpty
                ? Center(child: Text(searching ? 'Searching…' : 'Search by email, username, phone number or token ID.'))
                : ListView.separated(
                    itemCount: results.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final p = results[index];
                      final name = (p['display_name'] as String? ?? 'Chatter user').trim();
                      final avatar = p['avatar_url'] as String?;
                      final username = p['username'] as String?;
                      final bio = p['bio'] as String? ?? '';
                      final city = p['city'] as String? ?? '';
                      final country = p['country'] as String? ?? '';
                      final token = p['public_token'] as String? ?? '';
                      final emailMask = p['email_display'] as String?;
                      final phoneMask = p['phone_display'] as String?;
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(vertical: 5),
                        leading: CircleAvatar(
                          backgroundImage: avatar == null || avatar.isEmpty ? null : NetworkImage(avatar),
                          child: avatar == null || avatar.isEmpty ? const Icon(Icons.person) : null,
                        ),
                        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          if (username != null && username.isNotEmpty) Text('@$username'),
                          if (bio.isNotEmpty) Text(bio, maxLines: 2, overflow: TextOverflow.ellipsis),
                          if (city.isNotEmpty || country.isNotEmpty) Text([city,country].where((v) => v.isNotEmpty).join(', ')),
                          if (emailMask != null) const Text('Email: ******'),
                          if (phoneMask != null) const Text('Phone: ****** (unverified)'),
                          if (token.isNotEmpty) Text('ID: $token'),
                        ]),
                        trailing: IconButton(
                          tooltip: 'Add contact', icon: const Icon(Icons.person_add_alt_1),
                          onPressed: () async {
                            try {
                              final added = await client.rpc('add_contact_by_id', params: {'target_user_id': p['id']});
                              final rows = (added as List).cast<Map<String, dynamic>>();
                              if (rows.isEmpty) throw Exception('Account no longer exists.');
                              _contactIdsByName[name.toLowerCase()] = p['id'] as String;
                              if (!_contacts.any((v) => v.toLowerCase() == name.toLowerCase())) {
                                _contacts.add(name);
                                await widget.store.saveContacts(_contacts);
                              }
                              if (!mounted) return;
                              Navigator.pop(dialogContext);
                              setState(() => _tab = 1);
                              ScaffoldMessenger.of(this.context).showSnackBar(SnackBar(content: Text('$name added to contacts.')));
                            } catch (e) { refresh(() => errorText = 'Could not add this person: $e'); }
                          },
                        ),
                      );
                    },
                  ),
              ),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close'))],
        ),
      ),
    );
    await _disposeDialogControllers([controller]);
  }

  Future<void> _removeContact(String name) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove contact?'),
        content: Text('Remove $name from your contacts on this device? Existing conversations will remain.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final remaining = _contacts.where((item) => item.toLowerCase() != name.toLowerCase()).toList();
      await widget.store.saveContacts(remaining);
      if (!mounted) return;
      setState(() => _contacts
        ..removeWhere((item) => item.toLowerCase() == name.toLowerCase()));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$name removed from contacts.')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not remove contact: $error')));
    }
  }

  Future<void> _renameContact(String oldName) async {
    final controller = TextEditingController(text: oldName);
    final newName = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename contact'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Contact name'),
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    await _disposeDialogControllers([controller]);
    if (newName == null || newName.isEmpty || !mounted || newName == oldName) return;
    if (_contacts.any((item) => item.toLowerCase() == newName.toLowerCase() && item.toLowerCase() != oldName.toLowerCase())) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('A contact with that name already exists.')));
      return;
    }
    final updatedContacts = _contacts.map((item) => item == oldName ? newName : item).toList();
    final updatedChats = _chats.map((chat) {
      final value = chat.toMap();
      if (chat.name == oldName) value['name'] = newName;
      return value;
    }).toList();
    try {
      await widget.store.saveContacts(updatedContacts);
      await widget.store.saveChats(updatedChats);
      if (!mounted) return;
      setState(() {
        _contacts..clear()..addAll(updatedContacts);
        for (final chat in _chats) {
          if (chat.name == oldName) chat.name = newName;
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$newName saved.')));
    } catch (error) {
      // Keep the UI and persisted contacts aligned if either write fails.
      try { await widget.store.saveContacts(_contacts); } catch (_) {}
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not rename contact: $error')));
    }
  }

  Future<void> _deleteChat(_Chat chat) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete conversation?'),
        content: Text('Delete the conversation with ${chat.name} from this device? This cannot be undone unless you have an encrypted backup.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final remaining = _chats.where((item) => !identical(item, chat)).toList();
      await widget.store.saveChats(remaining.map((item) => item.toMap()).toList());
      if (!mounted) return;
      setState(() => _chats.removeWhere((item) => identical(item, chat)));
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Conversation deleted from this device.')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not delete conversation: $error')));
    }
  }

  void _openChat(_Chat chat) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => _ConversationPage(chat: chat, onChanged: () => setState(() {}), onPersist: _saveChats),
    ));
  }

  Future<void> _startChat(String name) async {
    final matches = _chats.where((item) => item.name.toLowerCase() == name.toLowerCase());
    late final _Chat chat;
    final peerId = _contactIdsByName[name.toLowerCase()];
    if (matches.isEmpty) {
      chat = _Chat(name, peerId: peerId);
      setState(() => _chats.insert(0, chat));
      await _saveChats();
    } else {
      chat = matches.first;
      if (chat.peerId == null && peerId != null) {
        chat.peerId = peerId;
        await _saveChats();
      }
    }
    _openChat(chat);
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      _ChatsView(chats: _chats, contacts: _contacts, search: _chatSearch, onSearch: (_) => setState(() {}), onOpen: _openChat, onAdd: _addContact, onDelete: _deleteChat, onChatContact: _startChat, onFindUser: _findAndAddUser),
      _ContactsView(contacts: _contacts, search: _search, onAdd: _addContact, onChat: _startChat, onSearch: (_) => setState(() {}), onRemove: _removeContact, onRename: _renameContact),
      _PrivacyView(onClear: _clearLocalData, onExport: _exportEncryptedBackup, onImport: _importEncryptedBackup, onDeleteAccount: _deleteAccount),
      const _ProfileView(),
      SettingsView(themeMode: widget.themeMode, onThemeModeChanged: widget.onThemeModeChanged),
      const PermissionsView(),
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Mickey Chatbox', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.4)),
      ),
      drawer: Drawer(
        child: SafeArea(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              FutureBuilder<dynamic>(
                future: _availableSupabaseClient?.rpc('get_my_profile') ?? Future.value(const []),
                builder: (context, snapshot) {
                  final rows = (snapshot.data as List?) ?? const [];
                  final data = rows.isEmpty ? <String, dynamic>{} : rows.first as Map<String, dynamic>;
                  final user = _availableSupabaseClient?.auth.currentUser;
                  final name = data['display_name'] as String? ?? user?.userMetadata?['display_name'] as String? ?? 'Your profile';
                  final token = data['public_token'] as String?;
                  return InkWell(
                    onTap: () { Navigator.pop(context); setState(() => _tab = 3); },
                    borderRadius: BorderRadius.circular(18),
                    child: Container(
                      margin: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(colors: [Color(0xFFE1F8F6), Color(0xFFE8F2FF)], begin: Alignment.topLeft, end: Alignment.bottomRight),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: const Color(0xFFDCE7F4)),
                      ),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          CircleAvatar(backgroundColor: Colors.white, foregroundColor: Theme.of(context).colorScheme.primary, child: const Icon(Icons.person_outline)),
                          const SizedBox(width: 11),
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                            Text(user?.email ?? 'Your account', maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
                          ])),
                          const Icon(Icons.chevron_right_rounded),
                        ]),
                        const SizedBox(height: 15),
                        const Text('YOUR USER ID', style: TextStyle(fontSize: 10, letterSpacing: 1.1, fontWeight: FontWeight.w800, color: Color(0xFF77849A))),
                        const SizedBox(height: 5),
                        Row(children: [
                          Expanded(child: SelectableText(snapshot.connectionState == ConnectionState.waiting ? 'Loading…' : (token ?? 'Not assigned yet'), style: const TextStyle(fontSize: 14, letterSpacing: 1.4, fontWeight: FontWeight.w800, color: Color(0xFF087F83)))),
                          IconButton(
                            tooltip: 'Copy user ID',
                            visualDensity: VisualDensity.compact,
                            onPressed: token == null ? null : () async {
                              await Clipboard.setData(ClipboardData(text: token));
                              if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('User ID copied.')));
                            },
                            icon: const Icon(Icons.copy_rounded, size: 19),
                          ),
                        ]),
                      ]),
                    ),
                  );
                },
              ),
              ListTile(leading: const Icon(Icons.people_outline), title: const Text('Contacts'), selected: _tab == 1, onTap: () { Navigator.pop(context); setState(() => _tab = 1); }),
              ListTile(
                leading: const Icon(Icons.admin_panel_settings_outlined),
                title: const Text('Permissions'),
                subtitle: const Text('Camera, photos, microphone and notifications'),
                selected: _tab == 5,
                onTap: () { Navigator.pop(context); setState(() => _tab = 5); },
              ),
              ListTile(leading: const Icon(Icons.person_outline), title: const Text('Profile'), selected: _tab == 3, onTap: () { Navigator.pop(context); setState(() => _tab = 3); }),
              ListTile(leading: const Icon(Icons.shield_outlined), title: const Text('Privacy'), selected: _tab == 2, onTap: () { Navigator.pop(context); setState(() => _tab = 2); }),
              ListTile(leading: const Icon(Icons.settings_outlined), title: const Text('Settings'), selected: _tab == 4, onTap: () { Navigator.pop(context); setState(() => _tab = 4); }),
              const Divider(),
              ListTile(leading: const Icon(Icons.person_search), title: const Text('Find and add user by ID'), onTap: () { Navigator.pop(context); _findAndAddUser(); }),
              if (_availableSupabaseClient != null)
                ListTile(leading: const Icon(Icons.logout), title: const Text('Sign out'), onTap: () async { Navigator.pop(context); await PushNotificationService.instance.unregisterForSignOut(); await _availableSupabaseClient?.auth.signOut(); }),
            ],
          ),
        ),
      ),
      body: SafeArea(child: pages[_tab]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab > 2 ? 0 : _tab,
        onDestinationSelected: (index) => setState(() => _tab = index),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.chat_bubble_outline), selectedIcon: Icon(Icons.chat_bubble), label: 'Chats'),
          NavigationDestination(icon: Icon(Icons.people_outline), selectedIcon: Icon(Icons.people), label: 'Contacts'),
          NavigationDestination(icon: Icon(Icons.shield_outlined), selectedIcon: Icon(Icons.shield), label: 'Privacy'),
        ],
      ),
    );
  }
}

class _AttachmentMediaPreview extends StatefulWidget {
  const _AttachmentMediaPreview({required this.attachment, required this.onOpen});
  final Map<String, dynamic> attachment;
  final VoidCallback onOpen;

  @override
  State<_AttachmentMediaPreview> createState() => _AttachmentMediaPreviewState();
}

class _AttachmentMediaPreviewState extends State<_AttachmentMediaPreview> {
  File? _temporaryFile;
  VideoPlayerController? _video;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  Future<void> _prepare() async {
    try {
      final file = await AttachmentVault.decryptToTemporary(widget.attachment);
      _temporaryFile = file;
      if ((widget.attachment['kind'] as String? ?? '') == 'video') {
        final controller = VideoPlayerController.file(file);
        _video = controller;
        await controller.initialize();
        await controller.setLooping(false);
      }
      if (mounted) setState(() => _loading = false);
    } catch (error) {
      if (mounted) setState(() { _loading = false; _error = 'Preview unavailable'; });
    }
  }

  @override
  void dispose() {
    _video?.dispose();
    final file = _temporaryFile;
    if (file != null) {
      unawaited(() async { try { if (await file.exists()) await file.delete(); } catch (_) {} }());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isVideo = (widget.attachment['kind'] as String? ?? '') == 'video';
    if (_loading) {
      return const SizedBox(width: 240, height: 150, child: Center(child: CircularProgressIndicator()));
    }
    if (_error != null || _temporaryFile == null) {
      return ListTile(leading: Icon(isVideo ? Icons.videocam_outlined : Icons.image_outlined), title: Text(_error ?? 'Preview unavailable'), onTap: widget.onOpen);
    }
    if (!isVideo) {
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: GestureDetector(
            onTap: widget.onOpen,
            child: Image.file(_temporaryFile!, width: 260, height: 250, fit: BoxFit.contain, errorBuilder: (_, __, ___) => const SizedBox(width: 240, height: 140, child: Center(child: Icon(Icons.broken_image_outlined, size: 40)))),
          ),
        ),
        const SizedBox(height: 5),
        Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(child: Text(widget.attachment['name'] as String? ?? 'Photo', maxLines: 1, overflow: TextOverflow.ellipsis)),
          IconButton(tooltip: 'Open or share original photo', onPressed: widget.onOpen, icon: const Icon(Icons.open_in_new_rounded)),
        ]),
      ]);
    }
    final controller = _video!;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: SizedBox(
          width: 260,
          child: AspectRatio(
            aspectRatio: controller.value.aspectRatio > 0 ? controller.value.aspectRatio : 16 / 9,
            child: Stack(alignment: Alignment.center, children: [
              VideoPlayer(controller),
              IconButton.filledTonal(
                iconSize: 38,
                onPressed: () async {
                  if (controller.value.isPlaying) { await controller.pause(); }
                  else { await controller.play(); }
                  if (mounted) setState(() {});
                },
                icon: Icon(controller.value.isPlaying ? Icons.pause_circle_filled : Icons.play_circle_fill),
              ),
            ]),
          ),
        ),
      ),
      Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(child: Text(widget.attachment['name'] as String? ?? 'Video', maxLines: 1, overflow: TextOverflow.ellipsis)),
        IconButton(tooltip: 'Open or share original video', onPressed: widget.onOpen, icon: const Icon(Icons.open_in_new_rounded)),
      ]),
    ]);
  }
}

class _ProfileView extends StatefulWidget {
  const _ProfileView();
  @override
  State<_ProfileView> createState() => _ProfileViewState();
}

class _ProfileViewState extends State<_ProfileView> {
  final _name = TextEditingController();
  final _username = TextEditingController();
  final _phone = TextEditingController();
  final _bio = TextEditingController();
  final _city = TextEditingController();
  final _country = TextEditingController();
  final _website = TextEditingController();
  bool _loading = true, _saving = false, _loaded = false;
  String? _avatarUrl, _token;

  @override
  void dispose() {
    _name.dispose(); _username.dispose(); _phone.dispose(); _bio.dispose();
    _city.dispose(); _country.dispose(); _website.dispose(); super.dispose();
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final rows = await _availableSupabaseClient!.rpc('get_my_profile');
      final data = rows.isEmpty ? <String, dynamic>{} : Map<String, dynamic>.from(rows.first as Map);
      _name.text = data['display_name'] as String? ?? '';
      _username.text = data['username'] as String? ?? '';
      _phone.text = data['phone_number'] as String? ?? '';
      _bio.text = data['bio'] as String? ?? '';
      _city.text = data['city'] as String? ?? '';
      _country.text = data['country'] as String? ?? '';
      _website.text = data['website'] as String? ?? '';
      _avatarUrl = data['avatar_url'] as String?;
      _token = data['public_token'] as String?;
    } catch (_) { _loaded = false; }
    finally { if (mounted) setState(() => _loading = false); }
  }

  Future<void> _showPhotoPreview() async {
    final url = _avatarUrl;
    if (url == null || url.isEmpty) {
      await _pickPhoto();
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        insetPadding: const EdgeInsets.all(18),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            InteractiveViewer(
              minScale: 0.8,
              maxScale: 4,
              child: Image.network(
                url,
                fit: BoxFit.contain,
                width: double.infinity,
                errorBuilder: (_, __, ___) => const SizedBox(
                  height: 280,
                  child: Center(child: Text('Could not load this profile photo.')),
                ),
              ),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: IconButton.filledTonal(
                tooltip: 'Close photo',
                onPressed: () => Navigator.pop(dialogContext),
                icon: const Icon(Icons.close),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickPhoto() async {
    final sharePublicly = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Profile photo visibility'),
        content: const Text(
          'Profile photos are stored in a public-read image store. Anyone with the photo URL can view the image. Continue only if you are comfortable sharing this photo publicly.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (sharePublicly != true || !mounted) return;
    var permission = await Permission.photos.status;
    if (!permission.isGranted && !permission.isLimited) {
      permission = await Permission.photos.request();
    }
    if (!permission.isGranted && !permission.isLimited) {
      if (!mounted) return;
      final openSettings = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Photo permission needed'),
          content: const Text('Allow photo access to choose a profile picture. You can keep using the rest of Chatter without this permission.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Open settings')),
          ],
        ),
      );
      if (openSettings == true) await openAppSettings();
      return;
    }
    final client = _availableSupabaseClient;
    final uid = client?.auth.currentUser?.id;
    if (client == null || uid == null) return;
    try {
      final picked = await FilePicker.pickFile(type: FileType.image);
      if (picked == null) return;
      final file = picked;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty || bytes.length > 5 * 1024 * 1024) throw Exception('Choose an image smaller than 5 MB.');
      final ext = (file.extension ?? 'jpg').toLowerCase();
      final mime = ext == 'png' ? 'image/png' : (ext == 'webp' ? 'image/webp' : 'image/jpeg');
      final path = '$uid/avatar-${DateTime.now().millisecondsSinceEpoch}.$ext';
      await client.storage.from('profile-photos').uploadBinary(path, bytes, fileOptions: FileOptions(contentType: mime, upsert: true));
      if (mounted) setState(() => _avatarUrl = client.storage.from('profile-photos').getPublicUrl(path));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not upload photo: $e')));
    }
  }

  Future<void> _changePassword() async {
    final client = _availableSupabaseClient;
    final email = client?.auth.currentUser?.email;
    if (client == null || email == null || email.isEmpty) return;
    final current = TextEditingController();
    final next = TextEditingController();
    final confirm = TextEditingController();
    final values = await showDialog<List<String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Change password'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: current, obscureText: true, decoration: const InputDecoration(labelText: 'Current password')),
            const SizedBox(height: 10),
            TextField(controller: next, obscureText: true, decoration: const InputDecoration(labelText: 'New password')),
            const SizedBox(height: 10),
            TextField(controller: confirm, obscureText: true, decoration: const InputDecoration(labelText: 'Confirm new password')),
            const SizedBox(height: 8),
            const Text('Use 8+ characters with uppercase, lowercase, a number and a symbol.', style: TextStyle(fontSize: 12)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            final p = next.text;
            final strong = p.length >= 8 &&
                RegExp(r'[a-z]').hasMatch(p) &&
                RegExp(r'[A-Z]').hasMatch(p) &&
                RegExp(r'[0-9]').hasMatch(p) &&
                RegExp(r'[^A-Za-z0-9]').hasMatch(p);
            if (current.text.isEmpty || !strong || p != confirm.text) return;
            Navigator.pop(dialogContext, [current.text, p]);
          }, child: const Text('Update password')),
        ],
      ),
    );
    await _disposeDialogControllers([current, next, confirm]);
    if (values == null || !mounted) return;
    try {
      await client.auth.signInWithPassword(email: email, password: values[0]);
      await client.auth.updateUser(UserAttributes(password: values[1]));
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Password changed successfully.')));
    } on AuthException catch (e) {
      if (!mounted) return;
      final message = e.message.toLowerCase().contains('invalid login credentials')
          ? 'Current password is incorrect.'
          : 'Could not change password. Please try again.';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not change password. Check your connection and try again.')));
    }
  }

  Future<void> _save() async {
    final client = _availableSupabaseClient;
    if (client == null || _saving) return;
    setState(() => _saving = true);
    try {
      await client.rpc('save_my_profile', params: {
        'p_display_name': _name.text.trim(), 'p_username': _username.text.trim(),
        'p_phone_number': _phone.text.trim().isEmpty ? null : _phone.text.trim(),
        'p_avatar_url': _avatarUrl, 'p_bio': _bio.text.trim(),
        'p_city': _city.text.trim(), 'p_country': _country.text.trim(), 'p_website': _website.text.trim(),
      });
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Profile saved.')));
    } on PostgrestException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save profile: $e')));
    } finally { if (mounted) setState(() => _saving = false); }
  }

  Widget _field(String label, TextEditingController controller, {int maxLines = 1, String? hint}) =>
    TextField(controller: controller, maxLines: maxLines, decoration: InputDecoration(labelText: label, hintText: hint));

  @override
  Widget build(BuildContext context) {
    final client = _availableSupabaseClient;
    if (client == null) return const Center(child: Text('Sign in to view your account profile.'));
    if (_loading) { _load(); return const Center(child: CircularProgressIndicator()); }
    final email = client.auth.currentUser?.email ?? '';
    return ListView(padding: const EdgeInsets.all(22), children: [
      const SizedBox(height: 8),
      Center(child: Stack(
        clipBehavior: Clip.none,
        children: [
          InkWell(
            onTap: _showPhotoPreview,
            borderRadius: BorderRadius.circular(60),
            child: CircleAvatar(
              radius: 54,
              backgroundImage: _avatarUrl == null ? null : NetworkImage(_avatarUrl!),
              child: _avatarUrl == null ? const Icon(Icons.person, size: 54) : null,
            ),
          ),
          Positioned(
            right: -2,
            bottom: -2,
            child: Material(
              color: Theme.of(context).colorScheme.primary,
              shape: const CircleBorder(),
              child: IconButton(
                tooltip: 'Change profile photo',
                onPressed: _pickPhoto,
                color: Colors.white,
                icon: const Icon(Icons.camera_alt),
              ),
            ),
          ),
        ],
      )),
      const SizedBox(height: 8),
      const Center(child: Text('Tap photo to view · camera button to change')),
      const Padding(
        padding: EdgeInsets.symmetric(horizontal: 12),
        child: Text(
          'Profile photos are publicly viewable by anyone with the image link.',
          textAlign: TextAlign.center,
        ),
      ),
      const SizedBox(height: 20),
      Text('PERSONAL DETAILS', style: Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 1.1, color: Theme.of(context).colorScheme.primary)),
      const SizedBox(height: 10),
      _field('Display name', _name),
      const SizedBox(height: 12),
      _field('Username', _username, hint: '3–24 letters, numbers or underscores'),
      const SizedBox(height: 12),
      TextField(
        controller: _phone,
        keyboardType: TextInputType.phone,
        textInputAction: TextInputAction.next,
        autofillHints: const [AutofillHints.telephoneNumber],
        decoration: const InputDecoration(
          labelText: 'Phone number',
          hintText: '+82 10 1234 5678',
          helperText: 'Optional. Saved to your account for contact lookup; never displayed publicly or treated as verified.',
          prefixIcon: Icon(Icons.phone_outlined),
        ),
      ),
      const SizedBox(height: 20),
      Text('ABOUT YOU', style: Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 1.1, color: Theme.of(context).colorScheme.primary)),
      const SizedBox(height: 10),
      _field('Bio', _bio, maxLines: 3, hint: 'A short introduction'),
      const SizedBox(height: 12),
      _field('City', _city),
      const SizedBox(height: 12),
      _field('Country', _country),
      const SizedBox(height: 12),
      _field('Website', _website, hint: 'https://…'),
      const SizedBox(height: 20),
      Text('ACCOUNT', style: Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 1.1, color: Theme.of(context).colorScheme.primary)),
      const SizedBox(height: 10),
      InputDecorator(decoration: const InputDecoration(labelText: 'Account email'), child: Text(email.isEmpty ? 'Not available' : email)),
      const SizedBox(height: 8),
      OutlinedButton.icon(onPressed: _changePassword, icon: const Icon(Icons.lock_reset_outlined), label: const Text('Change password')),
      const SizedBox(height: 12),
      if (_token != null) ListTile(
        contentPadding: EdgeInsets.zero, title: const Text('Your Chatter ID'), subtitle: Text(_token!),
        trailing: IconButton(icon: const Icon(Icons.copy), onPressed: () {
          Clipboard.setData(ClipboardData(text: _token!));
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Chatter ID copied.')));
        }),
      ),
      FilledButton.icon(onPressed: _saving ? null : _save,
        icon: _saving ? const SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2)) : const Icon(Icons.save),
        label: Text(_saving ? 'Saving…' : 'Save profile')),
    ]);
  }
}

class _ChatsView extends StatelessWidget {
  const _ChatsView({
    required this.chats,
    required this.contacts,
    required this.search,
    required this.onSearch,
    required this.onOpen,
    required this.onAdd,
    required this.onDelete,
    required this.onChatContact,
    required this.onFindUser,
  });

  final List<_Chat> chats;
  final List<String> contacts;
  final TextEditingController search;
  final ValueChanged<String> onSearch;
  final ValueChanged<_Chat> onOpen;
  final VoidCallback onAdd;
  final ValueChanged<_Chat> onDelete;
  final ValueChanged<String> onChatContact;
  final VoidCallback onFindUser;

  @override
  Widget build(BuildContext context) {
    final query = search.text.trim().toLowerCase();
    final visible = chats.where((chat) =>
      chat.name.toLowerCase().contains(query) ||
      chat.displayName.toLowerCase().contains(query) ||
      chat.preview.toLowerCase().contains(query) ||
      chat.messages.any((message) => message.toLowerCase().contains(query))
    ).toList();

    final matchingContacts = contacts.where((name) =>
      name.toLowerCase().contains(query) &&
      !chats.any((chat) => chat.name.toLowerCase() == name.toLowerCase())
    ).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('chat-search-top'),
                controller: search,
                onChanged: onSearch,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: 'Search chats, contacts and messages',
                  suffixIcon: query.isEmpty ? null : IconButton(
                    tooltip: 'Clear search',
                    onPressed: () { search.clear(); onSearch(''); },
                    icon: const Icon(Icons.close),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonalIcon(
                  onPressed: onAdd,
                  icon: const Icon(Icons.add_comment_outlined),
                  label: const Text('New chat'),
                ),
              ),
            ],
          ),
        ),
        if (query.isEmpty) SizedBox(
          height: 104,
          child: contacts.isEmpty
              ? Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    child: TextButton.icon(
                      onPressed: onFindUser,
                      icon: const Icon(Icons.person_add_alt_1),
                      label: const Text('Find friends'),
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                  scrollDirection: Axis.horizontal,
                  itemCount: contacts.length + 1,
                  separatorBuilder: (_, __) => const SizedBox(width: 14),
                  itemBuilder: (context, index) {
                    if (index == contacts.length) {
                      return InkWell(
                        onTap: onFindUser,
                        child: const SizedBox(
                          width: 62,
                          child: Column(children: [
                            CircleAvatar(radius: 25, child: Icon(Icons.add)),
                            SizedBox(height: 5),
                            Text('Add', style: TextStyle(fontSize: 12)),
                          ]),
                        ),
                      );
                    }
                    final name = contacts[index];
                    return InkWell(
                      onTap: () => onChatContact(name),
                      child: SizedBox(                        width: 62,
                        child: Column(children: [
                          CircleAvatar(radius: 25, child: Text(name.characters.first.toUpperCase())),
                          const SizedBox(height: 5),
                          Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                        ]),
                      ),
                    );
                  },
                ),
        ),
        const Divider(height: 1),
        Expanded(
          child: query.isNotEmpty
              ? (visible.isEmpty && matchingContacts.isEmpty
                  ? const _EmptyState(icon: Icons.search_off_rounded, title: 'No matches found', message: 'Try another contact name or a word from a conversation.')
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                      children: [
                        if (visible.isNotEmpty) ...[
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 8),
                            child: Text('CONVERSATIONS', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.1)),
                          ),
                          for (final chat in visible)
                            ListTile(
                              contentPadding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                              leading: CircleAvatar(child: Text(chat.displayName.characters.first.toUpperCase())),
                              title: Text(chat.displayName, style: const TextStyle(fontWeight: FontWeight.w700)),
                              subtitle: Text(chat.preview, maxLines: 1, overflow: TextOverflow.ellipsis),
                              onTap: () => onOpen(chat),
                            ),
                        ],
                        if (matchingContacts.isNotEmpty) ...[
                          const Padding(
                            padding: EdgeInsets.only(top: 12, bottom: 8),
                            child: Text('CONTACTS', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.1)),
                          ),
                          for (final name in matchingContacts)
                            ListTile(
                              contentPadding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                              leading: CircleAvatar(child: Text(name.characters.first.toUpperCase())),
                              title: Text(name),
                              subtitle: const Text('Start a conversation'),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => onChatContact(name),
                            ),
                        ],
                      ],
                    ))
              : chats.isEmpty
                  ? _EmptyState(
                      icon: Icons.forum_rounded,
                      title: 'Your space to talk.',
                      message: 'Start a conversation by finding or adding someone. Your chats will appear here.',
                      action: FilledButton.icon(onPressed: onFindUser, icon: const Icon(Icons.person_search), label: const Text('Find a friend')),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                      itemCount: visible.length,
                      separatorBuilder: (_, __) => const Divider(height: 1, indent: 76),
                      itemBuilder: (context, index) {
                        final chat = visible[index];
                        return ListTile(
                          contentPadding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
                          leading: CircleAvatar(radius: 26, child: Text(chat.displayName.characters.first.toUpperCase())),
                          title: Text(chat.displayName, style: const TextStyle(fontWeight: FontWeight.w700)),
                          subtitle: Text(chat.preview, maxLines: 1, overflow: TextOverflow.ellipsis),
                          onTap: () => onOpen(chat),
                          trailing: PopupMenuButton<String>(
                            tooltip: 'Conversation options',
                            onSelected: (value) { if (value == 'delete') onDelete(chat); },
                            itemBuilder: (context) => const [
                              PopupMenuItem<String>(value: 'delete', child: Text('Delete conversation')),
                            ],
                          ),
                        );
                      },
                    ),
        ),

      ],
    );
  }
}

class _ContactsView extends StatelessWidget {
  const _ContactsView({required this.contacts, required this.search, required this.onAdd, required this.onChat, required this.onSearch, required this.onRemove, required this.onRename});
  final List<String> contacts;
  final TextEditingController search;
  final VoidCallback onAdd;
  final ValueChanged<String> onChat;
  final ValueChanged<String> onSearch;
  final ValueChanged<String> onRemove;
  final ValueChanged<String> onRename;

  @override
  Widget build(BuildContext context) {
    final visible = contacts.where((name) => name.toLowerCase().contains(search.text.toLowerCase())).toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: TextField(
          controller: search,
          onChanged: onSearch,
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search contacts'),
        ),
      ),
      Expanded(
        child: visible.isEmpty
            ? _EmptyState(
                icon: Icons.people_alt_outlined,
                title: 'Your people, your choice.',
                message: "Add a contact to start a conversation. Contacts are stored encrypted in this device's app-private storage.",
                action: FilledButton.icon(onPressed: onAdd, icon: const Icon(Icons.person_add_alt_1), label: const Text('Add contact')),
              )
            : ListView.builder(
                itemCount: visible.length,
                itemBuilder: (context, index) => ListTile(
                  leading: CircleAvatar(child: Text(visible[index].characters.first.toUpperCase())),
                  title: Text(visible[index]),
                  trailing: PopupMenuButton<String>(
                    tooltip: 'Contact options',
                    onSelected: (value) {
                      if (value == 'remove') onRemove(visible[index]);
                      if (value == 'rename') onRename(visible[index]);
                    },
                    itemBuilder: (context) => const [
                      PopupMenuItem<String>(value: 'rename', child: Text('Rename contact')),
                      PopupMenuItem<String>(
                        value: 'remove',
                        child: Text('Remove contact'),
                      ),
                    ],
                  ),
                  onTap: () => onChat(visible[index]),
                ),
              ),
      ),
    ]);
  }
}

class _PrivacyView extends StatelessWidget {
  const _PrivacyView({required this.onClear, required this.onExport, required this.onImport, required this.onDeleteAccount});

  final VoidCallback onClear;
  final VoidCallback onExport;
  final VoidCallback onImport;
  final VoidCallback onDeleteAccount;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      const Icon(Icons.shield_moon_outlined, size: 54),
      const SizedBox(height: 16),
      Text('Privacy comes first', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      const Text('Your account and contact list use Supabase. Chat history and drafts are stored in encrypted app-private storage on this device. Live message delivery is still being tested and is not guaranteed.'),
      const SizedBox(height: 20),
      const _PrivacyItem(icon: Icons.phone_android, title: 'Your conversations', detail: 'Your chat history and attachments are kept in the app on your device.'),
      const _PrivacyItem(icon: Icons.lock_outline, title: 'Encryption', detail: 'Saved app data is encrypted on your device. This is different from end-to-end encryption between people.'),
      const _PrivacyItem(icon: Icons.cloud_outlined, title: 'Messaging status', detail: 'Encrypted message delivery is under active testing. Messages may fail to send or arrive; do not rely on this test build for urgent communication.'),
      const SizedBox(height: 12),
      OutlinedButton.icon(onPressed: onExport, icon: const Icon(Icons.ios_share), label: const Text('Export encrypted backup')),
      const SizedBox(height: 8),
      OutlinedButton.icon(onPressed: onImport, icon: const Icon(Icons.restore), label: const Text('Restore encrypted backup')),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: onClear,
        icon: const Icon(Icons.delete_outline),
        label: const Text('Delete local data'),
      ),
      const SizedBox(height: 18),
      const Divider(),
      const SizedBox(height: 8),
      Text('Account removal', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
      const SizedBox(height: 6),
      const Text('Permanently delete your account after a fresh email verification. This is separate from deleting local data.'),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: onDeleteAccount,
        icon: const Icon(Icons.person_remove_alt_1),
        label: const Text('Delete account permanently'),
        style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
      ),
      const SizedBox(height: 12),
      const Divider(),
      Text('Legal and account controls', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
      TextButton.icon(
        onPressed: () async => launchUrl(Uri.parse('https://satishsapkota111-stack.github.io/Chatter-Android-Build/privacy.html'), mode: LaunchMode.externalApplication),
        icon: const Icon(Icons.privacy_tip_outlined),
        label: const Text('Read Privacy Policy'),
      ),
      TextButton.icon(
        onPressed: () async => launchUrl(Uri.parse('https://satishsapkota111-stack.github.io/Chatter-Android-Build/delete-account.html'), mode: LaunchMode.externalApplication),
        icon: const Icon(Icons.open_in_new),
        label: const Text('Request account deletion on the web'),
      ),
    ],
  );
}

class _PrivacyItem extends StatelessWidget {
  const _PrivacyItem({required this.icon, required this.title, required this.detail});
  final IconData icon;
  final String title;
  final String detail;
  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: ListTile(
      leading: Icon(icon),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Padding(padding: const EdgeInsets.only(top: 5), child: Text(detail)),
    ),
  );
}

class _ConversationPage extends StatefulWidget {
  const _ConversationPage({required this.chat, required this.onChanged, required this.onPersist});
  final _Chat chat;
  final VoidCallback onChanged;
  final Future<void> Function() onPersist;
  @override
  State<_ConversationPage> createState() => _ConversationPageState();
}

class _ConversationPageState extends State<_ConversationPage> {
  final _message = TextEditingController();
  LiveChatSession? _liveSession;
  DirectFileTransfer? _fileTransfer;
  String _liveStatus = 'Local only';
  String _transferStatus = 'Files: waiting';
  static const _incomingPrefix = '@mickey-in:';

  Future<void> _connectLiveChat() async {
    final peerId = widget.chat.peerId;
    if (peerId == null) return;
    if (mounted) setState(() => _liveStatus = 'Connecting…');
    try {
      final session = await LiveChatSession.connect(
        peerId: peerId,
        onMessage: (message) async {
          if (!mounted) throw StateError('Conversation closed before the message was saved.');
          final text = message['text'] as String?;
          if (text == null || text.isEmpty) return;
          setState(() {
            widget.chat.messages.add('$_incomingPrefix$text');
            widget.chat.preview = text;
          });
          widget.onChanged();
          await widget.onPersist();
        },
        onSignal: (signal) {
          final transfer = _fileTransfer;
          if (transfer != null) unawaited(transfer.handleSignal(signal));
        },
        onStatus: (status) {
          if (!mounted) return;
          setState(() => _liveStatus = status.toLowerCase().contains('subscribed') ? 'Live' : status);
        },
      );
      if (!mounted) {
        await session.close();
        return;
      }
      _liveSession = session;
      _fileTransfer = DirectFileTransfer(
        session: session,
        peerId: peerId,
        onStatus: (status) {
          if (mounted) setState(() => _transferStatus = status);
        },
        onFileReceived: (path, name, size) async {
          final metadata = await AttachmentVault.save(
            sourcePath: path,
            fileName: name,
            originalSize: size,
            kind: _kindFromName(name),
          );
          if (!mounted) return;
          setState(() {
            widget.chat.messages.add('$_attachmentPrefix${jsonEncode(metadata)}');
            widget.chat.preview = '📎 $name';
          });
          widget.onChanged();
          await widget.onPersist();
        },
      );
    } catch (error) {
      if (mounted) setState(() => _liveStatus = 'Offline');
    }
  }
  @override
  void initState() {
    super.initState();
    _message.text = widget.chat.draft;
    _connectLiveChat();
  }
  @override
  void dispose() {
    _message.dispose();
    unawaited(_fileTransfer?.close());
    unawaited(_liveSession?.close());
    super.dispose();
  }

  Future<void> _setNickname() async {
    final controller = TextEditingController(text: widget.chat.nickname);
    final nickname = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Set chat nickname'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Nickname', hintText: 'Leave blank to use contact name'),
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, ''), child: const Text('Clear')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    await _disposeDialogControllers([controller]);
    if (nickname == null || !mounted) return;
    setState(() => widget.chat.nickname = nickname.trim());
    widget.onChanged();
    await widget.onPersist();
  }

  Future<void> _editMessage(int index) async {
    if (index < 0 || index >= widget.chat.messages.length) return;
    final controller = TextEditingController(text: widget.chat.messages[index]);
    final updated = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Edit message'),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: 1,
          maxLines: 8,
          keyboardType: TextInputType.multiline,
          decoration: const InputDecoration(labelText: 'Message'),
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    await _disposeDialogControllers([controller]);
    if (updated == null || updated.isEmpty || !mounted || index >= widget.chat.messages.length) return;
    setState(() {
      widget.chat.messages[index] = updated;
      if (index == widget.chat.messages.length - 1) widget.chat.preview = updated;
    });
    widget.onChanged();
    await widget.onPersist();
  }


  Future<void> _showConversationDetails() async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Conversation details'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.person_outline), title: const Text('Contact'), subtitle: Text(widget.chat.displayName)),
            ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.wifi_outlined), title: const Text('Connection'), subtitle: Text(_liveStatus)),
            ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.verified_user_outlined), title: const Text('Privacy'), subtitle: const Text('Review how Mickey Chatbox protects your conversations')),
          ],
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
      ),
    );
  }

  Future<void> _showEmojiPicker() async {
    const emojis = <String>[
      '😀','😃','😄','😁','😆','😅','😂','🤣','🥲','😊','😇','🙂','🙃','😉','😍','🥰',
      '😘','😗','😋','😛','😜','🤪','🤗','🤔','🤭','🤫','😎','🥳','😭','😢','😡','🤯',
      '👍','👎','👏','🙌','🙏','🤝','💪','❤️','🧡','💛','💚','💙','💜','🖤','💔','💕',
      '💖','💯','🔥','✨','🎉','🎊','🌹','🌸','☀️','🌈','⭐','⚡','🍀','☕','🍕','🎂',
      '🐱','🐶','🦋','🌍','🚀','⚽','🎵','📸','💬','✅','❌','👀','🤷','💐','🫶','🧸',
    ];
    final emoji = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 18),
          child: SizedBox(
            height: 300,
            child: GridView.builder(
              itemCount: emojis.length,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 8, mainAxisSpacing: 4, crossAxisSpacing: 4),
              itemBuilder: (context, index) => InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => Navigator.pop(context, emojis[index]),
                child: Center(child: Text(emojis[index], style: const TextStyle(fontSize: 27))),
              ),
            ),
          ),
        ),
      ),
    );
    if (emoji == null || !mounted) return;
    final old = _message.value;
    final selection = old.selection;
    final start = selection.isValid ? selection.start : old.text.length;
    final end = selection.isValid ? selection.end : old.text.length;
    final updated = old.text.replaceRange(start, end, emoji);
    _message.value = TextEditingValue(text: updated, selection: TextSelection.collapsed(offset: start + emoji.length));
    widget.chat.draft = updated;
    await widget.onPersist();
    if (mounted) setState(() {});
  }

  Future<void> _send() async {
    final value = _message.text.trim();
    if (value.isEmpty) return;
    final peerId = widget.chat.peerId;
    final session = _liveSession;
    if (peerId != null) {
      if (session == null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Secure messaging is still connecting. Please try again in a moment.')));
        return;
      }
      try {
        final now = DateTime.now();
        await session.send(
          peerId: peerId,
          messageId: LiveChatSession.newMessageId(),
          text: value,
          sentAt: now,
        );
      } catch (error) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Message not sent: $error')));
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      widget.chat.messages.add(value);
      widget.chat.preview = value;
      widget.chat.draft = '';
      _message.clear();
    });
    widget.onChanged();
    await widget.onPersist();
    if (peerId == null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saved on this phone only. Add this person by their user ID to enable live messaging.')));
    }
  }

  static const _attachmentPrefix = '@mickey-attachment:';

  String _kindFromName(String name) {
    final extension = name.toLowerCase().split('.').last;
    if (['jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'bmp'].contains(extension)) return 'photo';
    if (['mp4', 'mov', 'mkv', 'webm', 'avi', '3gp'].contains(extension)) return 'video';
    if (['mp3', 'm4a', 'aac', 'wav', 'ogg', 'flac', 'opus'].contains(extension)) return 'audio';
    return 'file';
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  Map<String, dynamic>? _attachmentFromMessage(String message) {
    if (!message.startsWith(_attachmentPrefix)) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(message.substring(_attachmentPrefix.length)) as Map);
    } catch (_) {
      return null;
    }
  }

  Future<bool> _requireMediaPermission(String kind) async {
    final permission = switch (kind) {
      'photo' => Permission.photos,
      'video' => Permission.videos,
      'audio' => Permission.audio,
      _ => null,
    };
    if (permission == null) return true;
    var status = await permission.status;
    if (status.isGranted || status.isLimited) return true;
    status = await permission.request();
    if (status.isGranted || status.isLimited) return true;
    if (!mounted) return false;
    final openSettings = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('${kind[0].toUpperCase()}${kind.substring(1)} permission needed'),
        content: Text('Allow Chatter to access your $kind library to choose and send $kind. This feature stays disabled while access is denied.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Open settings')),
        ],
      ),
    );
    if (openSettings == true) await openAppSettings();
    return false;
  }

  Future<void> _pickAttachments(FileType type, String kind) async {
    if (kind == 'photo' || kind == 'video' || kind == 'audio') {
      if (!await _requireMediaPermission(kind)) return;
    }
    try {
      final result = await FilePicker.pickFiles(type: type);
      if (result.isEmpty || !mounted) return;
      for (final picked in result) {
        final path = picked.path;
        if (path == null) {
          throw StateError('Android did not provide access to ${picked.name}. Please choose a file stored on this device.');
        }
        var attachmentKind = kind;
        if (kind == 'file') {
          final detectedKind = _kindFromName(picked.name);
          if (detectedKind == 'photo' || detectedKind == 'video' || detectedKind == 'audio') {
            if (!await _requireMediaPermission(detectedKind)) continue;
            attachmentKind = detectedKind;
          }
        }
        final metadata = await AttachmentVault.save(
          sourcePath: path,
          fileName: picked.name,
          originalSize: await picked.length(),
          kind: attachmentKind,
        );
        final encoded = '$_attachmentPrefix${jsonEncode(metadata)}';
        widget.chat.messages.add(encoded);
        widget.chat.preview = '📎 ${picked.name}';
        if (mounted) setState(() {});
        widget.onChanged();
        await widget.onPersist();
        final peerId = widget.chat.peerId;
        if (peerId != null) {
          final transfer = _fileTransfer;
          if (transfer == null || _liveStatus != 'Live') {
            throw StateError('Live connection is not ready. Keep both chat screens open and retry.');
          }
          await transfer.sendFile(path: path, name: picked.name, size: await picked.length());
        }
      }
      if (!mounted) return;
      widget.onChanged();
      await widget.onPersist();
      if (!mounted) return;
      setState(() {});
      final sentLive = widget.chat.peerId != null;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(sentLive
            ? '${result.length} original file(s) transferred directly to the contact.'
            : '${result.length} original file(s) saved securely on this device. Add the contact by user ID to send them live.')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not attach file: $error')));
    }
  }

  Future<void> _shareAttachment(Map<String, dynamic> attachment) async {
    try {
      final file = await AttachmentVault.decryptToTemporary(attachment);
      await SharePlus.instance.share(ShareParams(
        files: [XFile(file.path, name: attachment['name'] as String)],
        subject: attachment['name'] as String,
      ));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open attachment: $error')));
    }
  }

  Widget _messageContent(String message) {
    final attachment = _attachmentFromMessage(message);
    if (attachment == null) {
      return _FormattedMessage(
        message: message,
        onCopyCode: (code) async {
          await Clipboard.setData(ClipboardData(text: code));
        },
      );
    }
    final kind = attachment['kind'] as String? ?? 'file';
    if (kind == 'photo' || kind == 'video') {
      return _AttachmentMediaPreview(
        attachment: attachment,
        onOpen: () => _shareAttachment(attachment),
      );
    }
    final icon = switch (kind) {
      'photo' => Icons.image_outlined,
      'video' => Icons.videocam_outlined,
      'audio' => Icons.audiotrack_rounded,
      _ => Icons.insert_drive_file_outlined,
    };
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, size: 27),
      const SizedBox(width: 10),
      Flexible(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(attachment['name'] as String? ?? 'Attachment', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 3),
        Text('${_formatBytes((attachment['size'] as num?)?.toInt() ?? 0)} · Original file', style: Theme.of(context).textTheme.bodySmall),
      ])),
      IconButton(
        tooltip: 'Open or share original file',
        onPressed: () => _shareAttachment(attachment),
        icon: const Icon(Icons.open_in_new_rounded),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(widget.chat.displayName),
        Text(_liveStatus, style: Theme.of(context).textTheme.labelSmall),
        Text(_transferStatus, style: Theme.of(context).textTheme.labelSmall),
      ]),
      actions: [
        PopupMenuButton<String>(
          tooltip: 'Chat options',
          onSelected: (value) { if (value == 'nickname') _setNickname(); if (value == 'details') _showConversationDetails(); },
          itemBuilder: (context) => const [
            PopupMenuItem<String>(value: 'nickname', child: Text('Set nickname')),
            PopupMenuItem<String>(value: 'details', child: Text('Conversation details')),
          ],
        ),
      ],
    ),
    body: Column(children: [
      Expanded(
        child: widget.chat.messages.isEmpty
            ? const _EmptyState(icon: Icons.mark_chat_unread_outlined, title: 'Say hello', message: 'Start a conversation. Live messaging is being prepared for this test release.')
            : ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: widget.chat.messages.length,
                itemBuilder: (context, index) {
                  final message = widget.chat.messages[index];
                  final incoming = message.startsWith(_incomingPrefix);
                  final visibleMessage = incoming ? message.substring(_incomingPrefix.length) : message;
                  return Dismissible(
                    key: ValueKey<String>('message-$index-${message.hashCode}'),
                    direction: DismissDirection.endToStart,
                    background: Container(
                      alignment: Alignment.centerRight,
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.only(right: 20),
                      decoration: BoxDecoration(color: Theme.of(context).colorScheme.errorContainer, borderRadius: BorderRadius.circular(18)),
                      child: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.onErrorContainer),
                    ),
                    onDismissed: (_) {
                      final removed = widget.chat.messages.removeAt(index);
                      final oldPreview = widget.chat.preview;
                      widget.chat.preview = widget.chat.messages.isEmpty ? 'Start a conversation' : widget.chat.messages.last;
                      widget.onChanged();
                      widget.onPersist();
                      ScaffoldMessenger.of(context).hideCurrentSnackBar();
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        content: const Text('Message deleted from this device.'),
                        action: SnackBarAction(label: 'Undo', onPressed: () {
                          widget.chat.messages.insert(index.clamp(0, widget.chat.messages.length).toInt(), removed);
                          widget.chat.preview = widget.chat.messages.isEmpty ? oldPreview : widget.chat.messages.last;
                          widget.onChanged();
                          widget.onPersist();
                          if (mounted) setState(() {});
                        }),
                      ));
                      setState(() {});
                    },
                    child: GestureDetector(
                      onLongPress: () => _editMessage(index),
                      child: Align(
                        alignment: incoming ? Alignment.centerLeft : Alignment.centerRight,
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
                          constraints: const BoxConstraints(maxWidth: 300),
                          decoration: BoxDecoration(color: incoming ? (Theme.of(context).brightness == Brightness.dark ? const Color(0xFF30343D) : const Color(0xFFE4E6EB)) : const Color(0xFF168BFF), borderRadius: BorderRadius.only(topLeft: const Radius.circular(18), topRight: const Radius.circular(18), bottomLeft: Radius.circular(incoming ? 4 : 18), bottomRight: Radius.circular(incoming ? 18 : 4))),
                          child: DefaultTextStyle(style: TextStyle(color: incoming ? Theme.of(context).colorScheme.onSurface : Colors.white, fontSize: 15), child: _messageContent(visibleMessage)),
                        ),
                      ),
                    ),
                  );
                },
              ),
      ),
      SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: Row(children: [
            PopupMenuButton<String>(
              tooltip: 'Attach original file',
              icon: const Icon(Icons.add_circle_outline_rounded),
              onSelected: (value) {
                switch (value) {
                  case 'photo':
                    _pickAttachments(FileType.image, 'photo');
                    break;
                  case 'video':
                    _pickAttachments(FileType.video, 'video');
                    break;
                  case 'audio':
                    _pickAttachments(FileType.audio, 'audio');
                    break;
                  case 'file':
                    _pickAttachments(FileType.any, 'file');
                    break;
                }
              },
              itemBuilder: (context) => const [
                PopupMenuItem(value: 'photo', child: ListTile(leading: Icon(Icons.photo_outlined), title: Text('Photos'), dense: true)),
                PopupMenuItem(value: 'video', child: ListTile(leading: Icon(Icons.video_library_outlined), title: Text('Videos'), dense: true)),
                PopupMenuItem(value: 'audio', child: ListTile(leading: Icon(Icons.audio_file_outlined), title: Text('Audio'), dense: true)),
                PopupMenuItem(value: 'file', child: ListTile(leading: Icon(Icons.attach_file), title: Text('Files'), dense: true)),
              ],
            ),
            IconButton(tooltip: 'Choose emoji', onPressed: _showEmojiPicker, icon: const Icon(Icons.emoji_emotions_outlined, color: Color(0xFF0084FF))),
            Expanded(child: TextField(controller: _message, minLines: 1, maxLines: 6, keyboardType: TextInputType.multiline, textInputAction: TextInputAction.newline, onSubmitted: (_) async => _send(), onChanged: (value) { widget.chat.draft = value; widget.onPersist(); }, decoration: const InputDecoration(hintText: 'Aa', isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 12)))),
            const SizedBox(width: 8),
            IconButton.filled(key: const ValueKey('send-message'), onPressed: _send, icon: const Icon(Icons.send_rounded)),
          ]),
        ),
      ),
    ]),
  );
}


/// Renders fenced code separately from prose so indentation and line breaks
/// remain intact. Each code block gets its own copy action directly below it.
class _FormattedMessage extends StatefulWidget {
  const _FormattedMessage({required this.message, required this.onCopyCode});
  final String message;
  final Future<void> Function(String) onCopyCode;

  @override
  State<_FormattedMessage> createState() => _FormattedMessageState();
}

class _FormattedMessageState extends State<_FormattedMessage> {
  static final RegExp _fencedCode = RegExp(r'```([^\n`]*)\n([\s\S]*?)(?:```|$)');
  final Set<int> _copiedBlocks = <int>{};

  @override
  Widget build(BuildContext context) {
    final normalized = widget.message.replaceAll('\r\n', '\n');
    final matches = _fencedCode.allMatches(normalized).toList();
    if (matches.isEmpty) return Text(widget.message);
    final children = <Widget>[];
    var cursor = 0;
    for (final match in matches) {
      if (match.start > cursor) {
        final prose = normalized.substring(cursor, match.start);
        if (prose.isNotEmpty) {
          children.add(Text(prose));
          children.add(const SizedBox(height: 8));
        }
      }
      final language = (match.group(1) ?? '').trim();
      final code = (match.group(2) ?? '').trimRight();
      final colors = Theme.of(context).colorScheme;
      children.add(Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colors.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (language.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 9, 12, 0),
                child: Text(language, style: TextStyle(
                  color: colors.onSurfaceVariant, fontSize: 11,
                  fontWeight: FontWeight.w700, letterSpacing: 0.5,
                )),
              ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.all(12),
              child: SelectableText(code, style: TextStyle(
                color: colors.onSurface, fontFamily: 'monospace',
                fontSize: 13, height: 1.45,
              )),
            ),
          ],
        ),
      ));
      final blockId = match.start;
      final copied = _copiedBlocks.contains(blockId);
      children.add(Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: ValueKey<String>('copy-code-$blockId'),
          onPressed: copied ? null : () async {
            try {
              await widget.onCopyCode(code);
              if (mounted) setState(() => _copiedBlocks.add(blockId));
            } catch (_) {
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Could not copy code.')),
              );
            }
          },
          icon: Icon(copied ? Icons.check_rounded : Icons.copy_rounded, size: 16),
          label: Text(copied ? 'Code copied.' : 'Copy code'),
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          ),
        ),
      ));
      cursor = match.end;
    }
    if (cursor < normalized.length) {
      children.add(Text(normalized.substring(cursor)));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }
}
class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.icon, required this.title, required this.message, this.action});
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 76, height: 76,
            decoration: BoxDecoration(color: Theme.of(context).colorScheme.primaryContainer, borderRadius: BorderRadius.circular(24)),
            child: Icon(icon, size: 34, color: Theme.of(context).colorScheme.onPrimaryContainer),
          ),
          const SizedBox(height: 22),
          Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 9),
          Text(message, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant, height: 1.45)),
          if (action != null) ...[const SizedBox(height: 22), action!],
        ]),
      ),
    ),
  );
}