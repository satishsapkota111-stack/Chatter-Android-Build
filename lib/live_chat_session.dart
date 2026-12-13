import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'message_crypto.dart';
import 'offline_delivery_service.dart';

/// Realtime provides immediate delivery; encrypted envelopes are also queued
/// server-side so recipients can retrieve them when they reconnect.
class LiveChatSession {
  LiveChatSession._(this._channel, this._crypto, this._peerId);

  final RealtimeChannel _channel;
  final MessageCrypto _crypto;
  final String _peerId;
  final OfflineDeliveryService _offline = OfflineDeliveryService();
  bool _closed = false;

  static String newMessageId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  static String topicFor(String firstUserId, String secondUserId) {
    final ids = [firstUserId, secondUserId]..sort();
    return 'dm:${ids[0]}:${ids[1]}';
  }

  static Future<LiveChatSession> connect({
    required String peerId,
    required Future<void> Function(Map<String, dynamic>) onMessage,
    required void Function(Map<String, dynamic>) onSignal,
    required void Function(String) onStatus,
  }) async {
    final client = Supabase.instance.client;
    final selfId = client.auth.currentUser?.id;
    if (selfId == null) throw StateError('Sign in before opening a live chat.');
    if (peerId == selfId) throw ArgumentError('A chat cannot target your own account.');

    final crypto = await MessageCrypto.open(client: client, peerId: peerId);
    final channel = client.channel(
      topicFor(selfId, peerId),
      opts: const RealtimeChannelConfig(private: true),
    );
    channel.onBroadcast(event: 'dm_message', callback: (payload) {
      final raw = payload['payload'] is Map ? payload['payload'] : payload;
      if (raw is! Map) return;
      final message = Map<String, dynamic>.from(raw);
      if (message['to'] != selfId || message['from'] != peerId) return;
      unawaited(() async {
        try {
          message['text'] = await crypto.decryptMessage(message);
          await onMessage(message);
          final envelopeId = message['_offline_envelope_id'];
          if (envelopeId is String && envelopeId.isNotEmpty) {
            await OfflineDeliveryService().acknowledge(envelopeId);
          }
        } catch (error) {
          onStatus('Encrypted message could not be opened or saved: $error');
        }
      }());
    }).onBroadcast(event: 'rtc_signal', callback: (payload) {
      final raw = payload['payload'] is Map ? payload['payload'] : payload;
      if (raw is! Map) return;
      final signal = Map<String, dynamic>.from(raw);
      if (signal['to'] != selfId || signal['from'] != peerId) return;
      onSignal(signal);
    }).subscribe((status, error) {
      onStatus(error == null ? status.name : '${status.name}: $error');
    });
    final session = LiveChatSession._(channel, crypto, peerId);
    unawaited(session.syncPending(onMessage: onMessage, onStatus: onStatus));
    return session;
  }

  Future<void> send({
    required String peerId,
    required String messageId,
    required String text,
    required DateTime sentAt,
  }) async {
    if (_closed) throw StateError('This live chat is closed.');
    final selfId = Supabase.instance.client.auth.currentUser?.id;
    if (selfId == null) throw StateError('Your session has expired. Sign in again.');
    if (peerId != _peerId) {
      throw StateError('The selected contact does not match this encrypted session.');
    }
    final encrypted = await _crypto.encryptMessage(
      messageId: messageId,
      text: text,
      sentAt: sentAt,
    );
    // Persist the encrypted envelope before attempting live delivery. This is
    // the durable path when the recipient is offline or Realtime disconnects.
    final envelopeId = await _offline.enqueue(
      recipientId: peerId,
      clientMessageId: messageId,
      ciphertext: jsonEncode(encrypted),
      nonce: encrypted['nonce'] as String,
      protocolVersion: 1,
    );
    try {
      await _channel.sendBroadcastMessage(
        event: 'dm_message',
        payload: {...encrypted, '_offline_envelope_id': envelopeId},
      );
    } catch (_) {
      // The queued ciphertext remains available for the recipient's next sync.
    }
  }

  Future<void> syncPending({
    required Future<void> Function(Map<String, dynamic>) onMessage,
    required void Function(String) onStatus,
  }) async {
    try {
      await _offline.deliverPending(
        decryptAndPersistLocally: (envelope) async {
          final encoded = envelope['ciphertext'];
          if (encoded is! String) throw const FormatException('Encrypted envelope is missing.');
          final message = Map<String, dynamic>.from(jsonDecode(encoded) as Map);
          message['_offline_envelope_id'] = envelope['id'];
          message['text'] = await _crypto.decryptMessage(message);
          await onMessage(message);
        },
      );
    } catch (error) {
      onStatus('Offline message sync will retry: $error');
    }
  }

  Future<void> sendSignal({
    required String peerId,
    required Map<String, dynamic> signal,
  }) async {
    if (_closed) throw StateError('This live chat is closed.');
    final selfId = Supabase.instance.client.auth.currentUser?.id;
    if (selfId == null) throw StateError('Your session has expired. Sign in again.');
    await _channel.sendBroadcastMessage(
      event: 'rtc_signal',
      payload: {'from': selfId, 'to': peerId, 'signal': signal},
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _channel.unsubscribe();
  }
}
