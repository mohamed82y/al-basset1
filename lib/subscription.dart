import 'dart:async';
import 'dart:convert';
import 'dart:io' show HandshakeException, HttpClient, SocketException;
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

// ───────────────────────── إعدادات الاشتراك ─────────────────────────

/// مشروع Supabase (المفتاح publishable عام ومخصص للتطبيقات، وليس سرياً)
const String kSubUrl = 'https://qfplzujpskqudeqmoxth.supabase.co';
const String kSubKey = 'sb_publishable_MPTCKMD-2o5mA8QjqTq7xQ_2C0t-jWP';

/// رقم واتساب المالك للتفعيل بالصيغة الدولية بدون +
const String kSupportPhone = '970599536509';

/// مدة التجربة المجانية للجهاز الجديد
const int kTrialDays = 30;

const Color _kSubBlue = Color(0xFF1B7FF2);

/// تاريخ انتهاء الاشتراك الحالي (UTC) لعرض عدّاد الأيام في الشاشة الرئيسية
final ValueNotifier<DateTime?> subEndNotifier = ValueNotifier<DateTime?>(null);

/// فتح واتساب للتواصل مع المالك (تفعيل أو تجديد) مع معرّف الجهاز
Future<void> contactOwner(BuildContext context, {bool renew = false}) async {
  final id = await SubService.deviceId();
  final text = renew
      ? 'مرحباً، أرغب بتجديد اشتراك برنامج حِسبة - للمحاسبة والمبيعات.\nمعرّف الجهاز: $id'
      : 'مرحباً، أرغب بتفعيل اشتراك برنامج حِسبة - للمحاسبة والمبيعات.\nمعرّف الجهاز: $id';
  final uri =
      Uri.parse('https://wa.me/$kSupportPhone?text=${Uri.encodeComponent(text)}');
  try {
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok) throw Exception('launch');
  } catch (_) {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('تعذر فتح واتساب، نُسخت الرسالة إلى الحافظة')));
    }
  }
}

/// شريط «باقي N يوم» يظهر قبل انتهاء الاشتراك بأسبوع
class SubscriptionBanner extends StatelessWidget {
  const SubscriptionBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<DateTime?>(
      valueListenable: subEndNotifier,
      builder: (context, end, _) {
        if (end == null || end.year >= 2090) return const SizedBox.shrink();
        final left = end.difference(DateTime.now().toUtc());
        if (left.isNegative || left.inDays > 7) return const SizedBox.shrink();
        final days = (left.inHours / 24).ceil();
        final msg = days <= 1
            ? 'ينتهي اشتراكك خلال أقل من يوم'
            : 'باقي $days أيام على انتهاء اشتراكك';
        return InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => contactOwner(context, renew: true),
          child: Container(
            margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF1DC),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Row(children: [
              const Icon(Icons.schedule, color: Color(0xFFB85C00)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(msg,
                    style: const TextStyle(
                        color: Color(0xFFB85C00),
                        fontSize: 15,
                        fontWeight: FontWeight.w600)),
              ),
              const Text('تجديد',
                  style: TextStyle(
                      color: Color(0xFFB85C00),
                      fontWeight: FontWeight.w700)),
              const Icon(Icons.chevron_left, color: Color(0xFFB85C00)),
            ]),
          ),
        );
      },
    );
  }
}

// ───────────────────────── نتيجة الفحص ─────────────────────────

enum SubReason { ok, expired, inactive, offline, error }

class SubResult {
  final SubReason reason;
  final DateTime? end; // UTC
  final String plan;
  final String message;
  const SubResult(this.reason, {this.end, this.plan = '', this.message = ''});
  bool get ok => reason == SubReason.ok;
}

// ───────────────────────── الخدمة ─────────────────────────

class SubService {
  static const _kId = 'sub_device_id';
  static const _kCache = 'sub_cache';
  static const _secret = 'mhd-acc-sub-v1#7Qe2!rT9xLp4';

  static const _channel = MethodChannel('com.example.mohammed/device');

  /// ANDROID_ID الدائم من كود الأندرويد (يبقى بعد حذف التطبيق وإعادة تثبيته).
  /// يعيد null إذا تعذرت القراءة أو كانت القيمة غير صالحة.
  static Future<String?> _androidId() async {
    try {
      final v = (await _channel.invokeMethod<String>('getAndroidId'))
          ?.trim()
          .toLowerCase();
      if (v == null || v.length < 8) return null;
      if (RegExp(r'^0+$').hasMatch(v)) return null;
      if (v == '9774d56d682e549c') return null; // قيمة خاطئة معروفة في بعض الأجهزة
      return v;
    } catch (_) {
      return null;
    }
  }

