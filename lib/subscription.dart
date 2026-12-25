import 'dart:async';
import 'main.dart' show tr, isArabicLang, setAppLanguage;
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

/// تاريخ انتهاء الاشتراك الحالي (UTC) ونوع الخطة لعرض الشريط في الشاشة الرئيسية
final ValueNotifier<DateTime?> subEndNotifier = ValueNotifier<DateTime?>(null);
final ValueNotifier<String> subPlanNotifier = ValueNotifier<String>('');

/// يُزاد من التطبيق (مثلاً بعد المزامنة) ليعيد البوابة فحص الاشتراك من السيرفر
final ValueNotifier<int> subRefreshTick = ValueNotifier<int>(0);

/// فتح واتساب للتواصل مع المالك (تفعيل أو تجديد) مع بريد الحساب
Future<void> contactOwner(BuildContext context,
    {bool renew = false, String? email}) async {
  final mail = (email != null && email.isNotEmpty)
      ? email
      : await SubService.savedEmail();
  final what = renew ? 'تجديد' : 'تفعيل';
  final text =
      'مرحباً، أرغب بـ$what اشتراك برنامج حِسبة - للمحاسبة والمبيعات.\nالبريد الإلكتروني للحساب: $mail';
  final uri =
      Uri.parse('https://wa.me/$kSupportPhone?text=${Uri.encodeComponent(text)}');
  try {
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok) throw Exception('launch');
  } catch (_) {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('تعذر فتح واتساب، نُسخت الرسالة إلى الحافظة', 'Could not open WhatsApp, the message was copied to the clipboard'))));
    }
  }
}

/// شريط نحيف يظهر في الخطة التجريبية فقط ويوضح الأيام المتبقية
class SubscriptionBanner extends StatelessWidget {
  const SubscriptionBanner({super.key});

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    return ValueListenableBuilder<String>(
      valueListenable: subPlanNotifier,
      builder: (context, plan, _) => ValueListenableBuilder<DateTime?>(
        valueListenable: subEndNotifier,
        builder: (context, end, _) {
          if (plan != 'trial' || end == null) return const SizedBox.shrink();
          final left = end.difference(DateTime.now().toUtc());
          if (left.isNegative) return const SizedBox.shrink();
          final days = (left.inMinutes / 1440).ceil();
          final msg = days <= 1
              ? tr('نسخة تجريبية • ينتهي الاشتراك خلال أقل من يوم', 'Trial version • expires in less than a day')
              : tr('نسخة تجريبية • باقي $days يوم', 'Trial version • $days days left');
          return InkWell(
            onTap: () => contactOwner(context, renew: true),
            child: Container(
              height: 32,
              width: double.infinity,
              color: const Color(0xFFFEF3C7),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(children: [
                const Icon(Icons.schedule, size: 16, color: Color(0xFF92400E)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(msg,
                      style: const TextStyle(
                          color: Color(0xFF92400E),
                          fontSize: 12,
                          fontWeight: FontWeight.w600)),
                ),
                Text(tr('اشترك الآن', 'Subscribe now'),
                    style: TextStyle(
                        color: Color(0xFF92400E),
                        fontSize: 12,
                        fontWeight: FontWeight.w700)),
              ]),
            ),
          );
        },
      ),
    );
  }
}

// ───────────────────────── نتيجة الفحص ─────────────────────────

enum SubReason { ok, expired, inactive, offline, error, needLogin, none }

class SubResult {
  final SubReason reason;
  final DateTime? end; // UTC
  final String plan;
  final String message;
  final String email;
  const SubResult(this.reason,
      {this.end, this.plan = '', this.message = '', this.email = ''});
  bool get ok => reason == SubReason.ok;
}

// ───────────────────────── الخدمة ─────────────────────────

class SubService {
  static const _kId = 'sub_device_id';
  static const _kCache = 'sub_cache';
  static const _secret = 'mhd-acc-sub-v1#7Qe2!rT9xLp4';

  static const _channel = MethodChannel('com.hisba.app/device');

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

  // ═════════ اشتراك الحساب السحابي (user_id) ═════════
  static const _kAcc = 'sub_acc_cache';

  static Future<String> savedEmail() async =>
      ((await SharedPreferences.getInstance()).getString('sync_email') ?? '')
          .trim();

