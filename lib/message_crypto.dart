import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// X25519 + HKDF + AES-256-GCM direct-message encryption.
/// Peer keys are pinned on first use (TOFU); compare fingerprints out-of-band
/// before treating a contact identity as verified.
class MessageCrypto {
  MessageCrypto._(this._selfId, this._peerId, this._key);

  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
  );
  static final _x25519 = X25519();
  static final _aes = AesGcm.with256bits();
  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  final String _selfId;
  final String _peerId;
  final SecretKey _key;

  static String _b64(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
  static List<int> _decode(String value) =>
      base64Url.decode(base64Url.normalize(value));

  static Future<MessageCrypto> open({
    required SupabaseClient client,
    required String peerId,
  }) async {
    final selfId = client.auth.currentUser?.id;
    if (selfId == null || peerId == selfId) {
      throw StateError('A signed-in account and a different contact are required.');
    }

    final privateName = 'chatter.e2ee.x25519.private.v1.$selfId';
    final publicName = 'chatter.e2ee.x25519.public.v1.$selfId';
    final privateStored = await _storage.read(key: privateName);
    final publicStored = await _storage.read(key: publicName);
    late final SimpleKeyPair keyPair;
    late final String publicEncoded;

    if (privateStored == null && publicStored == null) {
      keyPair = await _x25519.newKeyPair();
      final privateBytes = await keyPair.extractPrivateKeyBytes();
      publicEncoded = _b64((await keyPair.extractPublicKey()).bytes);
      await _storage.write(key: privateName, value: _b64(privateBytes));
      await _storage.write(key: publicName, value: publicEncoded);
    } else if (privateStored != null && publicStored != null) {
      keyPair = await _x25519.newKeyPairFromSeed(_decode(privateStored));
      publicEncoded = _b64((await keyPair.extractPublicKey()).bytes);
      if (publicEncoded != publicStored) {
        throw StateError('The local encryption identity is inconsistent. Existing keys were not replaced.');
      }
    } else {
      throw StateError('The local encryption identity is incomplete. Chatter refused to replace it.');
    }

    await client.rpc('set_my_encryption_public_key', params: {
      'target_public_key': publicEncoded,
    });
    final peerEncoded = await client.rpc(
      'get_contact_encryption_public_key',
      params: {'target_user_id': peerId},
    ) as String?;
    if (peerEncoded == null || peerEncoded.isEmpty) {
      throw StateError('This contact has not opened Chatter on a device with encryption support yet.');
    }

    final pinName = 'chatter.e2ee.peer.v1.$selfId.$peerId';
    final pinned = await _storage.read(key: pinName);
    if (pinned != null && pinned != peerEncoded) {
      throw StateError('This contact’s encryption key changed. Messaging is paused to protect your conversation.');
    }
    if (pinned == null) {
      await _storage.write(key: pinName, value: peerEncoded);
    }

    final remoteKey = SimplePublicKey(_decode(peerEncoded), type: KeyPairType.x25519);
    final shared = await _x25519.sharedSecretKey(
      keyPair: keyPair,
      remotePublicKey: remoteKey,
    );
    final ids = [selfId, peerId]..sort();
    final derived = await _hkdf.deriveKey(
      secretKey: shared,
      nonce: utf8.encode('chatter-dm-v1:${ids[0]}:${ids[1]}'),
      info: utf8.encode('Chatter direct-message key v1'),
    );
    return MessageCrypto._(selfId, peerId, derived);
  }

  Future<Map<String, dynamic>> encryptMessage({
    required String messageId,
    required String text,
    required DateTime sentAt,
  }) async {
    final aad = utf8.encode('chatter-dm-v1:$_selfId:$_peerId:$messageId');
    final box = await _aes.encrypt(utf8.encode(text), secretKey: _key, aad: aad);
    return {
      'id': messageId,
      'from': _selfId,
      'to': _peerId,
      'sent_at': sentAt.toUtc().toIso8601String(),
      'v': 1,
      'nonce': _b64(box.nonce),
      'mac': _b64(box.mac.bytes),
      'ciphertext': _b64(box.cipherText),
    };
  }

  Future<String> decryptMessage(Map<String, dynamic> envelope) async {
    if (envelope['v'] != 1 || envelope['from'] != _peerId || envelope['to'] != _selfId) {
      throw const FormatException('Message recipient or protocol version is invalid.');
    }
    final id = envelope['id'] as String?;
    if (id == null || id.isEmpty) throw const FormatException('Message identifier is missing.');
    final aad = utf8.encode('chatter-dm-v1:$_peerId:$_selfId:$id');
    final plain = await _aes.decrypt(
      SecretBox(
        _decode(envelope['ciphertext'] as String),
        nonce: _decode(envelope['nonce'] as String),
        mac: Mac(_decode(envelope['mac'] as String)),
      ),
      secretKey: _key,
      aad: aad,
    );
    return utf8.decode(plain);
  }
}
