import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/app_prefs.dart';
import 'core/app_theme.dart';
import 'core/cloud.dart';
import 'core/data_budget.dart';
import 'core/download_manager.dart';
import 'core/library_store.dart';
import 'core/net_quality.dart';
import 'core/player_bridge.dart';
import 'screens/akwam_player_screen.dart';
import 'screens/hh_player_screen.dart';
import 'screens/offline_player_screen.dart';
import 'screens/player_screen.dart';
import 'widgets/animax_logo.dart';
import 'widgets/mb_ui.dart' show kFont, GradientButton;

/// «مشغّل أنيماكس» — the separate player app Animax requires.
///
/// Built from this entry point with
/// `--flavor player --dart-define=ANIMAX_PLAYER=true`. Animax starts it with
/// an explicit PLAY intent carrying `{v, route, args, store}`; the player
/// adopts the user's settings / session / library, plays, and hands watch
/// progress, mobile-data use and requested downloads back when closed.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache.maximumSizeBytes = 96 << 20;
  // Downloads belong to Animax: queue them there when the player closes.
  DownloadManager.I.handOff = true;

  PlayRequest? req;
  try {
    final Map<String, dynamic>? m = await const MethodChannel('animax/app')
        .invokeMapMethod<String, dynamic>('getLaunchPayload');
    if (m != null) req = await PlayRequest.adopt(m);
  } catch (_) {}

  await AppPrefs.I.load();
  await LibraryStore.I.load();
  try {
    await CloudAuth.I.restore().timeout(const Duration(seconds: 6));
  } catch (_) {}
  NetQuality.check();
  unawaited(DataBudget.I.start());
  runApp(PlayerApp(request: req));
}

/// One playback request from Animax, already decoded to the players'
/// route arguments.
class PlayRequest {
  const PlayRequest(this.route, this.args);
  final String route;
  final Object args;

  static Future<PlayRequest?> adopt(Map<String, dynamic> launch) async {
    final Object? raw = jsonDecode((launch['payload'] ?? '').toString());
    if (raw is! Map) return null;
    final Map<String, dynamic> p = Map<String, dynamic>.from(raw);
    if ((p['v'] as num?)?.toInt() != PlayerBridge.protocol) return null;
    final Object? store = p['store'];
    if (store is Map) await PlayerBridge.adoptStore(Map<String, dynamic>.from(store));
    final Map<String, dynamic> a = Map<String, dynamic>.from((p['args'] as Map?) ?? const <String, dynamic>{});
    final String granted = (launch['grantedUri'] ?? '').toString();
    if (granted.isNotEmpty) a['uri'] = granted;
    return decode((p['route'] ?? '').toString(), a);
  }

  /// Public for tests.
  static PlayRequest? decode(String route, Map<String, dynamic> a) {
    switch (route) {
      case '/akwam-player':
        final Object? r = PlayerBridge.akwamFrom(a);
        return r == null ? null : PlayRequest(route, r);
      case '/player':
        return PlayRequest(route, PlayerBridge.animeFrom(a));
      case '/hh-player':
        return PlayRequest(route, PlayerBridge.hhFrom(a));
      case '/offline':
        return PlayRequest(route, PlayerBridge.offlineFrom(a));
    }
    return null;
  }
}

class PlayerApp extends StatelessWidget {
  const PlayerApp({super.key, this.request});
  final PlayRequest? request;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppPrefs.I,
        builder: (BuildContext context, _) => MaterialApp(
          title: 'مشغّل أنيماكس',
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          supportedLocales: const <Locale>[Locale('ar'), Locale('en')],
          localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.dark(),
          home: request == null ? const _AboutPlayer() : _Host(request!),
        ),
      );
}

/// Opens the requested player; when it closes, returns the session's
/// results to Animax and finishes.
class _Host extends StatefulWidget {
  const _Host(this.req);
  final PlayRequest req;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  Widget _screen() {
    switch (widget.req.route) {
      case '/akwam-player':
        return const AkwamPlayerScreen();
      case '/hh-player':
        return const HhPlayerScreen();
      case '/offline':
        return OfflinePlayerScreen(item: widget.req.args as DownloadItem);
      default:
        return const PlayerScreen();
    }
  }

  Future<void> _run() async {
    await Navigator.of(context).push(PageRouteBuilder<void>(
      settings: RouteSettings(name: widget.req.route, arguments: widget.req.args),
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) =>
          Directionality(textDirection: TextDirection.ltr, child: _screen()),
    ));
    // Let the player's dispose() save the final watch position first.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    await DataBudget.I.sample();
    try {
      await const MethodChannel('animax/app').invokeMethod<bool>(
          'finishWithResult', <String, dynamic>{'result': jsonEncode(PlayerBridge.buildResult())});
    } catch (_) {
      await SystemNavigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) => const ColoredBox(color: Colors.black);
}

/// Opened from the launcher: explains what the player is for.
class _AboutPlayer extends StatelessWidget {
  const _AboutPlayer();

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: AppColors.bg,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(26),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const Center(child: AnimaxLogo(size: 74)),
                const SizedBox(height: 22),
                const Text('مشغّل أنيماكس',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontFamily: kFont, fontSize: 22, fontWeight: FontWeight.w800, color: Colors.white)),
                const SizedBox(height: 12),
                const Text(
                    'هذا المشغّل يعمل مع تطبيق أنيماكس: افتح أنيماكس واختر فيلمًا أو حلقة، وستُعرض هنا تلقائيًا بكل تقنيات التشغيل.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontFamily: kFont, fontSize: 14.5, height: 1.7, color: AppColors.sub)),
                const SizedBox(height: 26),
                GradientButton(
                  label: 'فتح أنيماكس',
                  icon: Icons.open_in_new_rounded,
                  height: 52,
                  expand: true,
                  onTap: () async {
                    final bool ok = await const MethodChannel('animax/app')
                            .invokeMethod<bool>('openMainApp') ??
                        false;
                    if (!ok && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                          content: Text('ثبّت تطبيق أنيماكس أولًا.')));
                    }
                  },
                ),
              ],
            ),
          ),
        ),
      );
}