  static Future<(int, String)> _api(String method, String path,
      {String? token, String? body}) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await c.openUrl(method, Uri.parse('$kSubUrl$path'));
      req.headers.set('apikey', kSubKey);
      req.headers.set('Authorization', 'Bearer ${token ?? kSubKey}');
      req.headers.set('Content-Type', 'application/json');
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

  static String _errMsg(String body) {
    try {
      final e = jsonDecode(body) as Map<String, dynamic>;
      return (e['error_description'] ?? e['msg'] ?? e['message'] ?? '')
          .toString();
    } catch (_) {
      return '';
    }
  }

  static String _loginMsg(String body) {
    final m = _errMsg(body).toLowerCase();
    if (m.contains('not confirmed')) {
      return tr('يجب تأكيد البريد الإلكتروني أولاً (افتح الرسالة المرسلة إلى بريدك)', 'Please confirm your email first (open the message sent to your inbox)');
    }
    return tr('البريد الإلكتروني أو كلمة المرور غير صحيحة', 'Incorrect email or password');
  }

  /// تسجيل الدخول أو إنشاء حساب. يحفظ البيانات محلياً عند النجاح ويعيد null.
  /// وإلا يعيد رسالة الخطأ.
  static Future<String?> signIn(String email, String pass,
      {required bool signup}) async {
    email = email.trim();
    try {
      if (signup) {
        final (c, b) = await _api('POST', '/auth/v1/signup',
            body: jsonEncode({'email': email, 'password': pass}));
        if (c != 200 && c != 201) {
          final m = _errMsg(b).toLowerCase();
          if (m.contains('already')) {
            return tr('هذا البريد مسجل مسبقاً، استخدم «تسجيل الدخول»', 'This email is already registered, use Log in');
          }
          if (m.contains('password')) {
            return tr('كلمة المرور ضعيفة (6 أحرف على الأقل)', 'Weak password (at least 6 characters)');
          }
          if (m.contains('email')) return tr('البريد الإلكتروني غير صالح', 'Invalid email address');
          return tr('تعذر إنشاء الحساب ($c)', 'Could not create the account ($c)');
        }
        final j = jsonDecode(b) as Map<String, dynamic>;
        if (j['access_token'] == null) {
          return tr('تم إنشاء الحساب. افتح بريدك واضغط رابط التأكيد ثم اضغط «تسجيل الدخول»', 'Account created. Open your email, tap the confirmation link, then tap Log in');
        }
      }
      final (lc, lb) = await _api('POST', '/auth/v1/token?grant_type=password',
          body: jsonEncode({'email': email, 'password': pass}));
      if (lc == 400 || lc == 401 || lc == 422) return _loginMsg(lb);
      if (lc != 200) return tr('تعذر تسجيل الدخول ($lc)', 'Could not log in ($lc)');
      final prefs = await SharedPreferences.getInstance();
      final old = (prefs.getString('sync_email') ?? '').trim().toLowerCase();
      if (old != email.toLowerCase()) {
        // حساب مختلف: نوقف المزامنة السابقة حتى لا تختلط البيانات
        await prefs.setBool('sync_on', false);
        await prefs.setInt('sync_ver', 0);
        await prefs.setBool('sync_dirty', false);
        await prefs.remove(_kAcc);
      }
      await prefs.setString('sync_email', email);
      await prefs.setString('sync_pass', pass);
      return null;
    } on SocketException {
      return tr('لا يوجد اتصال بالإنترنت', 'No internet connection');
    } on TimeoutException {
      return tr('انتهت مهلة الاتصال، حاول مرة أخرى', 'Connection timed out, please try again');
    } on HandshakeException {
      return tr('لا يوجد اتصال بالإنترنت', 'No internet connection');
    } catch (e) {
      return tr('حدث خطأ: $e', 'Error: $e');
    }
  }

