import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'cloud.dart';

/// Playback state the host publishes (`parties/{code}/state`).
class PartyState {
  const PartyState({
    required this.playing,
    required this.pos,
    required this.at,
    required this.seq,
  });
  final bool playing;
  final double pos; // seconds, real movie time
  final int at; // server ms when [pos] was true
  final int seq;

  static PartyState? fromJson(Object? j) {
    if (j is! Map) return null;
    return PartyState(
      playing: j['playing'] == true,
      pos: (j['pos'] as num?)?.toDouble() ?? 0,
      at: (j['at'] as num?)?.toInt() ?? 0,
      seq: (j['seq'] as num?)?.toInt() ?? 0,
    );
  }

  /// Where the host is "now" (server clock [nowServerMs]).
  double expectedAt(int nowServerMs) =>
      playing ? pos + math.max(0, nowServerMs - at) / 1000 : pos;
}

/// A floating emoji someone sent.
class PartyReaction {
  const PartyReaction(this.id, this.emoji, this.name, this.receivedAt);
  final String id;
  final String emoji;
  final String name;
  final DateTime receivedAt;
}

/// «شاهد مع أصدقائك»: synced playback over Firebase live streams.
///
/// The host's player publishes `{playing, pos, at(server time), seq}` on
/// every play / pause / seek and as a 10 s heartbeat. Guests receive it as a
/// live event (~0.3 s), convert with their measured server-clock offset and
/// seek / play / pause to stay within ~1.5 s of the host. Members and emoji
/// reactions ride on the same stream.
class WatchParty extends ChangeNotifier {
  WatchParty._(this.code, this.isHost);

  /// The party the open player is part of (null = watching alone).
  static WatchParty? current;

  final String code;
  final bool isHost;
  String title = '';
  String poster = '';
  String itemPath = '';
  int episode = 0;
  String hostName = '';
  final Map<String, String> members = <String, String>{};
  final List<PartyReaction> reactions = <PartyReaction>[];
  PartyState? state;
  bool ended = false;

  /// server time − local time (ms).
  int clockOffsetMs = 0;
  StreamSubscription<DbEvent>? _sub;
  int _seq = 0;
  final Set<String> _seenReactions = <String>{};

  static const String _alphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  static const List<String> emojis = <String>['😂', '❤️', '😮', '🔥', '👏', '😭'];

  static String newCode([math.Random? rnd]) {
    final math.Random r = rnd ?? math.Random.secure();
    return List<String>.generate(6, (_) => _alphabet[r.nextInt(_alphabet.length)]).join();
  }

  /// Normalises what people type ("abc-123 " → "ABC123").
  static String cleanCode(String raw) =>
      raw.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  int get nowServer => DateTime.now().millisecondsSinceEpoch + clockOffsetMs;
  double get expectedPos => state?.expectedAt(nowServer) ?? 0;

  static String get _uid => CloudAuth.I.user?.uid ?? '';
  static String get _name {
    final String n = CloudAuth.I.user?.name ?? '';
    return n.isEmpty ? 'مستخدم' : n;
  }

  /// Host: opens a new party for a title.
  static Future<WatchParty> create({
    required String title,
    required String poster,
    required String itemPath,
    required int episode,
    required double pos,
    required bool playing,
  }) async {
    if (_uid.isEmpty) throw CloudException('سجّل الدخول أولًا.', code: 'login');
    final WatchParty p = WatchParty._(newCode(), true)
      ..title = title
      ..poster = poster
      ..itemPath = itemPath
      ..episode = episode
      ..hostName = _name;
    await CloudDb.I.put('parties/${p.code}', <String, dynamic>{
      'host': _uid,
      'hostName': _name,
      'title': title,
      'poster': poster,
      'item': itemPath,
      'ep': episode,
      'created': serverTime,
      'members': <String, dynamic>{
        _uid: <String, dynamic>{'name': _name, 'at': serverTime}
      },
      'state': <String, dynamic>{'playing': playing, 'pos': pos, 'at': serverTime, 'seq': 0},
    });
    await p._calibrate();
    p._listen();
    current = p;
    return p;
  }

  /// Guest: joins by code. Throws [CloudException] when it does not exist.
  static Future<WatchParty> join(String rawCode) async {
    if (_uid.isEmpty) throw CloudException('سجّل الدخول أولًا.', code: 'login');
    final String code = cleanCode(rawCode);
    if (code.length != 6) throw CloudException('الكود يتكون من 6 أحرف وأرقام.');
    final Object? v = await CloudDb.I.get('parties/$code');
    if (v is! Map) throw CloudException('لا توجد جلسة بهذا الكود — تأكد منه.');
    final WatchParty p = WatchParty._(code, false).._apply(v);
    await CloudDb.I.put('parties/$code/members/$_uid',
        <String, dynamic>{'name': _name, 'at': serverTime});
    await p._calibrate();
    p._listen();
    current = p;
    return p;
  }

