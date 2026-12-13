// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'auth_gate.dart';
import 'chatter_shell.dart';
import 'local_vault.dart';
import 'push_notification_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (AuthGate.isConfigured) {
    await Supabase.initialize(
      url: AuthGate.supabaseUrl,
      publishableKey: AuthGate.supabaseAnonKey,
    );
    Supabase.instance.client.auth.onAuthStateChange.listen((state) {
      if (state.event == AuthChangeEvent.passwordRecovery) {
        chatterPasswordRecoveryPending = true;
      } else if (state.event == AuthChangeEvent.signedOut) {
        chatterPasswordRecoveryPending = false;
      }
    }, onError: (Object error, StackTrace stackTrace) {
      debugPrint('Authentication event stream error: $error');
    });
  }
  try {
    await Firebase.initializeApp();
    await PushNotificationService.instance.initialize();
  } catch (_) {
    // Firebase remains optional until the private Android app config is added.
  }
  runApp(const ChatterApp());
}

class ChatterApp extends StatefulWidget {
  const ChatterApp({super.key, this.store});

  final ChatStore? store;

  @override
  State<ChatterApp> createState() => _ChatterAppState();
}

class _ChatterAppState extends State<ChatterApp> {
  late final GlobalKey<ScaffoldMessengerState> _messengerKey;
  static const _settingsStorage = FlutterSecureStorage();
  ThemeMode _themeMode = ThemeMode.system;

  static const _navy = Color(0xFF101B3D);
  static const _deepNavy = Color(0xFF08132D);
  static const _teal = Color(0xFF12CFC4);
  static const _blue = Color(0xFF168BFF);
  static const _lightCanvas = Color(0xFFF3F7FF);
  static const _border = Color(0xFFDCE7F4);

  @override
  void initState() {
    super.initState();
    _messengerKey = GlobalKey<ScaffoldMessengerState>();
    chatterScaffoldMessengerKey = _messengerKey;
    _loadThemeMode();
  }

  Future<void> _loadThemeMode() async {
    try {
      final saved = await _settingsStorage.read(key: 'mickey_chatbox_theme_mode');
      if (!mounted || saved == null) return;
      setState(() => _themeMode = switch (saved) { 'light' => ThemeMode.light, 'dark' => ThemeMode.dark, _ => ThemeMode.system });
    } catch (_) {
      // Keep the system theme if secure preferences are unavailable.
    }
  }

  Future<void> _setThemeMode(ThemeMode mode) async {
    setState(() => _themeMode = mode);
    try {
      await _settingsStorage.write(key: 'mickey_chatbox_theme_mode', value: switch (mode) { ThemeMode.light => 'light', ThemeMode.dark => 'dark', _ => 'system' });
    } catch (_) {
      if (mounted) _messengerKey.currentState?.showSnackBar(const SnackBar(content: Text('Theme changed for this session, but could not be saved.')));
    }
  }

  @override
  void dispose() {
    if (identical(chatterScaffoldMessengerKey, _messengerKey)) {
      chatterScaffoldMessengerKey = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lightScheme = ColorScheme.fromSeed(
      seedColor: _teal,
      primary: _teal,
      secondary: _blue,
      tertiary: const Color(0xFFFF986B),
      brightness: Brightness.light,
    );
    final darkScheme = ColorScheme.fromSeed(
      seedColor: _teal,
      primary: _teal,
      secondary: const Color(0xFF62B7FF),
      tertiary: const Color(0xFFFFA77D),
      brightness: Brightness.dark,
    );
    return MaterialApp(
      title: 'Mickey Chatbox',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: _messengerKey,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: lightScheme,
        scaffoldBackgroundColor: _lightCanvas,
        cardTheme: CardThemeData(color: Colors.white, elevation: 0.5, margin: const EdgeInsets.all(8), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: const BorderSide(color: _border))),
        floatingActionButtonTheme: const FloatingActionButtonThemeData(backgroundColor: _teal, foregroundColor: _deepNavy),
        snackBarTheme: SnackBarThemeData(behavior: SnackBarBehavior.floating, backgroundColor: _navy, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
        appBarTheme: const AppBarTheme(
          backgroundColor: _lightCanvas,
          foregroundColor: _navy,
          surfaceTintColor: Colors.transparent,
          centerTitle: false,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: _border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: _border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: _teal, width: 1.7),
          ),
        ),
      ),
      themeMode: _themeMode,
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: darkScheme,
        scaffoldBackgroundColor: _deepNavy,
        appBarTheme: const AppBarTheme(
          backgroundColor: _deepNavy,
          foregroundColor: Color(0xFFF3F7FF),
          surfaceTintColor: Colors.transparent,
        ),
        cardTheme: CardThemeData(
          color: const Color(0xFF142448),
          elevation: 0.5,
          margin: const EdgeInsets.all(8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: Color(0xFF263A60)),
          ),
        ),
      ),
      home: widget.store == null ? const AuthGate() : ChatterShell(store: widget.store!, themeMode: _themeMode, onThemeModeChanged: _setThemeMode),
    );
  }
}