  /// تسجيل الخروج / تبديل الحساب (لا يحذف بيانات المحل المحلية).
  static Future<void> logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('sync_email');
    await prefs.remove('sync_pass');
    await prefs.setBool('sync_on', false);
    await prefs.setInt('sync_ver', 0);
    await prefs.setBool('sync_dirty', false);
    await prefs.remove(_kAcc);
  }

  static Future<void> _saveAcc(String email, bool active, DateTime end,
      String plan, DateTime seen) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _kAcc,
        _seal({
          'email': email.toLowerCase(),
          'active': active,
          'end': end.millisecondsSinceEpoch,
          'plan': plan,
          'seen': seen.millisecondsSinceEpoch,
          'last': seen.millisecondsSinceEpoch,
        }));
  }

  /// فحص محلي (بدون إنترنت) من آخر قيم موثوقة. null = يلزم فحص عبر الإنترنت.
  static Future<SubResult?> checkLocal() async {
    final prefs = await SharedPreferences.getInstance();
    final email = (prefs.getString('sync_email') ?? '').trim();
    final c = _open(prefs.getString(_kAcc));
    if (c == null || email.isEmpty || c['email'] != email.toLowerCase()) {
      return null;
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final seen = (c['seen'] as num).toInt();
    // ساعة الجهاز رجعت للخلف أكثر من يوم: نطلب فحصاً عبر الإنترنت
    if (now < seen - 86400000) return null;
    final end = DateTime.fromMillisecondsSinceEpoch((c['end'] as num).toInt(),
        isUtc: true);
    final plan = (c['plan'] ?? '').toString();
    if (c['active'] != true) {
      return SubResult(SubReason.inactive, end: end, plan: plan, email: email);
    }
    if (now >= end.millisecondsSinceEpoch) {
      return SubResult(SubReason.expired, end: end, plan: plan, email: email);
    }
    if (now > seen) {
      await _saveAcc(email, true, end, plan,
          DateTime.fromMillisecondsSinceEpoch(now, isUtc: true));
    }
    return SubResult(SubReason.ok, end: end, plan: plan, email: email);
  }

  /// فحص اشتراك الحساب من السيرفر (يقارن بوقت السيرفر get_server_time).
  static Future<SubResult> checkAccount() async {
    final prefs = await SharedPreferences.getInstance();
    final email = (prefs.getString('sync_email') ?? '').trim();
    final pass = prefs.getString('sync_pass') ?? '';
    if (email.isEmpty || pass.isEmpty) {
      return const SubResult(SubReason.needLogin);
    }
    try {
      final (lc, lb) = await _api('POST', '/auth/v1/token?grant_type=password',
          body: jsonEncode({'email': email, 'password': pass}));
      if (lc == 400 || lc == 401 || lc == 422) {
        return SubResult(SubReason.needLogin,
            message: _loginMsg(lb), email: email);
      }
      if (lc != 200) {
        return SubResult(SubReason.error,
            message: tr('تعذر تسجيل الدخول ($lc)', 'Could not log in ($lc)'), email: email);
      }
      final lj = jsonDecode(lb) as Map<String, dynamic>;
      final token = lj['access_token'].toString();
      final uid = ((lj['user'] as Map?)?['id'] ?? '').toString();
      if (uid.isEmpty) {
        return SubResult(SubReason.error,
            message: tr('استجابة غير صالحة من السيرفر', 'Invalid response from the server'), email: email);
      }

      final (tc, tb) =
          await _api('POST', '/rest/v1/rpc/get_server_time', token: token, body: '{}');
      if (tc != 200) {
        return SubResult(SubReason.error,
            message: tr('تعذر قراءة وقت السيرفر ($tc)', 'Could not read server time ($tc)'), email: email);
      }
      final server = _parseTs(jsonDecode(tb).toString());

      final (sc, sb) = await _api('GET',
          '/rest/v1/app_subscriptions?user_id=eq.$uid&select=expires_at,subscription_end,is_active,plan_type&limit=1',
          token: token);
      if (sc != 200) {
        return SubResult(SubReason.error,
            message: tr('تعذر قراءة الاشتراك ($sc)', 'Could not read the subscription ($sc)'), email: email);
      }
      final rows = jsonDecode(sb) as List;
      if (rows.isEmpty) {
        return SubResult(SubReason.none,
            message: tr('لا يوجد اشتراك مرتبط بهذا الحساب', 'No subscription is linked to this account'), email: email);
      }
      final r = rows.first as Map<String, dynamic>;
      final active = r['is_active'] == true;
      final endRaw = (r['expires_at'] ?? r['subscription_end']).toString();
      final end = _parseTs(endRaw);
      final plan = (r['plan_type'] ?? '').toString();
      final device = DateTime.now().toUtc();
      await _saveAcc(
          email, active, end, plan, server.isAfter(device) ? server : device);
      if (!active) {
        return SubResult(SubReason.inactive, end: end, plan: plan, email: email);
      }
      if (!end.isAfter(server)) {
        return SubResult(SubReason.expired, end: end, plan: plan, email: email);
      }
      return SubResult(SubReason.ok, end: end, plan: plan, email: email);
    } on SocketException {
      return SubResult(SubReason.offline, email: email);
    } on TimeoutException {
      return SubResult(SubReason.offline, email: email);
    } on HandshakeException {
      return SubResult(SubReason.offline, email: email);
    } catch (e) {
      return SubResult(SubReason.error, message: e.toString(), email: email);
    }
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

  /// (قديم: فحص الجهاز) لم يعد مستخدماً.
  static Future<SubResult?> checkLocalDevice() async {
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
            message: tr('تعذر قراءة وقت السيرفر ($tc)', 'Could not read server time ($tc)'));
      }
      final raw = jsonDecode(tb);
      final server = _parseTs(raw.toString());

      // 2) صف الجهاز
      final q = '/rest/v1/app_subscriptions?device_id=eq.${Uri.encodeQueryComponent(id)}&select=*';
      var (sc, sb) = await _call('GET', q, id);
      if (sc != 200) {
        return SubResult(SubReason.error, message: tr('تعذر قراءة الاشتراك ($sc)', 'Could not read the subscription ($sc)'));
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
  String _email = '';
  bool _busy = false;
  bool _needAuth = false;
  String _authMsg = '';
  DateTime _lastOnline = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    subRefreshTick.addListener(_onTick);
    // كل دقيقة: فحص محلي حتى يُقفل التطبيق لحظة انتهاء الاشتراك
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _localTick());
    _start();
  }

  @override
  void dispose() {
    _timer?.cancel();
    subRefreshTick.removeListener(_onTick);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onTick() {
    if (_needAuth || _res == null) return;
    if (DateTime.now().difference(_lastOnline).inMinutes >= 5) {
      _online(silent: true);
    }
  }

  Future<void> _localTick() async {
    final r = _res;
    if (!mounted || r == null || !r.ok) return;
    final l = await SubService.checkLocal();
    if (!mounted || l == null || l.ok) return;
    setState(() => _res = l);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed &&
        !_needAuth &&
        DateTime.now().difference(_lastOnline).inMinutes >= 10) {
      _online(silent: true);
    }
  }

  void _publish(SubResult r) {
    subEndNotifier.value = r.end;
    subPlanNotifier.value = r.plan;
  }

  Future<void> _start() async {
    _email = await SubService.savedEmail();
    if (_email.isEmpty) {
      if (mounted) setState(() => _needAuth = true);
      return;
    }
    final local = await SubService.checkLocal();
    if (!mounted) return;
    if (local != null && local.ok) {
      _publish(local);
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
    final r = await SubService.checkAccount();
    _busy = false;
    _lastOnline = DateTime.now();
    if (!mounted) return;
    if (r.reason == SubReason.needLogin) {
      if (silent) return;
      setState(() {
        _needAuth = true;
        _authMsg = r.message;
        _res = null;
      });
      return;
    }
    final netFail =
        r.reason == SubReason.offline || r.reason == SubReason.error;
    if (netFail) {
      if (silent) return;
      final cur = _res;
      final keep = localFallback ?? ((cur != null && !cur.ok) ? cur : null);
      if (keep != null) {
        setState(() => _res = keep);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr('تعذر الاتصال بالسيرفر، تحقق من الإنترنت وحاول مجدداً', 'Could not reach the server, check your internet and try again'))));
        return;
      }
    }
    if (r.email.isNotEmpty) _email = r.email;
    if (r.ok) _publish(r);
    setState(() => _res = r);
  }

  Future<String?> _submitAuth(String email, String pass, bool signup) async {
    final err = await SubService.signIn(email, pass, signup: signup);
    if (err != null) return err;
    if (!mounted) return null;
    _email = email.trim();
    setState(() {
      _needAuth = false;
      _authMsg = '';
      _res = null;
    });
    await _online(silent: false);
    return null;
  }

  Future<void> _logout() async {
    await SubService.logout();
    if (!mounted) return;
    setState(() {
      _needAuth = true;
      _authMsg = '';
      _res = null;
      _email = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    if (_needAuth) {
      return SubscriptionAuthScreen(
        initialEmail: _email,
        message: _authMsg,
        onSubmit: _submitAuth,
      );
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
      email: r.email.isNotEmpty ? r.email : _email,
      result: r,
      busy: _busy,
      onRefresh: () => _online(silent: false),
      onLogout: _logout,
    );
  }
}

// ───────────────────────── شاشة تسجيل الدخول / إنشاء حساب ─────────────────────────


/// زر تبديل اللغة (يظهر في شاشتي الدخول والقفل قبل الوصول لقائمة المزيد)
class _LangButton extends StatelessWidget {
  const _LangButton();
  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: TextButton.icon(
        icon: const Icon(Icons.language, size: 18),
        label: Text(isArabicLang() ? 'English' : 'العربية'),
        onPressed: () => setAppLanguage(isArabicLang() ? 'en' : 'ar'),
      ),
    );
  }
}