  /// معرّف الجهاز: طراز الهاتف + ANDROID_ID الثابت (مثال SM-A525F-9a8b7c6d5e4f1234).
  /// الخطة البديلة فقط عند تعذر ANDROID_ID: رمز عشوائي يُحفظ على الجهاز.
  /// معرّف محفوظ مسبقاً يبقى كما هو حتى لا تنكسر اشتراكات الأجهزة المسجلة.
  static Future<String> deviceId() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_kId);
    if (saved != null && saved.isNotEmpty) return saved;
    var model = 'DEV';
    try {
      model = (await DeviceInfoPlugin().androidInfo).model;
    } catch (_) {}
    var clean = model.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '-');
    clean = clean.replaceAll(RegExp(r'[^A-Z0-9-]'), '');
    if (clean.isEmpty) clean = 'DEV';
    if (clean.length > 14) clean = clean.substring(0, 14);

    final aid = await _androidId();
    final String id;
    if (aid != null) {
      id = '$clean-$aid';
    } else {
      const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
      final r = Random.secure();
      final tail = List.generate(8, (_) => chars[r.nextInt(chars.length)]).join();
      id = '$clean-$tail';
    }
    await prefs.setString(_kId, id);
    return id;
  }

  // ── بيانات صاحب الجهاز (اسم المحل والهاتف) تُطلب مرة واحدة ──
  static Future<bool> profileDone() async =>
      (await SharedPreferences.getInstance()).getBool('sub_profile_done') ?? false;

  static Future<void> saveProfile(String shop, String phone) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('sub_shop', shop);
    await prefs.setString('sub_phone', phone);
    await prefs.setBool('sub_profile_done', true);
    // تعبئة إعدادات التطبيق إن كانت فارغة
    final cur = prefs.getString('shop_name');
    if (cur == null || cur.isEmpty || cur == 'برنامج حِسبة - للمحاسبة والمبيعات') {
      await prefs.setString('shop_name', shop);
    }
    final ph = prefs.getString('rc_phone');
    if (ph == null || ph.isEmpty) await prefs.setString('rc_phone', phone);
    // تحديث الصف إن كان الجهاز مسجلاً مسبقاً (يحاول فقط، ولا يعطّل شيئاً عند الفشل)
    try {
      final id = await deviceId();
      await _call('PATCH',
          '/rest/v1/app_subscriptions?device_id=eq.${Uri.encodeQueryComponent(id)}', id,
          body: jsonEncode({'shop_name': shop, 'phone_number': phone}),
          extra: {'Prefer': 'return=minimal'});
    } catch (_) {}
  }

  // ── نسخة محلية موقّعة ومشفّرة (تمنع التعديل اليدوي على تاريخ الانتهاء) ──

  static List<int> _keystream(int n) {
    final out = <int>[];
    var block = sha256.convert(utf8.encode(_secret)).bytes;
    while (out.length < n) {
      out.addAll(block);
      block = sha256.convert([...block, ...utf8.encode(_secret)]).bytes;
    }
    return out.sublist(0, n);
  }

  static String _mac(String s) =>
      Hmac(sha256, utf8.encode(_secret)).convert(utf8.encode(s)).toString();

  static String _seal(Map<String, dynamic> m) {
    final plain = utf8.encode(jsonEncode(m));
    final ks = _keystream(plain.length);
    final enc = List<int>.generate(plain.length, (i) => plain[i] ^ ks[i]);
    final b64 = base64Encode(enc);
    return '$b64.${_mac(b64)}';
  }

  static Map<String, dynamic>? _open(String? s) {
    if (s == null) return null;
    final i = s.lastIndexOf('.');
    if (i < 0) return null;
    final b64 = s.substring(0, i);
    if (_mac(b64) != s.substring(i + 1)) return null;
    try {
      final enc = base64Decode(b64);
      final ks = _keystream(enc.length);
      final plain = List<int>.generate(enc.length, (k) => enc[k] ^ ks[k]);
      return jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _saveCache(String id, bool active, DateTime end,
      String plan, DateTime seen) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _kCache,
        _seal({
          'id': id,
          'active': active,
          'end': end.millisecondsSinceEpoch,
          'plan': plan,
          'seen': seen.millisecondsSinceEpoch,
        }));
  }

  /// فحص محلي بدون إنترنت. null إذا لا توجد نسخة صالحة.
  static Future<SubResult?> checkLocal() async {
    final id = await deviceId();
    final prefs = await SharedPreferences.getInstance();
    final c = _open(prefs.getString(_kCache));
    if (c == null || c['id'] != id) return null;
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final seen = (c['seen'] as num).toInt();
    // ساعة الجهاز رجعت للخلف أكثر من يوم: نطلب فحصاً عبر الإنترنت
    if (now < seen - 86400000) return null;
    final end = DateTime.fromMillisecondsSinceEpoch((c['end'] as num).toInt(),
        isUtc: true);
    final plan = (c['plan'] ?? '').toString();
    if (c['active'] != true) {
      return SubResult(SubReason.inactive, end: end, plan: plan);
    }
    if (now >= end.millisecondsSinceEpoch) {
      return SubResult(SubReason.expired, end: end, plan: plan);
    }
    if (now > seen) {
      await _saveCache(id, true, end, plan,
          DateTime.fromMillisecondsSinceEpoch(now, isUtc: true));
    }
    return SubResult(SubReason.ok, end: end, plan: plan);
  }

  static Future<(int, String)> _call(String method, String path, String id,
      {String? body, Map<String, String>? extra}) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await c.openUrl(method, Uri.parse('$kSubUrl$path'));
      req.headers.set('apikey', kSubKey);
      req.headers.set('Authorization', 'Bearer $kSubKey');
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('x-device-id', id);
      extra?.forEach(req.headers.set);
      if (body != null) {
        final b = utf8.encode(body);
        req.contentLength = b.length;
        req.add(b);
      }
      final res = await req.close().timeout(const Duration(seconds: 15));
      final txt = await res.transform(utf8.decoder).join();
      return (res.statusCode, txt);
    } finally {
      c.close(force: true);
    }
  }

  static DateTime _parseTs(String s) {
    final hasTz = s.endsWith('Z') || RegExp(r'[+-]\d\d(:?\d\d)?$').hasMatch(s);
    return DateTime.parse(hasTz ? s : '${s}Z').toUtc();
  }

  /// فحص عبر الإنترنت (وتسجيل الجهاز الجديد تلقائياً بتجربة مجانية).
  static Future<SubResult> checkOnline() async {
    final id = await deviceId();
    try {
      // 1) وقت السيرفر
      final (tc, tb) = await _call('POST', '/rest/v1/rpc/get_server_time', id,
          body: '{}');
      if (tc != 200) {
        return SubResult(SubReason.error,
            message: 'تعذر قراءة وقت السيرفر ($tc)');
      }
      final raw = jsonDecode(tb);
      final server = _parseTs(raw.toString());

      // 2) صف الجهاز
      final q = '/rest/v1/app_subscriptions?device_id=eq.${Uri.encodeQueryComponent(id)}&select=*';
      var (sc, sb) = await _call('GET', q, id);
      if (sc != 200) {
        return SubResult(SubReason.error, message: 'تعذر قراءة الاشتراك ($sc)');
      }
      var rows = jsonDecode(sb) as List;

      // 3) جهاز جديد: تسجيل بتجربة مجانية
      if (rows.isEmpty) {
        final prefs = await SharedPreferences.getInstance();
        final body = jsonEncode({
          'device_id': id,
          'shop_name': prefs.getString('sub_shop') ?? prefs.getString('shop_name') ?? '',
          'phone_number': prefs.getString('sub_phone') ?? prefs.getString('rc_phone') ?? '',
          'trial_start': server.toIso8601String(),
          'subscription_end':
              server.add(const Duration(days: kTrialDays)).toIso8601String(),
          'plan_type': 'trial',
          'is_active': true,
        });
        final (ic, ib) = await _call('POST', '/rest/v1/app_subscriptions', id,
            body: body, extra: {'Prefer': 'return=representation'});
        if (ic == 201 || ic == 200) {
          rows = jsonDecode(ib) as List;
        } else if (ic == 409) {
          (sc, sb) = await _call('GET', q, id);
          rows = sc == 200 ? jsonDecode(sb) as List : [];
        } else {
          return SubResult(SubReason.error,
              message: 'تعذر تسجيل الجهاز ($ic)');
        }
        if (rows.isEmpty) {
          return const SubResult(SubReason.error,
              message: 'تعذر تسجيل الجهاز');
        }
      }

      final r = rows.first as Map<String, dynamic>;
      final active = r['is_active'] == true;
      final end = _parseTs(r['subscription_end'].toString());
      final plan = (r['plan_type'] ?? '').toString();
      final device = DateTime.now().toUtc();
      await _saveCache(id, active, end, plan, server.isAfter(device) ? server : device);
      if (!active) return SubResult(SubReason.inactive, end: end, plan: plan);
      if (!end.isAfter(server)) {
        return SubResult(SubReason.expired, end: end, plan: plan);
      }
      return SubResult(SubReason.ok, end: end, plan: plan);
    } on SocketException {
      return const SubResult(SubReason.offline);
    } on TimeoutException {
      return const SubResult(SubReason.offline);
    } on HandshakeException {
      return const SubResult(SubReason.offline);
    } catch (e) {
      return SubResult(SubReason.error, message: e.toString());
    }
  }
}

