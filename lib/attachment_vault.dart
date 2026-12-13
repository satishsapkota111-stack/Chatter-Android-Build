import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

/// Keeps original attachment bytes encrypted in this device's app-private area.
/// The stored file is ciphertext; metadata is persisted inside the encrypted chat vault.
class AttachmentVault {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
  );
  static const _keyName = 'mickey_chatbox.attachment_key.v1';
  static final _algorithm = AesGcm.with256bits();

  static Future<SecretKey> _key() async {
    final stored = await _storage.read(key: _keyName);
    if (stored != null) {
      final bytes = base64Url.decode(stored);
      if (bytes.length != 32) {
        throw StateError('Attachment encryption key is invalid. Existing files were left untouched.');
      }
      return SecretKey(bytes);
    }
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    await _storage.write(key: _keyName, value: base64UrlEncode(bytes));
    return SecretKey(bytes);
  }

  static Future<Map<String, dynamic>> save({
    required String sourcePath,
    required String fileName,
    required int originalSize,
    required String kind,
  }) async {
    final source = File(sourcePath);
    if (!await source.exists()) throw StateError('The selected file is no longer available.');
    if (await source.length() != originalSize) {
      throw StateError('The selected file changed while it was being prepared. Please select it again.');
    }
    final directory = await getApplicationSupportDirectory();
    final folder = Directory('${directory.path}/attachments');
    await folder.create(recursive: true);
    final id = '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';
    final stored = File('${folder.path}/$id.mcbx');
    final key = await _key();
    final sink = stored.openWrite();
    sink.add(ascii.encode('MCB2'));
    var written = 0;
    try {
      await for (final block in source.openRead()) {
        var offset = 0;
        while (offset < block.length) {
          final end = (offset + 64 * 1024).clamp(0, block.length).toInt();
          final plain = block.sublist(offset, end);
          final box = await _algorithm.encrypt(plain, secretKey: key);
          final header = ByteData(4)..setUint32(0, plain.length, Endian.big);
          sink.add(header.buffer.asUint8List());
          sink.add(box.nonce);
          sink.add(box.mac.bytes);
          sink.add(box.cipherText);
          written += plain.length;
          offset = end;
        }
      }
      await sink.flush();
      await sink.close();
    } catch (_) {
      await sink.close();
      if (await stored.exists()) await stored.delete();
      rethrow;
    }
    if (written != originalSize) {
      if (await stored.exists()) await stored.delete();
      throw StateError('The file changed while it was being encrypted. Please select it again.');
    }
    return <String, dynamic>{
      'id': id,
      'name': fileName,
      'size': originalSize,
      'kind': kind,
      'path': stored.path,
    };
  }

  static Future<File> decryptToTemporary(Map<String, dynamic> attachment) async {
    final stored = File(attachment['path'] as String);
    final input = await stored.open();
    final directory = await getTemporaryDirectory();
    final safeName = (attachment['name'] as String).replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final output = File('${directory.path}/mickey-share-${DateTime.now().microsecondsSinceEpoch}-$safeName');
    final sink = output.openWrite();
    try {
      final prefix = await input.read(4);
      if (ascii.decode(prefix, allowInvalid: true) == 'MCB2') {
        while (await input.position() < await input.length()) {
          final lengthBytes = await input.read(4);
          if (lengthBytes.length != 4) throw const FormatException('Attachment chunk header is incomplete.');
          final length = ByteData.sublistView(Uint8List.fromList(lengthBytes)).getUint32(0, Endian.big);
          if (length == 0 || length > 64 * 1024) throw const FormatException('Attachment chunk size is invalid.');
          final nonce = await input.read(12);
          final mac = await input.read(16);
          final cipherText = await input.read(length);
          if (nonce.length != 12 || mac.length != 16 || cipherText.length != length) {
            throw const FormatException('Attachment chunk is incomplete.');
          }
          final plain = await _algorithm.decrypt(
            SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
            secretKey: await _key(),
          );
          sink.add(plain);
        }
      } else {
        final rest = await input.read(await input.length() - await input.position());
        final all = <int>[...prefix, ...rest];
        if (all.length < 28) throw StateError('This attachment is incomplete or damaged.');
        final plain = await _algorithm.decrypt(
          SecretBox(
            all.sublist(28),
            nonce: all.sublist(0, 12),
            mac: Mac(all.sublist(12, 28)),
          ),
          secretKey: await _key(),
        );
        sink.add(plain);
      }
      await sink.flush();
      await sink.close();
      return output;
    } catch (_) {
      await sink.close();
      if (await output.exists()) await output.delete();
      rethrow;
    } finally {
      await input.close();
    }
  }

  static Future<void> deleteStoredAttachment(Map<String, dynamic> attachment) async {
    final rawPath = attachment['path'];
    if (rawPath is! String || rawPath.isEmpty) return;
    final directory = await getApplicationSupportDirectory();
    final folder = Directory('${directory.path}/attachments');
    final target = File(rawPath);
    final normalizedFolder = folder.absolute.path;
    final normalizedTarget = target.absolute.path;
    if (!normalizedTarget.startsWith('$normalizedFolder/')) {
      throw StateError('Refusing to delete an attachment outside Chatter storage.');
    }
    if (await target.exists()) await target.delete();
  }

  static Future<void> clearAll() async {
    final directory = await getApplicationSupportDirectory();
    final folder = Directory('${directory.path}/attachments');
    if (await folder.exists()) await folder.delete(recursive: true);
    await _storage.delete(key: _keyName);
  }

  
}