class SubscriptionAuthScreen extends StatefulWidget {
  final String initialEmail;
  final String message;
  final Future<String?> Function(String email, String pass, bool signup)
      onSubmit;
  const SubscriptionAuthScreen({
    super.key,
    required this.initialEmail,
    required this.message,
    required this.onSubmit,
  });

  @override
  State<SubscriptionAuthScreen> createState() => _SubscriptionAuthScreenState();
}

class _SubscriptionAuthScreenState extends State<SubscriptionAuthScreen> {
  late final TextEditingController _mail =
      TextEditingController(text: widget.initialEmail);
  final _pass = TextEditingController();
  bool _busy = false;
  late String _err = widget.message;

  @override
  void dispose() {
    _mail.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _go(bool signup) async {
    final m = _mail.text.trim();
    if (!m.contains('@') || _pass.text.length < 6) {
      setState(() => _err = tr('أدخل بريداً صحيحاً وكلمة مرور (6 أحرف على الأقل)', 'Enter a valid email and a password (at least 6 characters)'));
      return;
    }
    setState(() {
      _busy = true;
      _err = '';
    });
    final e = await widget.onSubmit(m, _pass.text, signup);
    if (mounted) {
      setState(() {
        _busy = false;
        if (e != null) _err = e;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context); // إعادة البناء عند تغيير اللغة
    InputDecoration dec(String l, IconData ic) => InputDecoration(
          labelText: l,
          prefixIcon: Icon(ic),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
        );
    return Scaffold(
      backgroundColor: const Color(0xFFF3F5F9),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const _LangButton(),
              Container(
                width: 88,
                height: 88,
                decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _kSubBlue.withValues(alpha: 0.12)),
                child: const Icon(Icons.storefront, size: 44, color: _kSubBlue),
              ),
              const SizedBox(height: 18),
              Text(tr('مرحباً بك في حِسبة', 'Welcome to Hisba'),
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              Text(
                  tr('سجّل الدخول بحسابك، أو أنشئ حساباً جديداً لتحصل على تجربة مجانية 14 يوماً تلقائياً.', 'Log in to your account, or create a new one to get a free 14-day trial automatically.'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFF5F6368), height: 1.5)),
              const SizedBox(height: 22),
              TextField(
                controller: _mail,
                keyboardType: TextInputType.emailAddress,
                textDirection: TextDirection.ltr,
                decoration: dec(tr('البريد الإلكتروني', 'Email'), Icons.email_outlined),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _pass,
                obscureText: true,
                textDirection: TextDirection.ltr,
                decoration: dec(tr('كلمة المرور', 'Password'), Icons.lock_outline),
              ),
              if (_err.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_err,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.red)),
                ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                      backgroundColor: _kSubBlue,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16))),
                  onPressed: _busy ? null : () => _go(false),
                  child: _busy
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : Text(tr('تسجيل الدخول', 'Log in'),
                          style: TextStyle(fontSize: 17)),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16))),
                  onPressed: _busy ? null : () => _go(true),
                  child: Text(tr('إنشاء حساب جديد (تجربة مجانية 14 يوماً)', 'Create new account (14-day free trial)')),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