// ───────────────────────── بوابة الاشتراك ─────────────────────────

class SubscriptionGate extends StatefulWidget {
  final Widget child;
  const SubscriptionGate({super.key, required this.child});

  @override
  State<SubscriptionGate> createState() => _SubscriptionGateState();
}

class _SubscriptionGateState extends State<SubscriptionGate>
    with WidgetsBindingObserver {
  SubResult? _res; // null = جاري الفحص
  String _id = '';
  bool _busy = false;
  bool _needProfile = false;
  DateTime _lastOnline = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed &&
        DateTime.now().difference(_lastOnline).inMinutes >= 10) {
      _online(silent: true);
    }
  }

  Future<void> _start() async {
    _id = await SubService.deviceId();
    if (!await SubService.profileDone()) {
      if (mounted) setState(() => _needProfile = true);
      return;
    }
    await _afterProfile();
  }

  Future<void> _afterProfile() async {
    final local = await SubService.checkLocal();
    if (!mounted) return;
    if (local != null && local.ok) {
      subEndNotifier.value = local.end;
      setState(() => _res = local); // يعمل فوراً (حتى بدون إنترنت)
      _online(silent: true);
    } else {
      await _online(silent: false, localFallback: local);
    }
  }

  /// silent: خطأ الشبكة/السيرفر لا يقفل التطبيق (النسخة المحلية ما زالت صالحة)
  Future<void> _online({required bool silent, SubResult? localFallback}) async {
    if (_busy) return;
    _busy = true;
    if (mounted && !silent) setState(() {});
    final r = await SubService.checkOnline();
    _busy = false;
    _lastOnline = DateTime.now();
    if (!mounted) return;
    if (silent && (r.reason == SubReason.offline || r.reason == SubReason.error)) {
      return;
    }
    if (!silent &&
        (r.reason == SubReason.offline || r.reason == SubReason.error) &&
        localFallback != null &&
        !localFallback.ok) {
      setState(() => _res = localFallback); // منتهي حسب النسخة المحلية
      return;
    }
    if (r.ok) subEndNotifier.value = r.end;
    setState(() => _res = r);
  }

  @override
  Widget build(BuildContext context) {
    if (_needProfile) {
      return SubscriptionProfileScreen(onDone: (shop, phone) async {
        await SubService.saveProfile(shop, phone);
        if (!mounted) return;
        setState(() => _needProfile = false);
        await _afterProfile();
      });
    }
    final r = _res;
    if (r == null) {
      return const Scaffold(
        backgroundColor: Colors.white,
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (r.ok) return widget.child;
    return SubscriptionLockScreen(
      deviceId: _id,
      result: r,
      busy: _busy,
      onRefresh: () => _online(silent: false),
    );
  }
}

// ───────────────────────── شاشة القفل ─────────────────────────

class SubscriptionLockScreen extends StatelessWidget {
  final String deviceId;
  final SubResult result;
  final bool busy;
  final VoidCallback onRefresh;
  const SubscriptionLockScreen({
    super.key,
    required this.deviceId,
    required this.result,
    required this.busy,
    required this.onRefresh,
  });

  String get _title {
    switch (result.reason) {
      case SubReason.inactive:
        return 'الاشتراك موقوف';
      case SubReason.offline:
        return 'يلزم الاتصال بالإنترنت';
      case SubReason.error:
        return 'تعذر التحقق من الاشتراك';
      default:
        return 'انتهت فترة الاشتراك';
    }
  }

  String get _sub {
    switch (result.reason) {
      case SubReason.inactive:
        return 'تم إيقاف هذا الجهاز. تواصل معنا لتفعيل الاشتراك.';
      case SubReason.offline:
        return 'لا يوجد اتصال بالإنترنت. اتصل بالإنترنت ثم اضغط «تحديث حالة الاشتراك».';
      case SubReason.error:
        return result.message.isEmpty
            ? 'حدث خطأ غير متوقع، حاول مرة أخرى.'
            : result.message;
      default:
        return 'تواصل معنا عبر واتساب لتفعيل الاشتراك وإرسال معرّف جهازك.';
    }
  }

  @override
  Widget build(BuildContext context) {
    final end = result.end?.toLocal();
    final showEnd = end != null &&
        (result.reason == SubReason.expired || result.reason == SubReason.inactive);
    return Scaffold(
      backgroundColor: const Color(0xFFF3F5F9),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 96,
                height: 96,
                decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _kSubBlue.withValues(alpha: 0.12)),
                child: const Icon(Icons.lock_outline, size: 48, color: _kSubBlue),
              ),
              const SizedBox(height: 20),
              Text(_title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 22, fontWeight: FontWeight.w700)),
              const SizedBox(height: 10),
              Text(_sub,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 15, color: Color(0xFF5F6368), height: 1.5)),
              if (showEnd) ...[
                const SizedBox(height: 8),
                Text('تاريخ الانتهاء: ${end.toString().split(' ').first}',
                    style: const TextStyle(color: Color(0xFF5F6368))),
              ],
              const SizedBox(height: 22),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFFE3E6EC), width: 1.4),
                ),
                child: Column(children: [
                  const Text('معرّف الجهاز',
                      style: TextStyle(color: Color(0xFF5F6368))),
                  const SizedBox(height: 6),
                  SelectableText(deviceId,
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1)),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.copy, size: 18),
                    label: const Text('نسخ المعرّف'),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: deviceId));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('تم نسخ معرّف الجهاز')));
                      }
                    },
                  ),
                ]),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF25D366),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16))),
                  icon: const Icon(Icons.chat),
                  label: const Text('تواصل عبر واتساب للتفعيل',
                      style: TextStyle(fontSize: 16)),
                  onPressed: () => contactOwner(context),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                      backgroundColor: _kSubBlue,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16))),
                  icon: busy
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.refresh),
                  label: const Text('تحديث حالة الاشتراك',
                      style: TextStyle(fontSize: 16)),
                  onPressed: busy ? null : onRefresh,
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}


