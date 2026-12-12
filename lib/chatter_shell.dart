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

import 'attachment_vault.dart';
import 'direct_file_transfer.dart';
import 'backup_service.dart';
import 'live_chat_session.dart';
import 'local_vault.dart';
import 'push_notification_service.dart';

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
  const ChatterShell({super.key, required this.store});

  final ChatStore store;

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

  Future<void> _exportEncryptedBackup() async {
    final passphrase = await _requestBackupPassphrase(confirm: true);
    if (passphrase == null || !mounted) return;
    File? exportFile;
    try {
      final bytes = await EncryptedBackupService.encrypt(
        contacts: widget.store.loadContacts(),
        chats: widget.store.loadChats(),
        passphrase: passphrase,
      );
      final directory = await getTemporaryDirectory();
      exportFile = File('${directory.path}/chatter-backup-${DateTime.now().millisecondsSinceEpoch}.chatterbackup');
      await exportFile.writeAsBytes(bytes, flush: true);
      await SharePlus.instance.share(ShareParams(
        files: [XFile(exportFile.path)],
        subject: 'Mickey Chatbox encrypted backup',
        text: 'This backup is encrypted. Keep your passphrase separate from the file.',
      ));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Backup export failed: $error')));
    } finally {
      try {
        if (exportFile != null && await exportFile.exists()) await exportFile.delete();
      } catch (_) {
        // The file is encrypted; a later cache cleanup can remove it if needed.
      }
    }
  }
  Future<void> _importEncryptedBackup() async {
    FilePickerResult? picked;
    try {
      picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['chatterbackup'],
        withData: false,
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open backup picker: $error')));
      return;
    }
    if (picked == null || picked.files.isEmpty || !mounted) return;
    final selectedFile = picked.files.single;
    Uint8List? bytes;
    try {
      if (selectedFile.path != null) {
        final backupFile = File(selectedFile.path!);
        final size = await backupFile.length();
        if (!mounted) return;
        if (size > 10 * 1024 * 1024) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Backup file exceeds the 10 MB safety limit.')));
          return;
        }
        bytes = await backupFile.readAsBytes();
        if (!mounted) return;
      } else {
        bytes = selectedFile.bytes;
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not read backup file: $error')));
      return;
    }
    if (!mounted) return;
    if (bytes == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not read the selected backup file.')));
      return;
    }
    final passphrase = await _requestBackupPassphrase(confirm: false);
    if (passphrase == null || !mounted) return;
    try {
      final backup = await EncryptedBackupService.decrypt(bytes: bytes, passphrase: passphrase);
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Restore this backup?'),
          content: const Text('Restoring replaces the contacts and chat history currently stored on this device.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Replace local data')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      await widget.store.replaceAll(contacts: backup.contacts, chats: backup.chats);
      if (!mounted) return;
      setState(() {
        _contacts..clear()..addAll(backup.contacts);
        _chats..clear()..addAll(backup.chats.map(_Chat.fromMap));
        _tab = 0;
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Encrypted backup restored on this device.')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Backup restore failed: $error')));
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
              if (RegExp(r'^\\d{6}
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

  Future<void> _findAndAddUser() async {
    final controller = TextEditingController();
    final token = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Find someone by user ID'),
        content: TextField(controller: controller, autofocus: true, textCapitalization: TextCapitalization.characters, decoration: const InputDecoration(labelText: 'Shareable user ID')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Search')),
        ],
      ),
    );
    await _disposeDialogControllers([controller]);
    if (token == null || token.trim().isEmpty || !mounted) return;
    final client = _availableSupabaseClient;
    if (client == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Account lookup requires a connected account.')));
      return;
    }
    try {
      final rows = await client.rpc('add_contact_by_token', params: {'lookup_token': token.trim()});
      final results = (rows as List).cast<Map<String, dynamic>>();
      if (results.isEmpty) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No account was found for that user ID.')));
        return;
      }
      final profile = results.first;
      final name = (profile['display_name'] as String? ?? 'Mickey Chatbox user').trim();
      final peerId = profile['id'] as String?;
      if (peerId != null) _contactIdsByName[name.toLowerCase()] = peerId;
      if (profile['id'] == client.auth.currentUser?.id) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('That is your own user ID.')));
        return;
      }
      if (!_contacts.any((item) => item.toLowerCase() == name.toLowerCase())) {
        _contacts.add(name);
        await widget.store.saveContacts(_contacts);
      }
      if (!mounted) return;
      setState(() => _tab = 1);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$name found and added on this device.')));
    } on PostgrestException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('User lookup unavailable: ${error.message}')));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not search for that user: $error')));
    }
  }

  Future<void> _addContact() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Add a contact'),
        content: TextField(
          controller: controller,          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'Name'),
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Add')),
        ],
      ),
    );
    await _disposeDialogControllers([controller]);
    if (name == null || name.isEmpty || !mounted) return;
    setState(() {
      if (!_contacts.any((item) => item.toLowerCase() == name.toLowerCase())) _contacts.add(name);
      _tab = 1;
    });
    await widget.store.saveContacts(_contacts);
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
                        gradient: const LinearGradient(colors: [Color(0xFFF0EDFF), Color(0xFFE8F8F2)], begin: Alignment.topLeft, end: Alignment.bottomRight),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: const Color(0xFFE7EAFA)),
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
                          Expanded(child: SelectableText(snapshot.connectionState == ConnectionState.waiting ? 'Loading…' : (token ?? 'Not assigned yet'), style: const TextStyle(fontSize: 14, letterSpacing: 1.4, fontWeight: FontWeight.w800, color: Color(0xFF5148B5)))),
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
              ListTile(leading: const Icon(Icons.person_outline), title: const Text('Profile'), selected: _tab == 3, onTap: () { Navigator.pop(context); setState(() => _tab = 3); }),
              ListTile(leading: const Icon(Icons.shield_outlined), title: const Text('Privacy'), selected: _tab == 2, onTap: () { Navigator.pop(context); setState(() => _tab = 2); }),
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
      floatingActionButton: _tab == 0
          ? FloatingActionButton.extended(
              onPressed: _addContact,
              icon: const Icon(Icons.edit_square),
              label: const Text('New chat'),
            )
          : null,
    );
  }
}