  /// Measures the server-clock offset (write a server timestamp, read it
  /// back; midpoint of the round trip).
  Future<void> _calibrate() async {
    try {
      final int t0 = DateTime.now().millisecondsSinceEpoch;
      await CloudDb.I.put('parties/$code/members/$_uid/ping', serverTime);
      final Object? s = await CloudDb.I.get('parties/$code/members/$_uid/ping');
      final int t1 = DateTime.now().millisecondsSinceEpoch;
      if (s is num) clockOffsetMs = s.toInt() - (t0 + t1) ~/ 2;
    } catch (_) {}
  }

  void _apply(Map<dynamic, dynamic> v) {
    title = (v['title'] ?? title).toString();
    poster = (v['poster'] ?? poster).toString();
    itemPath = (v['item'] ?? itemPath).toString();
    episode = (v['ep'] as num?)?.toInt() ?? episode;
    hostName = (v['hostName'] ?? hostName).toString();
    final Object? m = v['members'];
    if (m is Map) {
      members.clear();
      m.forEach((dynamic k, dynamic x) {
        members[k.toString()] = x is Map ? (x['name'] ?? '').toString() : '';
      });
    }
    state = PartyState.fromJson(v['state']) ?? state;
    final Object? r = v['reactions'];
    if (r is Map) {
      r.forEach((dynamic id, dynamic x) => _addReaction(id.toString(), x, initial: true));
    }
  }

  void _addReaction(String id, Object? x, {bool initial = false}) {
    if (x is! Map || !_seenReactions.add(id)) return;
    if (initial) return; // only live reactions float
    reactions.add(PartyReaction(id, (x['e'] ?? '').toString(), (x['name'] ?? '').toString(), DateTime.now()));
    if (reactions.length > 20) reactions.removeAt(0);
  }

  void _listen() {
    _sub = CloudDb.I.listen('parties/$code').listen((DbEvent e) {
      final List<String> seg = e.path.split('/').where((String s) => s.isNotEmpty).toList();
      if (seg.isEmpty) {
        if (e.data == null) {
          ended = true; // the host closed the party
        } else if (e.data is Map) {
          _apply(e.data! as Map<dynamic, dynamic>);
        }
      } else if (seg.first == 'state') {
        if (seg.length == 1) {
          state = PartyState.fromJson(e.data) ?? state;
        } else {
          // Partial state update: re-read it whole.
          unawaited(CloudDb.I.get('parties/$code/state').then((Object? s) {
            state = PartyState.fromJson(s) ?? state;
            notifyListeners();
          }, onError: (Object _) {}));
        }
      } else if (seg.first == 'members') {
        if (seg.length >= 2) {
          if (e.data == null && seg.length == 2) {
            members.remove(seg[1]);
          } else if (seg.length == 2 && e.data is Map) {
            members[seg[1]] = ((e.data! as Map<dynamic, dynamic>)['name'] ?? '').toString();
          }
        } else if (e.data is Map) {
          members.clear();
          (e.data! as Map<dynamic, dynamic>).forEach((dynamic k, dynamic x) {
            members[k.toString()] = x is Map ? (x['name'] ?? '').toString() : '';
          });
        }
      } else if (seg.first == 'reactions') {
        if (seg.length == 2) {
          _addReaction(seg[1], e.data);
        } else if (e.data is Map) {
          (e.data! as Map<dynamic, dynamic>)
              .forEach((dynamic id, dynamic x) => _addReaction(id.toString(), x));
        }
      }
      notifyListeners();
    });
  }

  /// Host: publishes the current playback state.
  Future<void> publish({required bool playing, required double pos}) async {
    if (!isHost || ended) return;
    _seq++;
    state = PartyState(playing: playing, pos: pos, at: nowServer, seq: _seq);
    try {
      await CloudDb.I.put('parties/$code/state', <String, dynamic>{
        'playing': playing,
        'pos': pos,
        'at': serverTime,
        'seq': _seq,
      });
    } catch (_) {}
  }

  Future<void> react(String emoji) async {
    try {
      await CloudDb.I.push('parties/$code/reactions', <String, dynamic>{
        'uid': _uid,
        'name': _name,
        'e': emoji,
        'at': serverTime,
      });
    } catch (_) {}
  }

  /// Leaves (the host closes the party for everyone).
  Future<void> leave() async {
    await _sub?.cancel();
    _sub = null;
    if (identical(current, this)) current = null;
    try {
      if (isHost) {
        await CloudDb.I.delete('parties/$code');
      } else {
        await CloudDb.I.delete('parties/$code/members/$_uid');
      }
    } catch (_) {}
  }

  /// Guest decision (pure, unit-tested): what to do to follow the host.
  /// Returns the target position when a seek is needed, else null.
  static double? correction(double myPos, double hostPos, {double tolerance = 1.5}) =>
      (myPos - hostPos).abs() > tolerance ? hostPos : null;
}
