import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

class ChatterBackupData {
  const ChatterBackupData({required this.contacts, required this.chats});

  final List<String> contacts;
  final List<Map<String, dynamic>> chats;
}

class EncryptedBackupService {
  static const int _version = 1;
  static const int _iterations = 2;
  static const int _memoryKiB = 19 * 1024;
  static const int _parallelism = 1;
  static const int _maxPlaintextBytes = 7 * 1024 * 1024;
  static const int _maxBackupBytes = 10 * 1024 * 1024;
  static const String _aadText = 'chatter-encrypted-backup-v1';

  static final AesGcm _cipher = AesGcm.with256bits();
  static final Argon2id _kdf = Argon2id(
    memory: _memoryKiB,
    parallelism: _parallelism,
    iterations: _iterations,
    hashLength: 32,
  );

  static Future<Uint8List> encrypt({
    required List<String> contacts,
    required List<Map<String, dynamic>> chats,
    required String passphrase,
  }) async {
    _validatePassphrase(passphrase);
    final plain = utf8.encode(jsonEncode({
      'contacts': contacts,
      'chats': chats,
      'exported_at': DateTime.now().toUtc().toIso8601String(),
    }));
    if (plain.length > _maxPlaintextBytes) {
      throw const FormatException('Backup is too large to export.');
    }

    final random = Random.secure();
    final salt = Uint8List.fromList(
      List<int>.generate(16, (_) => random.nextInt(256)),
    );
    final key = await _kdf.deriveKeyFromPassword(
      password: passphrase,
      nonce: salt,
    );
    final box = await _cipher.encrypt(
      plain,
      secretKey: key,
      aad: utf8.encode(_aadText),
    );

    final envelope = <String, dynamic>{
      'format': 'chatter-encrypted-backup',
      'version': _version,
      'kdf': 'Argon2id',
      'memory_kib': _memoryKiB,
      'iterations': _iterations,
      'parallelism': _parallelism,
      'cipher': 'AES-256-GCM',
      'salt': base64Encode(salt),
      'nonce': base64Encode(box.nonce),
      'ciphertext': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(envelope)));
  }

  static Future<ChatterBackupData> decrypt({
    required Uint8List bytes,
    required String passphrase,
  }) async {
    _validatePassphrase(passphrase);
    if (bytes.isEmpty || bytes.length > _maxBackupBytes) {
      throw const FormatException('Backup file is empty or too large.');
    }

    final dynamic decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const FormatException('This is not a valid Chatter backup file.');
    }
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != 'chatter-encrypted-backup' ||
        decoded['version'] != _version ||
        decoded['kdf'] != 'Argon2id' ||
        decoded['memory_kib'] != _memoryKiB ||
        decoded['iterations'] != _iterations ||
        decoded['parallelism'] != _parallelism ||
        decoded['cipher'] != 'AES-256-GCM') {
      throw const FormatException('Unsupported Chatter backup format.');
    }

    try {
      final salt = base64Decode(decoded['salt'] as String);
      final nonce = base64Decode(decoded['nonce'] as String);
      final ciphertext = base64Decode(decoded['ciphertext'] as String);
      final mac = base64Decode(decoded['mac'] as String);
      if (salt.length != 16 || nonce.length != 12 || mac.length != 16) {
        throw const FormatException('Backup encryption metadata is invalid.');
      }
      final key = await _kdf.deriveKeyFromPassword(
        password: passphrase,
        nonce: salt,
      );
      final plaintext = await _cipher.decrypt(
        SecretBox(ciphertext, nonce: nonce, mac: Mac(mac)),
        secretKey: key,
        aad: utf8.encode(_aadText),
      );
      final payload = jsonDecode(utf8.decode(plaintext));
      if (payload is! Map<String, dynamic> ||
          payload['contacts'] is! List ||
          payload['chats'] is! List) {
        throw const FormatException('Backup content is invalid.');
      }
      final rawContacts = payload['contacts'] as List;
      final rawChats = payload['chats'] as List;
      if (rawContacts.any((value) => value is! String) ||
          rawChats.any((value) => value is! Map)) {
        throw const FormatException('Backup content has invalid entries.');
      }
      final contacts = rawContacts.cast<String>().toList();
      final chats = rawChats
          .map((value) => Map<String, dynamic>.from(value as Map))
          .toList();
      if (chats.any((chat) =>
          chat['name'] is! String ||
          (chat['preview'] != null && chat['preview'] is! String) ||
          (chat['messages'] is! List) ||
          (chat['messages'] as List).any((message) => message is! String))) {
        throw const FormatException('Backup conversation data is invalid.');
      }
      return ChatterBackupData(contacts: contacts, chats: chats);
    } on SecretBoxAuthenticationError {
      throw const FormatException(
        'The passphrase is incorrect or the backup file was modified.',
      );
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException(
        'The passphrase is incorrect or the backup file is damaged.',
      );
    }
  }

  static void _validatePassphrase(String value) {
    if (value.trim().length < 12) {
      throw const FormatException(
        'Use a backup passphrase with at least 12 characters.',
      );
    }
  }
}