class _ProfileView extends StatelessWidget {
  const _ProfileView();

  @override
  Widget build(BuildContext context) {
    final client = _availableSupabaseClient;
    if (client == null) {
      return const Center(child: Text('Sign in to view your account profile.'));
    }
    final user = client.auth.currentUser;
    return FutureBuilder<dynamic>(
      future: client.rpc('get_my_profile'),
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        if (snapshot.hasError) return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('Could not load your profile: ${snapshot.error}')));
        final rows = (snapshot.data as List?) ?? const [];
        final data = rows.isEmpty ? <String, dynamic>{} : rows.first as Map<String, dynamic>;
        final name = data['display_name'] as String? ?? user?.userMetadata?['display_name'] as String? ?? 'Mickey Chatbox user';
        return ListView(
          padding: const EdgeInsets.all(22),
          children: [
            const SizedBox(height: 24),
            const CircleAvatar(radius: 42, child: Icon(Icons.person, size: 44)),
            const SizedBox(height: 14),
            Text(name, textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
            Text(user?.email ?? '', textAlign: TextAlign.center),
            const SizedBox(height: 18),
            const Text('Your shareable user ID and copy button are available at the top of the navigation menu.'),
          ],
        );
      },
    );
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

    return Column(
      children: [
        SizedBox(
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
          child: chats.isEmpty
              ? _EmptyState(
                  icon: Icons.forum_rounded,
                  title: 'Your space to talk.',
                  message: 'Start a conversation by finding or adding someone. Your chats will appear here.',
                  action: FilledButton.icon(onPressed: onFindUser, icon: const Icon(Icons.person_search), label: const Text('Find a friend')),
                )
              : visible.isEmpty
                  ? const _EmptyState(icon: Icons.search_off_rounded, title: 'No chats found', message: 'Try another name or a word from a recent message.')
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
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: TextField(
              key: const ValueKey('chat-search-bottom'),
              controller: search,
              onChanged: onSearch,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: 'Search people, user ID or messages',
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (query.isNotEmpty)
                      IconButton(
                        tooltip: 'Clear search',
                        onPressed: () { search.clear(); onSearch(''); },
                        icon: const Icon(Icons.close),
                      ),
                    IconButton(
                      tooltip: 'Find user by ID',
                      onPressed: onFindUser,
                      icon: const Icon(Icons.person_search),
                    ),
                  ],
                ),
              ),
            ),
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
      const Text('Your account and user-ID contact list use Supabase. Your local conversations and drafts remain on this device; message delivery is not connected yet.'),
      const SizedBox(height: 20),
      const _PrivacyItem(icon: Icons.phone_android, title: 'Your device, your data', detail: 'Contacts and conversations are encrypted on this device. The database key is held in platform secure storage.'),
      const _PrivacyItem(icon: Icons.lock_outline, title: 'Local data encryption is enabled', detail: 'This protects saved data at rest. It is not end-to-end encryption, and messages are not sent to other people yet.'),
      const _PrivacyItem(icon: Icons.cloud_off_outlined, title: 'Messages stay on this device', detail: 'Contacts added by shareable user ID are stored in the account directory. Conversations and drafts are not uploaded or delivered yet.'),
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
          if (!mounted) return;
          final text = message['text'] as String?;
          if (text == null || text.isEmpty) return;
          setState(() {
            widget.chat.messages.add('$_incomingPrefix$text');
            widget.chat.preview = text;
          });
          widget.onChanged();
          widget.onPersist();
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

  Future<void> _send() async {
    final value = _message.text.trim();
    if (value.isEmpty) return;
    final peerId = widget.chat.peerId;
    final session = _liveSession;
    if (peerId != null) {
      if (session == null || _liveStatus != 'Live') {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('This contact is not connected right now. Message was not sent.')));
        return;
      }
      try {
        final now = DateTime.now();
        await session.send(
          peerId: peerId,          messageId: '${now.microsecondsSinceEpoch}',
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

  Future<void> _pickAttachments(FileType type, String kind) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: type,
        allowMultiple: true,
        withData: false,
      );
      if (result == null || !mounted) return;
      for (final picked in result.files) {
        final path = picked.path;
        if (path == null) {
          throw StateError('Android did not provide access to ${picked.name}. Please choose a file stored on this device.');
        }
        final metadata = await AttachmentVault.save(
          sourcePath: path,
          fileName: picked.name,
          originalSize: picked.size,
          kind: kind,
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
          await transfer.sendFile(path: path, name: picked.name, size: picked.size);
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
            ? '${result.files.length} original file(s) transferred directly to the contact.'
            : '${result.files.length} original file(s) saved securely on this device. Add the contact by user ID to send them live.')),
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
    if (attachment == null) return Text(message);
    final kind = attachment['kind'] as String? ?? 'file';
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
          onSelected: (value) { if (value == 'nickname') _setNickname(); },
          itemBuilder: (context) => const [
            PopupMenuItem<String>(value: 'nickname', child: Text('Set nickname')),
          ],
        ),
      ],
    ),
    body: Column(children: [
      Expanded(
        child: widget.chat.messages.isEmpty
            ? const _EmptyState(icon: Icons.mark_chat_unread_outlined, title: 'Say hello', message: 'Messages are saved encrypted on this device. Sending to another person is not connected yet.')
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
                          decoration: BoxDecoration(color: incoming ? Theme.of(context).colorScheme.secondaryContainer : Theme.of(context).colorScheme.primaryContainer, borderRadius: BorderRadius.circular(18)),
                          child: _messageContent(visibleMessage),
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
            Expanded(child: TextField(controller: _message, minLines: 1, maxLines: 6, keyboardType: TextInputType.multiline, textInputAction: TextInputAction.newline, onSubmitted: (_) async => _send(), onChanged: (value) { widget.chat.draft = value; widget.onPersist(); }, decoration: const InputDecoration(hintText: 'Write a message…'))),
            const SizedBox(width: 8),
            IconButton.filled(key: const ValueKey('send-message'), onPressed: _send, icon: const Icon(Icons.send_rounded)),
          ]),
        ),
      ),
    ]),
  );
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
}).hasMatch(value)) Navigator.pop(dialogContext, value);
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
      // Remove this device's push registration while the verified session is still usable.
      try { await PushNotificationService.instance.unregisterForSignOut(); } catch (_) {}
      final response = await client.functions.invoke('delete-account', body: <String, dynamic>{});
      if (response.status < 200 || response.status >= 300) {
        throw Exception('The server did not confirm account deletion.');
      }
      final payload = response.data;
      if (payload is! Map || payload['deleted'] != true) {
        throw Exception('The server did not confirm account deletion.');
      }

      // Cloud account deletion is confirmed. Now erase this device's private account data.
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
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.details is Map && (error.details as Map)['error'] is String ? (error.details as Map)['error'] as String : 'Account deletion was not completed. Your local data was kept.')));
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

  Future<void> _findAndAddUser() async {
    final controller = TextEditingController();
    final token = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Find someone by user ID'),
        content: TextField(controller: controller, autofocus: true, textCapitalization: TextCapitalization.characters, decoration: const InputDecoration(labelText: 'Shareable user ID')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Search')),
        ],
      ),
    );
    await _disposeDialogControllers([controller]);
    if (token == null || token.trim().isEmpty || !mounted) return;
    final client = _availableSupabaseClient;
    if (client == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Account lookup requires a connected account.')));
      return;
    }
    try {
      final rows = await client.rpc('add_contact_by_token', params: {'lookup_token': token.trim()});
      final results = (rows as List).cast<Map<String, dynamic>>();
      if (results.isEmpty) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No account was found for that user ID.')));
        return;
      }
      final profile = results.first;
      final name = (profile['display_name'] as String? ?? 'Mickey Chatbox user').trim();
      final peerId = profile['id'] as String?;
      if (peerId != null) _contactIdsByName[name.toLowerCase()] = peerId;
      if (profile['id'] == client.auth.currentUser?.id) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('That is your own user ID.')));
        return;
      }
      if (!_contacts.any((item) => item.toLowerCase() == name.toLowerCase())) {
        _contacts.add(name);
        await widget.store.saveContacts(_contacts);
      }
      if (!mounted) return;
      setState(() => _tab = 1);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$name found and added on this device.')));
    } on PostgrestException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('User lookup unavailable: ${error.message}')));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not search for that user: $error')));
    }
  }

  Future<void> _addContact() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Add a contact'),
        content: TextField(
          controller: controller,          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'Name'),
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Add')),
        ],
      ),
    );
    await _disposeDialogControllers([controller]);
    if (name == null || name.isEmpty || !mounted) return;
    setState(() {
      if (!_contacts.any((item) => item.toLowerCase() == name.toLowerCase())) _contacts.add(name);
      _tab = 1;
    });
    await widget.store.saveContacts(_contacts);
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
      _PrivacyView(onClear: _clearLocalData, onExport: _exportEncryptedBackup, onImport: _importEncryptedBackup),
      const _ProfileView(),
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
                        gradient: const LinearGradient(colors: [Color(0xFFF0EDFF), Color(0xFFE8F8F2)], begin: Alignment.topLeft, end: Alignment.bottomRight),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: const Color(0xFFE7EAFA)),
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
                          Expanded(child: SelectableText(snapshot.connectionState == ConnectionState.waiting ? 'Loading…' : (token ?? 'Not assigned yet'), style: const TextStyle(fontSize: 14, letterSpacing: 1.4, fontWeight: FontWeight.w800, color: Color(0xFF5148B5)))),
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
              ListTile(leading: const Icon(Icons.person_outline), title: const Text('Profile'), selected: _tab == 3, onTap: () { Navigator.pop(context); setState(() => _tab = 3); }),
              ListTile(leading: const Icon(Icons.shield_outlined), title: const Text('Privacy'), selected: _tab == 2, onTap: () { Navigator.pop(context); setState(() => _tab = 2); }),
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
      floatingActionButton: _tab == 0
          ? FloatingActionButton.extended(
              onPressed: _addContact,
              icon: const Icon(Icons.edit_square),
              label: const Text('New chat'),
            )
          : null,
    );
  }
}

