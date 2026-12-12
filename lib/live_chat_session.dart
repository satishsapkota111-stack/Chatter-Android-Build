import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'message_crypto.dart';

/// Ephemeral live transport. Supabase Realtime relays events but this service
/// never writes message bodies to a database table.
class LiveChatSession {
  LiveChatSession._(this._channel, this._crypto, this._peerId);

  final RealtimeChannel _channel;
  final MessageCrypto _crypto;
  final String _peerId;
  bool _closed = false;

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
        } catch (error) {
          onStatus('Encrypted message could not be opened: $error');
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
    return LiveChatSession._(channel, crypto, peerId);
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
    await _channel.sendBroadcastMessage(
      event: 'dm_message',
      payload: encrypted,
    );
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
