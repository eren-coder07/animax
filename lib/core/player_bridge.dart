import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'akwam_api.dart';
import 'app_data.dart';
import 'data_budget.dart';
import 'download_manager.dart';
import 'hh_api.dart';
import 'library_store.dart';

/// Separate player app («مشغّل أنيماكس», package `com.animax.player`).
///
/// Animax itself plays nothing on Android: every movie / episode / offline
/// file is handed to the player app, which carries all playback technology
/// (fast start, adaptive quality, skip intro, hot moments…). Animax refuses
/// to run until the player is installed, signed with the same key and at
/// least as new as the copy bundled inside Animax.
///
/// Hand-off: an explicit `com.animax.player.PLAY` intent with a JSON payload
/// `{v, route, args, store}` — `store` copies the user's settings, account
/// session and library so the player behaves exactly like Animax. The
/// player returns `{lib, budget}` when closed: watch progress / history are
/// merged back into Animax (newest wins) and mobile data is accounted.
/// Both sides verify the other's signature before trusting anything.
class PlayerBridge {
  PlayerBridge._();

  static const String playerPackage = 'com.animax.player';
  static const int protocol = 1;
  static const MethodChannel _ch = MethodChannel('animax/app');

  /// This build is the player app (`--dart-define=ANIMAX_PLAYER=true`).
  static const bool isPlayerApp = bool.fromEnvironment('ANIMAX_PLAYER');

  /// Playback goes through the separate player (Android main app only).
  static bool get required => !isPlayerApp && Platform.isAndroid;

  /// SharedPreferences keys copied into the player for one session.
  static bool isSharedKey(String k) =>
      k.startsWith('pref.') ||
      k == 'cloud.session' ||
      k.startsWith('lib.') ||
      k == 'dataBudget.state' ||
      k.startsWith('intro.');

  static Future<PlayerStatus> status() async {
    if (!required) return const PlayerStatus(installed: true, signatureOk: true, upToDate: true);
    try {
      final Map<dynamic, dynamic>? m =
          await _ch.invokeMethod<Map<dynamic, dynamic>>('playerStatus');
      if (m == null) return const PlayerStatus();
      return PlayerStatus(
        installed: m['installed'] == true,
        signatureOk: m['signatureOk'] == true,
        upToDate: m['upToDate'] == true,
        bundled: m['bundled'] == true,
      );
    } catch (_) {
      return const PlayerStatus();
    }
  }

  /// Opens the system installer with the player APK bundled in Animax.
  /// Returns `installer`, `permission` (Android sent the user to allow
  /// installs from Animax: call again when they come back), `missing`
  /// (this build carries no player) or `error`.
  static Future<String> install() async {
    try {
      return await _ch.invokeMethod<String>('installPlayer') ?? 'error';
    } catch (_) {
      return 'error';
    }
  }

  /// Plays [route] with [args] in the player app; merges what it returns.
  /// Throws [PlayerMissing] when the player is not usable.
  static Future<void> play(String route, Map<String, dynamic> args,
      {String grantUri = ''}) async {
    final PlayerStatus st = await status();
    if (!st.ready) throw PlayerMissing(st);
    final SharedPreferences sp = await SharedPreferences.getInstance();
    final Map<String, Object?> store = <String, Object?>{
      for (final String k in sp.getKeys())
        if (isSharedKey(k)) k: sp.get(k),
    };
    final String payload = jsonEncode(<String, dynamic>{
      'v': protocol,
      'route': route,
      'args': args,
      'store': store,
    });
    final String? result = await _ch.invokeMethod<String>(
        'launchPlayer', <String, dynamic>{'payload': payload, 'grantUri': grantUri});
    if (result == null || result.isEmpty) return;
    applyResult(jsonDecode(result) as Map<String, dynamic>);
  }

