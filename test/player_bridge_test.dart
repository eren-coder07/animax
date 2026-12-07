import 'dart:convert';

import 'package:animax/core/akwam_api.dart';
import 'package:animax/core/app_data.dart';
import 'package:animax/core/data_budget.dart';
import 'package:animax/core/download_manager.dart';
import 'package:animax/core/hh_api.dart';
import 'package:animax/core/player_bridge.dart';
import 'package:animax/main_player.dart' show PlayRequest;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// JSON round trip, as across the PLAY intent.
Map<String, dynamic> wire(Map<String, dynamic> m) =>
    jsonDecode(jsonEncode(m)) as Map<String, dynamic>;

void main() {
  test('akwam args survive the hand-off', () {
    final AkwamItem it = AkwamApi.itemFromPath('/series/4123/attack-on-titan',
        title: 'هجوم العمالقة', poster: 'https://x/p.jpg')!
      ..year = '2013';
    const AkwamEpisode ep = AkwamEpisode(id: '9001', number: 3, label: 'الحلقة 3', path: '/episode/9001/x');
    final Map<String, dynamic>? a =
        PlayerBridge.encode('/akwam-player', (item: it, episode: ep));
    final PlayRequest r = PlayRequest.decode('/akwam-player', wire(a!))!;
    final ({AkwamItem item, AkwamEpisode? episode}) back =
        r.args as ({AkwamItem item, AkwamEpisode? episode});
    expect(back.item.path, it.path);
    expect(back.item.id, '4123');
    expect(back.item.title, 'هجوم العمالقة');
    expect(back.item.poster, 'https://x/p.jpg');
    expect(back.item.year, '2013');
    expect(back.item.kind, it.kind);
    expect(back.episode?.id, '9001');
    expect(back.episode?.number, 3);
    expect(back.episode?.path, '/episode/9001/x');
  });

  test('movie without episode', () {
    final AkwamItem it = AkwamApi.itemFromPath('/movie/11687/insidious')!;
    final Map<String, dynamic>? a =
        PlayerBridge.encode('/akwam-player', (item: it, episode: null));
    final Object args = PlayRequest.decode('/akwam-player', wire(a!))!.args;
    expect((args as ({AkwamItem item, AkwamEpisode? episode})).episode, isNull);
  });

  test('anime args: (anime, episode) and (anime, episode, start)', () {
    final Anime an = Anime(
      id: '42', title: 'One Piece', poster: 'p', score: 9, year: '1999',
      genres: const <String>['Action'], synopsis: 's', slug: 'one-piece',
      episodeCount: 1100, type: 'TV',
    );
    const Episode ep = Episode(7, 'Ep 7', '24m', 't', hasDub: true);
    final Object two = PlayRequest.decode(
        '/player', wire(PlayerBridge.encode('/player', (an, ep))!))!.args;
    expect(two, isA<(Anime, Episode?)>());
    final (Anime a2, Episode? e2) = two as (Anime, Episode?);
    expect(a2.id, '42');
    expect(a2.slug, 'one-piece');
    expect(a2.episodeCount, 1100);
    expect(e2?.number, 7);
    expect(e2?.hasDub, true);

    final Object three = PlayRequest.decode('/player',
        wire(PlayerBridge.encode('/player', (an, ep, const Duration(seconds: 95)))!))!.args;
    expect(three, isA<(Anime, Episode?, Duration)>());
    expect((three as (Anime, Episode?, Duration)).$3, const Duration(seconds: 95));
  });

  test('hh + offline args', () {
    const HhSeries s = HhSeries(id: 5, slug: 'abc', title: 'T', thumb: 'th');
    final Object h = PlayRequest.decode(
        '/hh-player', wire(PlayerBridge.encode('/hh-player', (series: s, episode: 2))!))!.args;
    final ({HhSeries series, int episode}) hb = h as ({HhSeries series, int episode});
    expect(hb.series.slug, 'abc');
    expect(hb.episode, 2);

    final DownloadItem it = DownloadItem(
        id: 'd1', kind: DownloadKind.video, title: 'Film', subtitle: '720p',
        status: DownloadStatus.done)
      ..resultUri = 'content://media/external/downloads/77'
      ..mime = 'video/mp4';
    final Map<String, dynamic> a = wire(PlayerBridge.encode('/offline', it)!);
    expect(a['uri'], 'content://media/external/downloads/77');
    final DownloadItem back = PlayRequest.decode('/offline', a)!.args as DownloadItem;
    expect(back.resultUri, it.resultUri);
    expect(back.title, 'Film');
  });

  test('unknown routes / bad args are refused', () {
    expect(PlayerBridge.encode('/akwam-player', 'nope'), isNull);
    expect(PlayRequest.decode('/evil', <String, dynamic>{}), isNull);
    expect(PlayRequest.decode('/akwam-player', <String, dynamic>{'path': '/nope'}), isNull);
  });

  test('player adopts Animax settings, account and library; drops stale keys', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'pref.amoled': false,
      'cloud.session': 'old',
      'player.own': 'keep',
    });
    await PlayerBridge.adoptStore(<String, dynamic>{
      'pref.amoled': true,
      'pref.skipIntroSeconds': 90,
      'pref.readerScrollSpeed': 1.5,
      'lib.progress': '{"a":1}',
      'dataBudget.state': jsonEncode(<String, dynamic>{'month': '2026-12', 'used': 5000, 'last': 123456}),
      'secret.other': 'ignored',
    });
    final SharedPreferences sp = await SharedPreferences.getInstance();
    expect(sp.getBool('pref.amoled'), true);
    expect(sp.getInt('pref.skipIntroSeconds'), 90);
    expect(sp.getDouble('pref.readerScrollSpeed'), 1.5);
    expect(sp.getString('lib.progress'), '{"a":1}');
    expect(sp.containsKey('cloud.session'), false, reason: 'signed out in Animax');
    expect(sp.getString('player.own'), 'keep');
    expect(sp.containsKey('secret.other'), false);
    final Map<String, dynamic> b = jsonDecode(sp.getString('dataBudget.state')!) as Map<String, dynamic>;
    expect(b['last'], -1, reason: "Animax's traffic counter is not the player's");
    expect(PlayerBridge.sessionStartUsed, 5000);
  });

  test('downloads asked for in the player are handed back to Animax', () async {
    final DownloadManager dm = DownloadManager.I..debugSeed(<DownloadItem>[]);
    dm.handOff = true;
    await dm.addVideo(title: 'A', url: 'https://cdn/x.mp4', headers: <String, String>{'Referer': 'r'});
    await dm.addVideo(title: 'A', url: 'https://cdn/x.mp4');
    await dm.addResolvable(source: 'akwam', ref: <String, String>{'path': '/episode/2/x'}, title: 'B');
    expect(dm.items, isEmpty, reason: 'nothing downloads inside the player');
    final List<dynamic> out = wire(<String, dynamic>{
      'd': dm.handedOff.map((DownloadItem d) => d.toJson()).toList()
    })['d'] as List<dynamic>;
    expect(out.length, 2);
    final DownloadItem a = DownloadItem.fromJson(Map<String, dynamic>.from(out[0] as Map));
    expect(a.url, 'https://cdn/x.mp4');
    expect(a.headers['Referer'], 'r');
    final DownloadItem b = DownloadItem.fromJson(Map<String, dynamic>.from(out[1] as Map));
    expect(b.source, 'akwam');
    expect(b.ref['path'], '/episode/2/x');
    dm.handOff = false;
    dm.handedOff.clear();
  });

  test('mobile data the player used is added to the monthly budget', () {
    final int before = DataBudget.I.usedBytes;
    DataBudget.I.addUsage(1 << 20);
    DataBudget.I.addUsage(-5);
    expect(DataBudget.I.usedBytes, before + (1 << 20));
  });

  test('status: ready only when installed, genuine and up to date', () {
    expect(const PlayerStatus(installed: true, signatureOk: true, upToDate: true).ready, true);
    expect(const PlayerStatus(installed: true, signatureOk: false, upToDate: true).ready, false);
    expect(const PlayerStatus(installed: true, signatureOk: true, upToDate: false).ready, false);
    expect(const PlayerStatus().ready, false);
  });
}
