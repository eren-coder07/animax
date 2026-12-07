import 'package:flutter/material.dart';

import '../core/app_theme.dart';
import '../core/player_bridge.dart';
import '../widgets/animax_logo.dart';
import '../widgets/mb_ui.dart' show kFont, GradientButton;

/// Blocks Animax until «مشغّل أنيماكس» is installed (and genuine, and up to
/// date). Re-checks automatically when the user comes back from the
/// installer.
class RequirePlayerScreen extends StatefulWidget {
  const RequirePlayerScreen({super.key, this.next = '/shell', this.popWhenReady = false});

  /// Route to continue with once the player is ready.
  final String next;

  /// Opened over a screen (player removed later): just pop when ready.
  final bool popWhenReady;

  @override
  State<RequirePlayerScreen> createState() => _RequirePlayerScreenState();
}

class _RequirePlayerScreenState extends State<RequirePlayerScreen>
    with WidgetsBindingObserver {
  PlayerStatus _st = const PlayerStatus();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Android sent the user to "allow installs from Animax": continue the
  /// install automatically when they come back.
  bool _resumeInstall = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _check().then((_) {
      if (_resumeInstall && mounted && !_st.ready) {
        _resumeInstall = false;
        _install();
      }
    });
  }

  Future<void> _check() async {
    final PlayerStatus st = await PlayerBridge.status();
    if (!mounted) return;
    setState(() => _st = st);
    if (st.ready) {
      if (widget.popWhenReady) {
        Navigator.of(context).pop(true);
      } else {
        Navigator.of(context).pushReplacementNamed(widget.next);
      }
    }
  }

  Future<void> _install() async {
    setState(() => _busy = true);
    final String r = await PlayerBridge.install();
    if (!mounted) return;
    setState(() => _busy = false);
    final String? msg = switch (r) {
      'permission' => 'فعّل «السماح من هذا المصدر» لأنيماكس ثم ارجع — سيبدأ التثبيت تلقائيًا.',
      'missing' => 'هذه النسخة لا تحتوي على المشغّل. ثبّت ملف «مشغّل أنيماكس» المرفق معها.',
      'error' => 'تعذّر فتح المثبّت. أعد المحاولة.',
      _ => null,
    };
    if (r == 'permission') _resumeInstall = true;
    if (msg != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final String title = !_st.installed
        ? 'ثبّت مشغّل أنيماكس'
        : !_st.signatureOk
            ? 'نسخة المشغّل غير أصلية'
            : 'حدّث مشغّل أنيماكس';
    final String body = !_st.installed
        ? 'أنيماكس يعرض الأفلام والحلقات عبر تطبيق «مشغّل أنيماكس» المنفصل — فيه كل تقنيات التشغيل: التشغيل السريع على الإنترنت الضعيف، الجودة المتكيّفة، تخطي المقدمة، أبرز اللحظات وغيرها. التثبيت مرة واحدة فقط.'
        : !_st.signatureOk
            ? 'المشغّل المثبّت على جهازك ليس النسخة الرسمية الموقّعة من أنيماكس. احذفه ثم ثبّت النسخة الأصلية من هنا.'
            : 'نسخة المشغّل على جهازك أقدم من أنيماكس. حدّثها لتعمل كل الميزات الجديدة.';
    return Scaffold(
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
              Text(title,
                  key: const Key('requirePlayerTitle'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontFamily: kFont, fontSize: 22, fontWeight: FontWeight.w800, color: Colors.white)),
              const SizedBox(height: 12),
              Text(body,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontFamily: kFont, fontSize: 14.5, height: 1.7, color: AppColors.sub)),
              const SizedBox(height: 26),
              GradientButton(
                key: const Key('installPlayer'),
                label: _busy
                    ? 'جارٍ فتح المثبّت…'
                    : _st.installed && _st.signatureOk
                        ? 'تحديث المشغّل'
                        : 'تثبيت المشغّل',
                icon: Icons.download_rounded,
                height: 52,
                expand: true,
                onTap: _busy ? null : _install,
              ),
              const SizedBox(height: 10),
              TextButton(
                onPressed: _check,
                child: const Text('ثبّتّه بالفعل؟ تحقّق مجددًا',
                    style: TextStyle(fontFamily: kFont, color: AppColors.sub)),
              ),
              const SizedBox(height: 18),
              const Text(
                  'إذا طلب أندرويد السماح بـ«تثبيت تطبيقات غير معروفة» لأنيماكس، فعّله ثم ارجع — سيكتمل التثبيت.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontFamily: kFont, fontSize: 12.5, height: 1.6, color: AppColors.muted)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Replaces the in-app players in Animax: hands the request to the player
/// app, merges what it returns, then closes itself.
class ExternalPlayerRoute extends StatefulWidget {
  const ExternalPlayerRoute({super.key, required this.route});
  final String route;

  @override
  State<ExternalPlayerRoute> createState() => _ExternalPlayerRouteState();
}

class _ExternalPlayerRouteState extends State<ExternalPlayerRoute> {
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final Object? args = ModalRoute.of(context)?.settings.arguments;
    WidgetsBinding.instance.addPostFrameCallback((_) => _go(args));
  }

  Future<void> _go(Object? args) async {
    final NavigatorState nav = Navigator.of(context);
    final Map<String, dynamic>? a = PlayerBridge.encode(widget.route, args);
    if (a == null) {
      nav.pop();
      return;
    }
    try {
      await PlayerBridge.play(widget.route, a,
          grantUri: widget.route == '/offline' ? (a['uri'] ?? '').toString() : '');
    } on PlayerMissing {
      // Removed after the app started: ask again, then retry once.
      final bool? ok = await nav.push<bool>(MaterialPageRoute<bool>(
          builder: (_) => const RequirePlayerScreen(popWhenReady: true)));
      if (ok == true) {
        try {
          await PlayerBridge.play(widget.route, a);
        } catch (_) {}
      }
    } catch (_) {}
    if (mounted) nav.pop();
  }

  @override
  Widget build(BuildContext context) => const Scaffold(
        backgroundColor: Colors.black,
        body: Center(child: CircularProgressIndicator(color: AppColors.brandGreen)),
      );
}
