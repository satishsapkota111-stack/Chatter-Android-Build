import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'offline_delivery_service.dart';

GlobalKey<ScaffoldMessengerState>? chatterScaffoldMessengerKey;

@pragma('vm:entry-point')
Future<void> chatterFirebaseBackgroundHandler(RemoteMessage message) async {
  // Notification payloads are displayed by Android while the app is in the
  // background. Deliberately do not inspect or log message data here.
  await Firebase.initializeApp();
}

/// Android push lifecycle. The server sends generic notification text only;
/// this client never places message bodies or contact names in push payloads.
class PushNotificationService {
  PushNotificationService._();

  static final PushNotificationService instance = PushNotificationService._();

  StreamSubscription<RemoteMessage>? _foregroundSubscription;
  StreamSubscription<String>? _tokenSubscription;
  bool _initialized = false;

  bool get isAvailable => _initialized && Firebase.apps.isNotEmpty;

  Future<void> initialize() async {
    if (_initialized || Firebase.apps.isEmpty) return;
    FirebaseMessaging.onBackgroundMessage(chatterFirebaseBackgroundHandler);
    _foregroundSubscription ??= FirebaseMessaging.onMessage.listen((_) {
      chatterScaffoldMessengerKey?.currentState?.showSnackBar(
        const SnackBar(content: Text('You have a new message.')),
      );
    });
    _tokenSubscription ??= FirebaseMessaging.instance.onTokenRefresh.listen(
      (token) async {
        if (Supabase.instance.client.auth.currentUser == null) return;
        try {
          await _registerToken(token);
        } catch (_) {
          // Token refresh is retried on the next signed-in app start.
        }
      },
    );
    _initialized = true;
  }

  Future<void> registerForCurrentUser() async {
    if (!isAvailable || Supabase.instance.client.auth.currentUser == null) {
      return;
    }
    try {
      final settings = await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        provisional: false,
      );
      if (settings.authorizationStatus == AuthorizationStatus.denied) return;
      final token = await FirebaseMessaging.instance.getToken();
      if (token == null || token.isEmpty) return;
      await _registerToken(token);
    } catch (_) {
      // Push is optional; local chat remains usable if FCM is unavailable.
    }
  }

  Future<void> _registerToken(String token) async {
    await OfflineDeliveryService().registerPushToken(
      token: token,
      platform: 'android',
      deviceLabel: 'Mickey Chatbox Android',
    );
  }

  Future<void> unregisterForSignOut() async {
    if (!isAvailable || Supabase.instance.client.auth.currentUser == null) {
      return;
    }
    try {
      final token = await FirebaseMessaging.instance.getToken();
      if (token != null && token.isNotEmpty) {
        await OfflineDeliveryService().unregisterPushToken(token);
      }
    } catch (_) {
      // Sign-out must remain possible if token cleanup is offline.
    }
  }
}