// ───────────────────────── شاشة بيانات المحل (أول تشغيل) ─────────────────────────

class SubscriptionProfileScreen extends StatefulWidget {
  final Future<void> Function(String shop, String phone) onDone;
  const SubscriptionProfileScreen({super.key, required this.onDone});

  @override
  State<SubscriptionProfileScreen> createState() =>
      _SubscriptionProfileScreenState();
}

class _SubscriptionProfileScreenState extends State<SubscriptionProfileScreen> {
  final _shop = TextEditingController();
  final _phone = TextEditingController();
  bool _busy = false;
  String _err = '';

  @override
  void dispose() {
    _shop.dispose();
    _phone.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    final shop = _shop.text.trim();
    final phone = _phone.text.replaceAll(RegExp(r'[^0-9+]'), '');
    if (shop.isEmpty) {
      setState(() => _err = 'أدخل اسم المحل');
      return;
    }
    if (phone.length < 7) {
      setState(() => _err = 'أدخل رقم هاتف صحيح');
      return;
    }
    setState(() {
      _busy = true;
      _err = '';
    });
    await widget.onDone(shop, phone);
    if (mounted) setState(() => _busy = false);
  }

  Widget _field(String label, TextEditingController c, IconData ic,
          {TextInputType? kb}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: TextField(
          controller: c,
          keyboardType: kb,
          decoration: InputDecoration(
            labelText: label,
            prefixIcon: Icon(ic),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF3F5F9),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 88,
                height: 88,
                decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _kSubBlue.withValues(alpha: 0.12)),
                child: const Icon(Icons.storefront, size: 44, color: _kSubBlue),
              ),
              const SizedBox(height: 18),
              const Text('مرحباً بك في حِسبة',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              const Text(
                  'أدخل بيانات محلك مرة واحدة لتفعيل التجربة المجانية ولنتمكن من خدمتك.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFF5F6368), height: 1.5)),
              const SizedBox(height: 22),
              _field('اسم المحل', _shop, Icons.store_outlined),
              _field('رقم الهاتف / واتساب', _phone, Icons.phone_outlined,
                  kb: TextInputType.phone),
              if (_err.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(_err, style: const TextStyle(color: Colors.red)),
                ),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                      backgroundColor: _kSubBlue,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16))),
                  onPressed: _busy ? null : _go,
                  child: _busy
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Text('متابعة', style: TextStyle(fontSize: 17)),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