  /// Merges what the player sends back (public for tests).
  static void applyResult(Map<String, dynamic> r) {
    final Object? lib = r['lib'];
    if (lib is Map) LibraryStore.I.mergeJson(Map<String, dynamic>.from(lib));
    final Object? used = r['budgetAdded'];
    if (used is num) DataBudget.I.addUsage(used.toInt());
    final Object? dl = r['downloads'];
    if (dl is List) {
      for (final Object? d in dl) {
        if (d is Map) unawaited(DownloadManager.I.adoptHandoff(Map<String, dynamic>.from(d)));
      }
    }
  }

  /// Player side: mobile data already counted when the session started.
  static int sessionStartUsed = 0;

  /// Player side: installs Animax's settings / account / library for this
  /// session (keys Animax no longer has, e.g. after a sign-out, are removed).
  static Future<void> adoptStore(Map<String, dynamic> store) async {
    final SharedPreferences sp = await SharedPreferences.getInstance();
    for (final String k in sp.getKeys().toList()) {
      if (isSharedKey(k) && !store.containsKey(k)) await sp.remove(k);
    }
    for (final MapEntry<String, dynamic> e in store.entries) {
      if (!isSharedKey(e.key)) continue;
      Object? v = e.value;
      if (e.key == 'dataBudget.state' && v is String) {
        // Animax's traffic counter means nothing in this process: start a
        // fresh baseline so only the player's own traffic is added.
        try {
          final Map<String, dynamic> j = jsonDecode(v) as Map<String, dynamic>;
          j['last'] = -1;
          sessionStartUsed = (j['used'] as num?)?.toInt() ?? 0;
          v = jsonEncode(j);
        } catch (_) {}
      }
      if (v is bool) {
        await sp.setBool(e.key, v);
      } else if (v is int) {
        await sp.setInt(e.key, v);
      } else if (v is double) {
        await sp.setDouble(e.key, v);
      } else if (v is String) {
        await sp.setString(e.key, v);
      } else if (v is List) {
        await sp.setStringList(e.key, v.map((Object? x) => '$x').toList());
      }
    }
  }

  /// Player side: what goes back to Animax when the player closes.
  static Map<String, dynamic> buildResult() => <String, dynamic>{
        'lib': LibraryStore.I.exportJson(),
        'budgetAdded': DataBudget.I.usedBytes - sessionStartUsed,
        'downloads': DownloadManager.I.handedOff.map((DownloadItem d) => d.toJson()).toList(),
      };

  // ------------------------------------------------------------ args (de)serialisation

  /// Route arguments (as the in-app players take them) → JSON for the
  /// player app; null when they are not something a player understands.
  static Map<String, dynamic>? encode(String route, Object? args) {
    switch (route) {
      case '/akwam-player':
        if (args is ({AkwamItem item, AkwamEpisode? episode})) {
          return akwamArgs(args.item, args.episode);
        }
      case '/player':
        if (args is (Anime, Episode?, Duration)) return animeArgs(args.$1, args.$2, args.$3);
        if (args is (Anime, Episode?)) return animeArgs(args.$1, args.$2);
        if (args is Anime) return animeArgs(args, null);
      case '/hh-player':
        if (args is ({HhSeries series, int episode})) return hhArgs(args.series, args.episode);
      case '/offline':
        if (args is DownloadItem) return offlineArgs(args);
    }
    return null;
  }

  static Map<String, dynamic> akwamArgs(AkwamItem it, AkwamEpisode? ep) => <String, dynamic>{
        'path': it.path,
        'title': it.title,
        'poster': it.poster,
        'year': it.year,
        if (ep != null)
          'ep': <String, dynamic>{
            'id': ep.id,
            'number': ep.number,
            'label': ep.label,
            'path': ep.path,
          },
      };

  static ({AkwamItem item, AkwamEpisode? episode})? akwamFrom(Map<String, dynamic> a) {
    final AkwamItem? it = AkwamApi.itemFromPath((a['path'] ?? '').toString(),
        title: (a['title'] ?? '').toString(), poster: (a['poster'] ?? '').toString());
    if (it == null) return null;
    it.year = (a['year'] ?? '').toString();
    final Object? e = a['ep'];
    final AkwamEpisode? ep = e is Map
        ? AkwamEpisode(
            id: (e['id'] ?? '').toString(),
            number: (e['number'] as num?)?.toInt() ?? 0,
            label: (e['label'] ?? '').toString(),
            path: (e['path'] ?? '').toString(),
          )
        : null;
    return (item: it, episode: ep);
  }