// ───────────────────────── شاشة القفل ─────────────────────────

class SubscriptionLockScreen extends StatelessWidget {
  final String email;
  final SubResult result;
  final bool busy;
  final VoidCallback onRefresh;
  final VoidCallback onLogout;
  const SubscriptionLockScreen({
    super.key,
    required this.email,
    required this.result,
    required this.busy,
    required this.onRefresh,
    required this.onLogout,
  });

  String get _title {
    switch (result.reason) {
      case SubReason.inactive:
        return tr('الحساب موقوف', 'Account suspended');
      case SubReason.offline:
        return tr('يلزم الاتصال بالإنترنت', 'Internet connection required');
      case SubReason.error:
        return tr('تعذر التحقق من الاشتراك', 'Could not verify the subscription');
      case SubReason.none:
        return tr('لا يوجد اشتراك', 'No subscription');
      default:
        return result.plan == 'trial'
            ? tr('انتهت التجربة المجانية', 'Free trial ended')
            : tr('انتهت فترة الاشتراك', 'Subscription ended');
    }
  }

  String get _sub {
    switch (result.reason) {
      case SubReason.inactive:
        return tr('تم إيقاف هذا الحساب. تواصل معنا لإعادة التفعيل.', 'This account has been suspended. Contact us to reactivate it.');
      case SubReason.offline:
        return tr('لا يوجد اتصال بالإنترنت. اتصل بالإنترنت ثم اضغط «تحديث حالة الاشتراك».', 'No internet connection. Connect, then tap Refresh subscription status.');
      case SubReason.error:
        return result.message.isEmpty
            ? tr('حدث خطأ غير متوقع، حاول مرة أخرى.', 'An unexpected error occurred, please try again.')
            : result.message;
      case SubReason.none:
        return result.message.isEmpty
            ? tr('لا يوجد اشتراك مرتبط بهذا الحساب. تواصل معنا.', 'No subscription is linked to this account. Contact us.')
            : tr('${result.message}. تواصل معنا.', '${result.message}. Contact us.');
      default:
        return tr('تواصل معنا عبر واتساب لتفعيل الاشتراك، وسنجد حسابك عبر بريدك الإلكتروني.', 'Contact us on WhatsApp to activate your subscription; we will find your account by your email.');
    }
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final end = result.end?.toLocal();
    final showEnd = end != null &&
        (result.reason == SubReason.expired ||
            result.reason == SubReason.inactive);
    return Scaffold(
      backgroundColor: const Color(0xFFF3F5F9),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const _LangButton(),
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
                Text(
                    '${tr('تاريخ الانتهاء', 'Expiry date')}: ${end.toString().split(' ').first}',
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
                  Text(tr('الحساب المسجّل', 'Registered account'),
                      style: TextStyle(color: Color(0xFF5F6368))),
                  const SizedBox(height: 6),
                  SelectableText(email,
                      textAlign: TextAlign.center,
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(
                          fontSize: 17, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.copy, size: 18),
                    label: Text(tr('نسخ البريد', 'Copy email')),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: email));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(tr('تم نسخ البريد', 'Email copied'))));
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
                  label: Text(tr('تواصل عبر واتساب للتفعيل', 'Contact us on WhatsApp'),
                      style: TextStyle(fontSize: 16)),
                  onPressed: () => contactOwner(context, email: email),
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
                  label: Text(tr('تحديث حالة الاشتراك', 'Refresh subscription status'),
                      style: TextStyle(fontSize: 16)),
                  onPressed: busy ? null : onRefresh,
                ),
              ),
              const SizedBox(height: 6),
              TextButton.icon(
                icon: const Icon(Icons.logout, size: 18),
                label: Text(tr('تبديل الحساب / تسجيل الخروج', 'Switch account / Log out')),
                onPressed: busy ? null : onLogout,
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
              Text(tr('مرحباً بك في حِسبة', 'Welcome to Hisba'),
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              Text(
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
                      : Text('متابعة', style: TextStyle(fontSize: 17)),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