class _ProfileView extends StatelessWidget {
  const _ProfileView();

  @override
  Widget build(BuildContext context) {
    final client = _availableSupabaseClient;
    if (client == null) {
      return const Center(child: Text('Sign in to view your account profile.'));
    }
    final user = client.auth.currentUser;
    return FutureBuilder<dynamic>(
      future: client.rpc('get_my_profile'),
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        if (snapshot.hasError) return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('Could not load your profile: ${snapshot.error}')));
        final rows = (snapshot.data as List?) ?? const [];
        final data = rows.isEmpty ? <String, dynamic>{} : rows.first as Map<String, dynamic>;
        final name = data['display_name'] as String? ?? user?.userMetadata?['display_name'] as String? ?? 'Mickey Chatbox user';
        return ListView(
          padding: const EdgeInsets.all(22),
          children: [
            const SizedBox(height: 24),
            const CircleAvatar(radius: 42, child: Icon(Icons.person, size: 44)),
            const SizedBox(height: 14),
            Text(name, textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
            Text(user?.email ?? '', textAlign: TextAlign.center),
            const SizedBox(height: 18),
            const Text('Your shareable user ID and copy button are available at the top of the navigation menu.'),
          ],
        );
      },
    );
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

    return Column(
      children: [
        SizedBox(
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
          child: chats.isEmpty
              ? _EmptyState(
                  icon: Icons.forum_rounded,
                  title: 'Your space to talk.',
                  message: 'Start a conversation by finding or adding someone. Your chats will appear here.',
                  action: FilledButton.icon(onPressed: onFindUser, icon: const Icon(Icons.person_search), label: const Text('Find a friend')),
                )
              : visible.isEmpty
                  ? const _EmptyState(icon: Icons.search_off_rounded, title: 'No chats found', message: 'Try another name or a word from a recent message.')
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
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: TextField(
              key: const ValueKey('chat-search-bottom'),
              controller: search,
              onChanged: onSearch,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: 'Search people, user ID or messages',
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (query.isNotEmpty)
                      IconButton(
                        tooltip: 'Clear search',
                        onPressed: () { search.clear(); onSearch(''); },
                        icon: const Icon(Icons.close),
                      ),
                    IconButton(
                      tooltip: 'Find user by ID',
                      onPressed: onFindUser,
                      icon: const Icon(Icons.person_search),
                    ),
                  ],
                ),
              ),
            ),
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
  const _PrivacyView({required this.onClear, required this.onExport, required this.onImport});

  final VoidCallback onClear;
  final VoidCallback onExport;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      const Icon(Icons.shield_moon_outlined, size: 54),
      const SizedBox(height: 16),
      Text('Privacy comes first', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      const Text('Your account and user-ID contact list use Supabase. Your local conversations and drafts remain on this device; message delivery is not connected yet.'),
      const SizedBox(height: 20),
      const _PrivacyItem(icon: Icons.phone_android, title: 'Your device, your data', detail: 'Contacts and conversations are encrypted on this device. The database key is held in platform secure storage.'),
      const _PrivacyItem(icon: Icons.lock_outline, title: 'Local data encryption is enabled', detail: 'This protects saved data at rest. It is not end-to-end encryption, and messages are not sent to other people yet.'),
      const _PrivacyItem(icon: Icons.cloud_off_outlined, title: 'Messages stay on this device', detail: 'Contacts added by shareable user ID are stored in the account directory. Conversations and drafts are not uploaded or delivered yet.'),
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
          if (!mounted) return;
          final text = message['text'] as String?;
          if (text == null || text.isEmpty) return;
          setState(() {
            widget.chat.messages.add('$_incomingPrefix$text');
            widget.chat.preview = text;
          });
          widget.onChanged();
          widget.onPersist();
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

  Future<void> _send() async {
    final value = _message.text.trim();
    if (value.isEmpty) return;
    final peerId = widget.chat.peerId;
    final session = _liveSession;
    if (peerId != null) {
      if (session == null || _liveStatus != 'Live') {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('This contact is not connected right now. Message was not sent.')));
        return;
      }
      try {
        final now = DateTime.now();
        await session.send(
          peerId: peerId,          messageId: '${now.microsecondsSinceEpoch}',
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

  Future<void> _pickAttachments(FileType type, String kind) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: type,
        allowMultiple: true,
        withData: false,
      );
      if (result == null || !mounted) return;
      for (final picked in result.files) {
        final path = picked.path;
        if (path == null) {
          throw StateError('Android did not provide access to ${picked.name}. Please choose a file stored on this device.');
        }
        final metadata = await AttachmentVault.save(
          sourcePath: path,
          fileName: picked.name,
          originalSize: picked.size,
          kind: kind,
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
          await transfer.sendFile(path: path, name: picked.name, size: picked.size);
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
            ? '${result.files.length} original file(s) transferred directly to the contact.'
            : '${result.files.length} original file(s) saved securely on this device. Add the contact by user ID to send them live.')),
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
    if (attachment == null) return Text(message);
    final kind = attachment['kind'] as String? ?? 'file';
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
          onSelected: (value) { if (value == 'nickname') _setNickname(); },
          itemBuilder: (context) => const [
            PopupMenuItem<String>(value: 'nickname', child: Text('Set nickname')),
          ],
        ),
      ],
    ),
    body: Column(children: [
      Expanded(
        child: widget.chat.messages.isEmpty
            ? const _EmptyState(icon: Icons.mark_chat_unread_outlined, title: 'Say hello', message: 'Messages are saved encrypted on this device. Sending to another person is not connected yet.')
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
                          decoration: BoxDecoration(color: incoming ? Theme.of(context).colorScheme.secondaryContainer : Theme.of(context).colorScheme.primaryContainer, borderRadius: BorderRadius.circular(18)),
                          child: _messageContent(visibleMessage),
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
            Expanded(child: TextField(controller: _message, minLines: 1, maxLines: 6, keyboardType: TextInputType.multiline, textInputAction: TextInputAction.newline, onSubmitted: (_) async => _send(), onChanged: (value) { widget.chat.draft = value; widget.onPersist(); }, decoration: const InputDecoration(hintText: 'Write a message…'))),
            const SizedBox(width: 8),
            IconButton.filled(key: const ValueKey('send-message'), onPressed: _send, icon: const Icon(Icons.send_rounded)),
          ]),
        ),
      ),
    ]),
  );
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