  static Map<String, dynamic> animeArgs(Anime a, Episode? ep, [Duration? start]) => <String, dynamic>{
        'id': a.id,
        'title': a.title,
        'poster': a.poster,
        'slug': a.slug,
        'isMovie': a.isMovie,
        'isRemote': a.isRemote,
        'episodes': a.episodeCount,
        'type': a.type,
        if (ep != null)
          'ep': <String, dynamic>{
            'number': ep.number,
            'title': ep.title,
            'duration': ep.duration,
            'thumb': ep.thumb,
            'sub': ep.hasSub,
            'dub': ep.hasDub,
          },
        if (start != null) 'startMs': start.inMilliseconds,
      };

  static Object animeFrom(Map<String, dynamic> j) {
    final Anime a = Anime(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      poster: (j['poster'] ?? '').toString(),
      score: 0,
      year: '',
      genres: const <String>[],
      synopsis: '',
      slug: j['slug'] as String?,
      isMovie: j['isMovie'] == true,
      isRemote: j['isRemote'] != false,
      episodeCount: (j['episodes'] as num?)?.toInt() ?? 0,
      type: (j['type'] ?? 'TV').toString(),
    );
    final Object? e = j['ep'];
    final Episode? ep = e is Map
        ? Episode(
            (e['number'] as num?)?.toInt() ?? 1,
            (e['title'] ?? '').toString(),
            (e['duration'] ?? '').toString(),
            (e['thumb'] ?? '').toString(),
            hasSub: e['sub'] != false,
            hasDub: e['dub'] == true,
          )
        : null;
    final Object? s = j['startMs'];
    if (s is num) return (a, ep, Duration(milliseconds: s.toInt()));
    return (a, ep);
  }

  static Map<String, dynamic> hhArgs(HhSeries s, int ep) => <String, dynamic>{
        'id': s.id,
        'slug': s.slug,
        'title': s.title,
        'thumb': s.thumb,
        'ep': ep,
      };

  static ({HhSeries series, int episode}) hhFrom(Map<String, dynamic> j) => (
        series: HhSeries(
          id: (j['id'] as num?)?.toInt() ?? 0,
          slug: (j['slug'] ?? '').toString(),
          title: (j['title'] ?? '').toString(),
          thumb: (j['thumb'] ?? '').toString(),
        ),
        episode: (j['ep'] as num?)?.toInt() ?? 1,
      );

  static Map<String, dynamic> offlineArgs(DownloadItem it) => <String, dynamic>{
        'uri': it.resultUri,
        'mime': it.mime,
        'title': it.title,
        'subtitle': it.subtitle,
        'poster': it.poster,
      };

  static DownloadItem offlineFrom(Map<String, dynamic> j) {
    final DownloadItem it = DownloadItem(
      id: 'offline',
      kind: DownloadKind.video,
      title: (j['title'] ?? '').toString(),
      subtitle: (j['subtitle'] ?? '').toString(),
      poster: (j['poster'] ?? '').toString(),
      status: DownloadStatus.done,
      progress: 1,
    );
    it.resultUri = (j['uri'] ?? '').toString();
    it.mime = (j['mime'] ?? 'video/mp4').toString();
    return it;
  }
}

class PlayerStatus {
  const PlayerStatus({
    this.installed = false,
    this.signatureOk = false,
    this.upToDate = false,
    this.bundled = false,
  });
  final bool installed;

  /// Signed with the same key as Animax (not a look-alike app).
  final bool signatureOk;

  /// At least as new as the player bundled inside this Animax build.
  final bool upToDate;

  /// This Animax build carries the player APK (one-tap install).
  final bool bundled;

  bool get ready => installed && signatureOk && upToDate;
}

class PlayerMissing implements Exception {
  PlayerMissing(this.status);
  final PlayerStatus status;
}
