import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpClient;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:excel/excel.dart' as xl;
import 'package:file_saver/file_saver.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'arabic_font.dart';
import 'barcode_scanner.dart';
import 'subscription.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:local_auth/local_auth.dart';

// ───────────────────────── اللغة (عربي / English) ─────────────────────────

/// العربية بصيغة ar_MA حتى تظهر الأرقام الإنجليزية (0-9) في مكونات النظام (منتقي التاريخ...)
const Locale _kArLocale = Locale('ar', 'MA');
const Locale _kEnLocale = Locale('en', 'US');
final ValueNotifier<Locale> appLocale = ValueNotifier<Locale>(_kArLocale);

bool isArabicLang() => appLocale.value.languageCode == 'ar';

/// 'ar' أو 'en' (يُستخدم أيضاً لتحديد لغة الفواتير المطبوعة)
String appLangCode() => appLocale.value.languageCode;

Future<void> setAppLanguage(String code) async {
  appLocale.value = code == 'en' ? _kEnLocale : _kArLocale;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('app_lang', code == 'en' ? 'en' : 'ar');
  } catch (_) {}
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final prefs = await SharedPreferences.getInstance();
    if ((prefs.getString('app_lang') ?? 'ar') == 'en') {
      appLocale.value = _kEnLocale;
    }
  } catch (_) {}
  runApp(const AlAseelApp());
}

class AlAseelApp extends StatelessWidget {
  const AlAseelApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Locale>(
      valueListenable: appLocale,
      builder: (context, locale, _) => MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'HISBA',
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: kBlue),
        scaffoldBackgroundColor: const Color(0xFFF4F6F9),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF1E3A8A),
          foregroundColor: Colors.white,
          centerTitle: true,
          elevation: 0,
        ),
        cardTheme: CardThemeData(
          elevation: 0,
          color: Colors.white,
          margin: const EdgeInsets.symmetric(vertical: 4),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFFE3E7F0)),
          ),
        ),
        navigationBarTheme: NavigationBarThemeData(
          height: 66,
          backgroundColor: Colors.white,
          indicatorColor: const Color(0xFFE8EAF6),
          labelTextStyle: WidgetStateProperty.all(
              const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        ),
        floatingActionButtonTheme: const FloatingActionButtonThemeData(
          backgroundColor: kBlue,
          foregroundColor: Colors.white,
        ),
      ),
      home: const SubscriptionGate(child: HomeScreen()),
      ),
    );
  }
}

// ───────────────────────── أدوات مساعدة ─────────────────────────

const Color kBlue = Color(0xFF1B7FF2);
const Color kBlueDark = Color(0xFF0F5FC2);

String _group3(String s) {
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

/// المدفوع فعلياً للفاتورة = وقت الإصدار + ما سُدّد لاحقاً بسندات
double invPaid(Map<String, dynamic> inv) =>
    _n(inv['paid']) + _n(inv['settled']);

/// رقم بفواصل الآلاف: 12,000 أو 1,234.50
String _money(num v) {
  final neg = v < -0.004;
  final a = v.abs().toDouble();
  final fixed = a == a.roundToDouble() ? a.toInt().toString() : a.toStringAsFixed(2);
  final parts = fixed.split('.');
  return '${neg ? '-' : ''}${_group3(parts[0])}${parts.length > 1 ? '.${parts[1]}' : ''}';
}

/// يحدد بداية ونهاية الفترة: all / today / month / custom
(String, String) periodRange(String kind, String from, String to) {
  final now = DateTime.now();
  final today = DateTime.now().toString().split(' ').first;
  switch (kind) {
    case 'today':
      return (today, today);
    case 'month':
      return (DateTime(now.year, now.month, 1).toString().split(' ').first, today);
    case 'custom':
      return (from, to);
    default:
      return ('0000-01-01', '9999-12-31');
  }
}

bool periodHas(String kind, String from, String to, String d) {
  final r = periodRange(kind, from, to);
  return d.compareTo(r.$1) >= 0 && d.compareTo(r.$2) <= 0;
}

/// شريط الفترة: الكل | اليوم | هذا الشهر | مخصص
class PeriodBar extends StatelessWidget {
  final String kind;
  final String from;
  final String to;
  final void Function(String kind, String from, String to) onChanged;

  const PeriodBar({
    super.key,
    required this.kind,
    required this.from,
    required this.to,
    required this.onChanged,
  });

  Future<void> _custom(BuildContext context) async {
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      initialDateRange: DateTimeRange(
        start: DateTime.tryParse(from) ?? DateTime.now(),
        end: DateTime.tryParse(to) ?? DateTime.now(),
      ),
    );
    if (r == null) return;
    onChanged('custom', r.start.toString().split(' ').first,
        r.end.toString().split(' ').first);
  }

  @override
  Widget build(BuildContext context) {
    Widget cell(String k, String label) {
      final sel = kind == k;
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () =>
                k == 'custom' ? _custom(context) : onChanged(k, from, to),
            child: Container(
              height: 46,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: sel ? kBlue : Colors.white,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                    color: sel ? kBlue : const Color(0xFFD5D9E0), width: 1.4),
              ),
              child: Text(label,
                  style: TextStyle(
                      color: sel ? Colors.white : kBlue, fontSize: 15)),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 12, 8, 4),
      child: Column(children: [
        Row(children: [
          cell('all', tr('الكل', 'All')),
          cell('today', tr('اليوم', 'Today')),
          cell('month', tr('هذا الشهر', 'This month')),
          cell('custom', tr('مخصص', 'Custom')),
        ]),
        if (kind == 'custom')
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(tr('من $from إلى $to', 'From $from to $to'),
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ),
      ]),
    );
  }
}

/// تبويبات أفقية (مثل الفيديو): الكل | الزبائن | ...
class BlueTabs extends StatelessWidget {
  final List<(String, String)> items;
  final String selected;
  final ValueChanged<String> onChanged;

  const BlueTabs({
    super.key,
    required this.items,
    required this.selected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
      child: Row(children: [
        for (final it in items)
          Expanded(
            child: InkWell(
              onTap: () => onChanged(it.$1),
              child: Container(
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: selected == it.$1 ? kBlue : Colors.white,
                  border: Border.all(color: kBlue, width: 0.8),
                ),
                child: Text(it.$2,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 13,
                        color: selected == it.$1 ? Colors.white : kBlue,
                        fontWeight: FontWeight.w600)),
              ),
            ),
          ),
      ]),
    );
  }
}

/// صفحة نموذج كاملة: شريط أزرق + حقول + زر «حفظ وإنهاء» أسفل الشاشة
class FormShell extends StatelessWidget {
  final String title;
  final List<Widget> children;
  final VoidCallback onSave;
  final String saveLabel;
  final List<Widget>? actions;

  FormShell({
    super.key,
    required this.title,
    required this.children,
    required this.onSave,
    this.saveLabel = tr('حفظ وإنهاء', 'Save and finish'),
    this.actions,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title), actions: actions),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
        children: children,
      ),
      bottomNavigationBar: Material(
        color: kBlue,
        child: SafeArea(
          top: false,
          child: InkWell(
            onTap: onSave,
            child: SizedBox(
              height: 54,
              width: double.infinity,
              child: Center(
                child: Text(saveLabel,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.bold)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// قسم داخل النموذج بعنوان أزرق
class FormSection extends StatelessWidget {
  final String title;
  final List<Widget> children;

  const FormSection({super.key, required this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: kBlue),
      ),
      child: Column(children: [
        Container(
          width: double.infinity,
          color: kBlue,
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text(title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.bold)),
        ),
        Padding(
          padding: const EdgeInsets.all(8),
          child: Column(children: children),
        ),
      ]),
    );
  }
}

/// صف حقل: الاسم على اليمين والحقل بإطار أزرق
class FieldRow extends StatelessWidget {
  final String label;
  final Widget child;

  const FieldRow({super.key, required this.label, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      constraints: const BoxConstraints(minHeight: 46),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: kBlue.withValues(alpha: 0.7)),
      ),
      child: Row(children: [
        Container(
          width: 104,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
          color: const Color(0xFFF1F3F6),
          child: Text(label,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: child,
          ),
        ),
      ]),
    );
  }
}

/// حقل نصي داخل FieldRow
Widget tfRow(
  String label,
  TextEditingController c, {
  TextInputType? keyboard,
  String? hint,
  Widget? suffix,
  bool readOnly = false,
  VoidCallback? onTap,
  bool obscure = false,
  ValueChanged<String>? onChanged,
  int? maxLines = 1,
  bool autofocus = false,
}) {
  return FieldRow(
    label: label,
    child: TextField(
      controller: c,
      keyboardType: keyboard,
      readOnly: readOnly,
      onTap: onTap,
      obscureText: obscure,
      onChanged: onChanged,
      maxLines: maxLines,
      autofocus: autofocus,
      decoration: InputDecoration(
        hintText: hint,
        border: InputBorder.none,
        isDense: true,
        suffixIcon: suffix,
      ),
    ),
  );
}

/// قائمة اختيار مع بحث: تعيد العنصر المختار أو null
Future<Map<String, dynamic>?> pickFromList(
  BuildContext context, {
  required String title,
  required List<Map<String, dynamic>> list,
  required String Function(Map<String, dynamic>) titleOf,
  String Function(Map<String, dynamic>)? subtitleOf,
}) {
  final q = TextEditingController();
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) {
        final t = q.text.trim().toLowerCase();
        final res = list.where((e) {
          if (t.isEmpty) return true;
          return titleOf(e).toLowerCase().contains(t) ||
              (subtitleOf?.call(e) ?? '').toLowerCase().contains(t);
        }).toList();
        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: double.maxFinite,
            height: 380,
            child: Column(children: [
              TextField(
                controller: q,
                autofocus: true,
                onChanged: (_) => setD(() {}),
                decoration: InputDecoration(
                  hintText: tr('ابحث...', 'Search...'),
                  prefixIcon: Icon(Icons.search),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: res.isEmpty
                    ? Center(child: Text(tr('لا توجد نتائج', 'No results')))
                    : ListView.builder(
                        itemCount: res.length,
                        itemBuilder: (c, i) => ListTile(
                          dense: true,
                          title: Text(titleOf(res[i])),
                          subtitle: subtitleOf == null
                              ? null
                              : Text(subtitleOf(res[i])),
                          onTap: () => Navigator.pop(ctx, res[i]),
                        ),
                      ),
              ),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('إلغاء', 'Cancel'))),
          ],
        );
      },
    ),
  );
}

/// شاشة الاستعلام عن السعر (باركود أو اسم المادة)
class PriceCheckPage extends StatefulWidget {
  final List<Map<String, dynamic>> items;
  final double Function(int id) stockOf;
  final String shopName;
  const PriceCheckPage({
    super.key,
    required this.items,
    required this.stockOf,
    required this.shopName,
  });

  @override
  State<PriceCheckPage> createState() => _PriceCheckPageState();
}

class _PriceCheckPageState extends State<PriceCheckPage> {
  final _bar = TextEditingController();
  final _name = TextEditingController();
  final _barFocus = FocusNode();
  Map<String, dynamic>? _item;
  String _msg = '';

  @override
  void dispose() {
    _bar.dispose();
    _name.dispose();
    _barFocus.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _matches(String q) {
    final t = q.trim().toLowerCase();
    if (t.isEmpty) return [];
    return widget.items
        .where((it) =>
            it['name'].toString().toLowerCase().contains(t) ||
            (it['barcode'] ?? '').toString().toLowerCase().contains(t))
        .toList();
  }

  void _show(Map<String, dynamic>? it, {String msg = ''}) {
    setState(() {
      _item = it;
      _msg = msg;
    });
  }

  void _byBarcode(String code) {
    final c = code.trim();
    if (c.isEmpty) return;
    final i = widget.items.indexWhere((x) => (x['barcode'] ?? '').toString() == c);
    if (i == -1) {
      _show(null, msg: tr('لا توجد مادة بهذا الباركود', 'No item with this barcode'));
    } else {
      _name.clear();
      _show(widget.items[i]);
    }
  }

  void _byName() {
    final m = _matches(_name.text);
    if (m.isEmpty) {
      if (_name.text.trim().isNotEmpty) _show(null, msg: tr('لا توجد مادة مطابقة', 'No matching item'));
    } else if (m.length == 1) {
      _show(m.first);
    } else {
      _pickFromMatches(m);
    }
  }

  Future<void> _pickFromMatches(List<Map<String, dynamic>> list) async {
    final it = await pickFromList(
      context,
      title: tr('اختيار المادة', 'Select item'),
      list: list,
      titleOf: (i) => i['name'].toString(),
      subtitleOf: (i) => (i['barcode'] ?? '').toString(),
    );
    if (it != null) {
      _name.text = it['name'].toString();
      _show(it);
    }
  }

  Future<void> _scan() async {
    final c = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => BarcodeScannerPage(
            title: tr('مسح باركود المادة', 'Scan item barcode'), single: true),
      ),
    );
    if (c != null) {
      _bar.text = c;
      _byBarcode(c);
    }
  }

  InputDecoration _dec(String hint, {Widget? prefix, Widget? suffix}) =>
      InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(color: Color(0xFF9AA0A6)),
        prefixIcon: prefix,
        suffixIcon: suffix,
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.symmetric(vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: Color(0xFFD5D9E0)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: Color(0xFFD5D9E0)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: kBlue, width: 1.8),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final it = _item;
    final hasText = _name.text.isNotEmpty;
    final List<Map<String, dynamic>> sugg = hasText && it == null
        ? _matches(_name.text).take(5).toList()
        : <Map<String, dynamic>>[];
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFFF3F5F9),
        appBar: AppBar(
          backgroundColor: kBlue,
          foregroundColor: Colors.white,
          elevation: 2,
          title: Text(widget.shopName),
        ),
        body: ListView(
          children: [
            Container(
              color: kBlue,
              height: 150,
              alignment: Alignment.center,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.cloud_outlined, color: Colors.white, size: 64),
                const SizedBox(height: 4),
                Text(widget.shopName,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1)),
              ]),
            ),
            Container(
              margin: const EdgeInsets.fromLTRB(14, 16, 14, 0),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: const Color(0xFFE3E6EC)),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr('الباركود', 'Barcode'),
                    style: TextStyle(color: Color(0xFF5F6368), fontSize: 14)),
                const SizedBox(height: 6),
                TextField(
                  controller: _bar,
                  focusNode: _barFocus,
                  textInputAction: TextInputAction.search,
                  onSubmitted: _byBarcode,
                  decoration: _dec(tr('الباركود', 'Barcode'),
                      prefix: const Icon(Icons.sell_outlined,
                          color: Color(0xFF8A8F98)),
                      suffix: IconButton(
                          icon: const Icon(Icons.qr_code_scanner, color: kBlue),
                          onPressed: _scan)),
                ),
                const SizedBox(height: 14),
                Text(tr('أدخل اسم المادة', 'Enter the item name'),
                    style: TextStyle(color: Color(0xFF5F6368), fontSize: 14)),
                const SizedBox(height: 6),
                TextField(
                  controller: _name,
                  textInputAction: TextInputAction.search,
                  onChanged: (_) => setState(() {
                    _item = null;
                    _msg = '';
                  }),
                  onSubmitted: (_) => _byName(),
                  decoration: _dec(tr('أدخل اسم المادة', 'Enter the item name'),
                      prefix: const Icon(Icons.search, color: Color(0xFF8A8F98)),
                      suffix: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                                icon: const Icon(Icons.keyboard_arrow_down,
                                    color: kBlue),
                                onPressed: () => _pickFromMatches(
                                    _name.text.trim().isEmpty
                                        ? widget.items
                                        : _matches(_name.text))),
                            IconButton(
                                icon: const Icon(Icons.search, color: kBlue),
                                onPressed: _byName),
                            IconButton(
                                icon: const Icon(Icons.close,
                                    color: Color(0xFF8A8F98)),
                                onPressed: () {
                                  _name.clear();
                                  _bar.clear();
                                  _show(null);
                                }),
                          ])),
                ),
                if (sugg.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(top: 6),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF7F7F7),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFE3E6EC)),
                    ),
                    child: Column(children: [
                      for (var i = 0; i < sugg.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        InkWell(
                          onTap: () {
                            _name.text = sugg[i]['name'].toString();
                            FocusScope.of(context).unfocus();
                            _show(sugg[i]);
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 11),
                            child: Align(
                                alignment: Alignment.centerRight,
                                child: Text(sugg[i]['name'].toString())),
                          ),
                        ),
                      ],
                    ]),
                  ),
              ]),
            ),
            const SizedBox(height: 22),
            if (it != null) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Text(it['name'].toString(),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 19, fontWeight: FontWeight.w600)),
              ),
              const SizedBox(height: 14),
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 14),
                padding: const EdgeInsets.symmetric(vertical: 22),
                decoration: BoxDecoration(
                  color: const Color(0xFFFCEAEA),
                  borderRadius: BorderRadius.circular(20),
                ),
                alignment: Alignment.center,
                child: Text(_fmt(_n(it['price'])),
                    style: const TextStyle(
                        color: Color(0xFFC62828),
                        fontSize: 44,
                        fontWeight: FontWeight.w600)),
              ),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(children: [
                  if (_n(it['wholesale']) > 0)
                    Expanded(
                        child: _info(tr('سعر الجملة', 'Wholesale price'), _fmt(_n(it['wholesale'])))),
                  if (_n(it['wholesale']) > 0) const SizedBox(width: 8),
                  Expanded(
                      child: _info(
                          tr('المتوفر', 'Available'),
                          '${_fmt(widget.stockOf((it['id'] as num).toInt()))} ${it['unit'] ?? ''}')),
                ]),
              ),
              const SizedBox(height: 14),
            ] else if (_msg.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Text(_msg,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: Color(0xFFC62828),
                        fontSize: 16,
                        fontWeight: FontWeight.w600)),
              ),
            Center(
              child: Container(
                width: 190,
                height: 190,
                margin: const EdgeInsets.only(top: 6, bottom: 24),
                decoration: BoxDecoration(
                  color: const Color(0xFFEAEEF4),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: const Icon(Icons.shopping_cart, color: kBlue, size: 130),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _info(String label, String value) => Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFE3E6EC)),
        ),
        child: Column(children: [
          Text(label,
              style: const TextStyle(color: Color(0xFF5F6368), fontSize: 12)),
          const SizedBox(height: 2),
          Text(value,
              style:
                  const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
        ]),
      );
}

/// قائمة كل الحسابات: جدول (الحساب | مدين/عليه | دائن/له) مع فلتر وإجمالي
class AccountsTablePage extends StatefulWidget {
  final List<Map<String, dynamic>> accounts;
  final void Function(Map<String, dynamic> acc) onOpen;
  const AccountsTablePage(
      {super.key, required this.accounts, required this.onOpen});

  @override
  State<AccountsTablePage> createState() => _AccountsTablePageState();
}

class _AccountsTablePageState extends State<AccountsTablePage> {
  String _f = 'all';
  bool _searching = false;
  final _q = TextEditingController();

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  /// (مدين، دائن) حسب نوع الحساب وإشارة الرصيد
  (double, double) _sides(Map<String, dynamic> a) {
    final b = _n(a['balance']);
    final debitNature = a['type'] == 'أصول' || a['type'] == 'مصروفات';
    final positiveDebit = debitNature ? b >= 0 : b < 0;
    final v = b.abs();
    return positiveDebit ? (v, 0.0) : (0.0, v);
  }

  Widget _radio(String k, String label) {
    final sel = _f == k;
    return InkWell(
      onTap: () => setState(() => _f = k),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(sel ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              color: kBlue, size: 30),
          const SizedBox(width: 6),
          Text(label, style: const TextStyle(fontSize: 16)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.text.trim();
    final list = widget.accounts.where((a) {
      if (_f == 'customer' && a['party'] != 'customer') return false;
      if (_f == 'supplier' && a['party'] != 'supplier') return false;
      if (q.isNotEmpty &&
          !a['name'].toString().contains(q) &&
          !a['code'].toString().contains(q)) {
        return false;
      }
      return true;
    }).toList();
    var totD = 0.0, totC = 0.0;
    for (final a in list) {
      final s = _sides(a);
      totD += s.$1;
      totC += s.$2;
    }
    const head = Color(0xFFE3F0FF);
    const hc = Color(0xFF0D5FB8);
    const line = BorderSide(color: Color(0xFFE3E6EC), width: 1.2);
    Widget cell(String t,
        {int flex = 1,
        Color? bg,
        Color? color,
        double size = 16,
        Alignment al = Alignment.center,
        bool vline = true}) {
      return Expanded(
        flex: flex,
        child: Container(
          alignment: al,
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
          decoration: BoxDecoration(
            color: bg ?? Colors.white,
            border: Border(
                bottom: line,
                left: vline ? line : BorderSide.none),
          ),
          child: Text(t, style: TextStyle(color: color, fontSize: size)),
        ),
      );
    }

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: Colors.white,
        appBar: AppBar(
          title: _searching
              ? TextField(
                  controller: _q,
                  autofocus: true,
                  style: const TextStyle(color: Colors.white, fontSize: 18),
                  cursorColor: Colors.white,
                  decoration: InputDecoration(
                      hintText: tr('بحث عن حساب', 'Search accounts'),
                      hintStyle: TextStyle(color: Colors.white70),
                      border: InputBorder.none),
                  onChanged: (_) => setState(() {}),
                )
              : Text(tr('قائمة كل الحسابات', 'All accounts list')),
          actions: [
            IconButton(
              icon: Icon(_searching ? Icons.close : Icons.search),
              onPressed: () => setState(() {
                _searching = !_searching;
                if (!_searching) _q.clear();
              }),
            ),
          ],
        ),
        body: Column(children: [
          Container(
            color: const Color(0xFFF3F5F9),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(children: [
              _radio('all', tr('كل الحسابات', 'All accounts')),
              _radio('customer', tr('الزبائن فقط', 'Customers only')),
              _radio('supplier', tr('الموردون فقط', 'Suppliers only')),
            ]),
          ),
          Row(children: [
            cell('', flex: 2, bg: head),
            Expanded(
              flex: 2,
              child: Container(
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(vertical: 8),
                color: head,
                child: Text(tr('نوع الحركة', 'Movement type'),
                    style: TextStyle(color: hc, fontSize: 16)),
              ),
            ),
          ]),
          Row(children: [
            cell(tr('الحساب', 'Account'), flex: 2, bg: head, color: hc),
            cell(tr('مدين / عليه', 'Debit / owed by'), bg: head, color: hc),
            cell(tr('دائن / له', 'Credit / owed to'), bg: head, color: hc),
          ]),
          Expanded(
            child: list.isEmpty
                ? Center(child: Text(tr('لا توجد حسابات', 'No accounts')))
                : ListView.builder(
                    itemCount: list.length,
                    itemBuilder: (c, i) {
                      final a = list[i];
                      final sd = _sides(a);
                      return InkWell(
                        onTap: () => widget.onOpen(a),
                        child: IntrinsicHeight(
                          child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                cell(a['name'].toString(), flex: 2),
                                cell(_money(sd.$1)),
                                cell(_money(sd.$2), vline: false),
                              ]),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Row(children: [
              cell(tr('إجمالي', 'Total'), flex: 2, bg: head, color: hc, size: 15),
              cell(_money(totD), bg: head, color: hc, size: 15),
              cell(_money(totC), bg: head, color: hc, size: 15, vline: false),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// عقدة في شجرة الحسابات
class TreeNode {
  final String label;
  final Map<String, dynamic>? acc;
  double? amount;
  final List<TreeNode> children;
  TreeNode(this.label, {this.acc, this.amount, List<TreeNode>? children})
      : children = children ?? [];
}

/// شاشة شجرة الحسابات (توسيع / طي)
class AccountsTreePage extends StatefulWidget {
  final TreeNode root;
  final void Function(Map<String, dynamic> acc) onOpen;
  const AccountsTreePage({super.key, required this.root, required this.onOpen});

  @override
  State<AccountsTreePage> createState() => _AccountsTreePageState();
}

class _AccountsTreePageState extends State<AccountsTreePage> {
  final Set<TreeNode> _open = {};

  void _collect(TreeNode n, Set<TreeNode> out) {
    if (n.children.isNotEmpty) out.add(n);
    for (final c in n.children) {
      _collect(c, out);
    }
  }

  bool get _allOpen {
    final all = <TreeNode>{};
    _collect(widget.root, all);
    return all.every(_open.contains);
  }

  @override
  void initState() {
    super.initState();
    _open.add(widget.root);
  }

  List<Widget> _rows(TreeNode n, int depth) {
    final hasKids = n.children.isNotEmpty;
    final open = _open.contains(n);
    final out = <Widget>[
      InkWell(
        onTap: () {
          if (hasKids) {
            setState(() => open ? _open.remove(n) : _open.add(n));
          } else if (n.acc != null) {
            widget.onOpen(n.acc!);
          }
        },
        child: Container(
          padding: EdgeInsetsDirectional.only(
              start: 12.0 + depth * 20, end: 14, top: 14, bottom: 14),
          child: Row(children: [
            SizedBox(
              width: 24,
              child: Text(hasKids ? (open ? '-' : '+') : '',
                  style: const TextStyle(
                      fontSize: 20, fontWeight: FontWeight.w500)),
            ),
            Expanded(
              child: Text(n.label,
                  style: TextStyle(
                      fontSize: 17,
                      color: const Color(0xFF3C4043),
                      fontWeight:
                          depth <= 1 ? FontWeight.w600 : FontWeight.normal)),
            ),
            if (n.amount != null && (n.acc != null || n.amount!.abs() > 0.004))
              Text(_money(n.amount!),
                  style: const TextStyle(
                      fontSize: 14, color: Color(0xFF5F6368))),
          ]),
        ),
      ),
    ];
    if (hasKids && open) {
      for (final c in n.children) {
        out.addAll(_rows(c, depth + 1));
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFFF3F5F9),
        appBar: AppBar(
          title: Text(tr('شجرة الحسابات', 'Chart of accounts')),
          actions: [
            TextButton(
              onPressed: () => setState(() {
                if (_allOpen) {
                  _open
                    ..clear()
                    ..add(widget.root);
                } else {
                  _collect(widget.root, _open);
                }
              }),
              child: Text(_allOpen ? tr('طي الكل', 'Collapse all') : tr('توسيع الكل', 'Expand all'),
                  style: const TextStyle(color: Colors.white, fontSize: 16)),
            ),
          ],
        ),
        body: ListView(children: _rows(widget.root, 0)),
      ),
    );
  }
}

/// زر مربع بأيقونة (شاشة رئيسية)
class HomeTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? colorOrNull;
  final bool soft; // أيقونة داخل دائرة فاتحة وإطار رمادي ناعم

  const HomeTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    Color? color,
    this.soft = true,
  }) : colorOrNull = color;

  @override
  Widget build(BuildContext context) {
    final color = colorOrNull ?? _SectionColor.of(context);
    if (soft) {
      return InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          height: 106,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFE2E8F0)),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: color.withValues(alpha: 0.12),
                ),
                child: Icon(icon, size: 22, color: color),
              ),
              const SizedBox(height: 8),
              Text(label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 13.5, color: Color(0xFF1E293B))),
            ],
          ),
        ),
      );
    }
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        height: 92,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color, width: 1.2),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 34, color: color),
            const SizedBox(height: 6),
            Text(label,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.black87)),
          ],
        ),
      ),
    );
  }
}

/// خيار فرعي داخل بطاقة قسم في القائمة الجانبية
const Color _kNavy = Color(0xFF1E3A8A);
const Color _kGreen = Color(0xFF108A54);
const Color _kOrange = Color(0xFFD97706);

/// ألوان الأيقونة (الأمامية، الخلفية) حسب نوع العملية
(Color, Color) _hc(String label) {
  if (label.contains('مرتجع') ||
      label.contains('الديون') ||
      label.contains('المستحقات') ||
      label.contains('الأقساط') ||
      label.contains('أعمار')) {
    return (_kOrange, const Color(0xFFFFF7ED));
  }
  if (label.contains('مبيعات') ||
      label.contains('سند') ||
      label.contains('السندات') ||
      label.contains('الصناديق') ||
      label.contains('المصاريف')) {
    return (_kGreen, const Color(0xFFECFDF5));
  }
  return (_kNavy, const Color(0xFFEEF2FF));
}

(Color, Color) _toneColors(int? tone, String label) {
  switch (tone) {
    case 0:
      return (_kNavy, const Color(0xFFEEF2FF));
    case 1:
      return (_kGreen, const Color(0xFFECFDF5));
    case 2:
      return (_kOrange, const Color(0xFFFFF7ED));
    default:
      return _hc(label);
  }
}

const List<BoxShadow> _kSoftShadow = [
  BoxShadow(color: Color(0x14000000), blurRadius: 12, offset: Offset(0, 3)),
];

/// بطاقة أفقية: أيقونة داخل مربع فاتح، عنوان، وسهم صغير
class _RowCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? subtitle;
  final VoidCallback onTap;
  final Color? fg;
  final Color? bg;
  final int? tone; // 0 كحلي | 1 أخضر | 2 برتقالي
  const _RowCard({
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.fg,
    this.bg,
    this.tone,
  });

  @override
  Widget build(BuildContext context) {
    final c = _toneColors(tone, label);
    final f = fg ?? c.$1;
    final b = bg ?? c.$2;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              boxShadow: _kSoftShadow,
            ),
            child: Row(children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                    color: b, borderRadius: BorderRadius.circular(12)),
                child: Icon(icon, color: f, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF1E293B))),
                    if (subtitle != null && subtitle!.isNotEmpty)
                      Text(subtitle!,
                          style: const TextStyle(
                              fontSize: 12, color: Color(0xFF64748B))),
                  ],
                ),
              ),
              Icon(
                  Directionality.of(context) == TextDirection.rtl
                      ? Icons.chevron_left
                      : Icons.chevron_right,
                  color: Colors.grey.shade500,
                  size: 24),
            ]),
          ),
        ),
      ),
    );
  }
}

/// مربع صغير للوصول السريع
class _QuickTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final int? tone;
  const _QuickTile(
      {required this.icon,
      required this.label,
      required this.onTap,
      this.tone});

  @override
  Widget build(BuildContext context) {
    final c = _toneColors(tone, label);
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          height: 92,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            boxShadow: _kSoftShadow,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                    color: c.$2, borderRadius: BorderRadius.circular(12)),
                child: Icon(icon, color: c.$1, size: 23),
              ),
              const SizedBox(height: 7),
              Text(label,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 11.5,
                      height: 1.2,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF334155))),
            ],
          ),
        ),
      ),
    );
  }
}

class _DrawerOpt {
  final String label;
  final VoidCallback fn;
  final Color? color;
  const _DrawerOpt(this.label, this.fn, {this.color});
}

/// لون القسم (يرثه HomeTile إن لم يحدد لوناً)
class _SectionColor extends InheritedWidget {
  final Color color;
  const _SectionColor({required this.color, required super.child});
  static Color of(BuildContext c) =>
      c.dependOnInheritedWidgetOfExactType<_SectionColor>()?.color ?? kBlue;
  @override
  bool updateShouldNotify(_SectionColor o) => o.color != color;
}

/// قسم: بطاقة بيضاء مدورة، عنوان مع أيقونة، وأزرار بدوائر ملونة في عمودين
class BlueSection extends StatelessWidget {
  final String title;
  final List<Widget> tiles;

  const BlueSection({super.key, required this.title, required this.tiles});

  static (IconData, Color) _style(String t) {
    if (t.contains('استعراض')) return (Icons.list_alt, const Color(0xFF0284C7));
    if (t.contains('المواد')) return (Icons.inventory_2_outlined, const Color(0xFF4F46E5));
    if (t.contains('الاستعلام')) return (Icons.search, const Color(0xFF0284C7));
    if (t.contains('الحسابات')) return (Icons.groups_outlined, const Color(0xFF0284C7));
    if (t.contains('الديون')) return (Icons.account_balance_wallet_outlined, const Color(0xFFD97706));
    if (t.contains('التقارير')) return (Icons.bar_chart, const Color(0xFFB85C00));
    return (Icons.settings_outlined, const Color(0xFF0D5FB8));
  }

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < tiles.length; i += 2) {
      rows.add(Padding(
        padding: EdgeInsets.only(bottom: i + 2 < tiles.length ? 8 : 0),
        child: Row(children: [
          Expanded(child: tiles[i]),
          const SizedBox(width: 8),
          Expanded(
              child: i + 1 < tiles.length ? tiles[i + 1] : const SizedBox()),
        ]),
      ));
    }
    final st = _style(title);
    return _SectionColor(
      color: st.$2,
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
            child: Row(children: [
              Icon(st.$1, color: st.$2, size: 26),
              const SizedBox(width: 8),
              Expanded(
                child: Text(title,
                    style: const TextStyle(
                        color: Color(0xFF1E293B),
                        fontSize: 16,
                        fontWeight: FontWeight.w600)),
              ),
            ]),
          ),
          Column(children: rows),
        ]),
      ),
    );
  }
}


String _fmt(num q) {
  final d = q.toDouble();
  return d == d.roundToDouble() ? d.toInt().toString() : d.toStringAsFixed(2);
}

double _n(dynamic v) => v == null ? 0.0 : (v as num).toDouble();

double _r2(double x) => (x * 100).roundToDouble() / 100;

/// يُبقي من النص الحروف المسموحة فقط.
String _keepChars(String s, String allowed) =>
    s.split('').where(allowed.contains).join();

String _today() => DateTime.now().toString().split(' ').first;

double _parse(String s) =>
    double.tryParse(s.trim().replaceAll(',', '.')) ?? 0.0;

const String kCash = '1101';
const String kOpening = '3101'; // أرصدة افتتاحية (رأس المال)
const String kTax = '2201';
const String kSales = '4101';
const String kExpenses = '5101';
const String kInventory = '1301'; // المخزون
const String kCogs = '5201'; // تكلفة البضاعة المباعة
const String kCashDiff = '5190'; // عجز وزيادة الصندوق


/// تسمية نوع الفاتورة بالعربية.
/// نص حسب لغة التطبيق (للأماكن التي لا يتوفر فيها context)
String tr(String ar, String en) => isArabicLang() ? ar : en;

/// ترجمة عرض نوع الفاتورة فقط (القيمة المخزنة SALE/PURCHASE... لا تتغير)
String invTypeLabel(String t) {
  final ar = isArabicLang();
  return {
        'SALE': ar ? 'مبيعات' : 'Sales',
        'PURCHASE': ar ? 'مشتريات' : 'Purchases',
        'SALE_RETURN': ar ? 'مرتجع مبيعات' : 'Sales return',
        'PURCHASE_RETURN': ar ? 'مرتجع مشتريات' : 'Purchase return',
      }[t] ??
      t;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  int _tabIndex = 0;
  int _nav = 0; // التبويب السفلي: 0 الرئيسية | 1 الحسابات | 2 المزيد

  List<Map<String, dynamic>> _accounts = _defaultAccounts();
  List<Map<String, dynamic>> _transactions = [];
  List<Map<String, dynamic>> _warehouses = _defaultWarehouses();
  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>> _invoices = [];
  List<Map<String, dynamic>> _moves = []; // جرد وتحويلات
  Map<String, double> _stock = {}; // المفتاح: "رقم_المخزن:رقم_الصنف"
  double _taxRate = 16.0;
  int _invoiceCounter = 0;
  String _shopName = 'برنامج حِسبة - للمحاسبة والمبيعات';

  // القيود المزدوجة والمستخدمون والفترات المقفلة
  List<Map<String, dynamic>> _journal = [];
  List<Map<String, dynamic>> _users = [];
  Map<String, dynamic>? _currentUser;
  int _ledgerVersion = 2;
  String _closedDate = ''; // آخر تاريخ مقفل (تُمنع الحركات فيه وقبله)
  String _waCountry = ''; // رمز الدولة لأرقام واتساب
  String _pinHash = ''; // الرقم السري للتطبيق (مُشفَّر)
  List<Map<String, dynamic>> _closings = []; // إغلاقات اليوم
  bool _pinShowing = false;
  bool _bioEnabled = false; // فتح التطبيق بالبصمة
  final LocalAuthentication _auth = LocalAuthentication();
  DateTime? _pausedAt;
  String _bioUser = ''; // المدير المرتبط بالبصمة
  String _bkFreq = 'weekly'; // off / daily / weekly
  String _bkLast = ''; // تاريخ آخر نسخة احتياطية
  String _printFmt = 'a4'; // a4 / 80
  String _rcFooter = tr('نسخة مرخصة', 'Licensed copy');
  String _rcAddress = '';
  String _rcPhone = '';
  String _logoB64 = '';
  List<Map<String, dynamic>> _installments = [];
  bool _bkAsking = false;
  List<String> _groups = []; // مجموعات الزبائن والموردين والأصناف
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  String _accKind = 'all'; // all / customer / supplier / cash / pl
  // الشركات (كل شركة ببيانات مستقلة). المعرّف الفارغ = الشركة الأولى (بيانات قديمة)
  List<Map<String, dynamic>> _companies = [];
  String _coId = '';
  bool _bioPassed = false;
  String _syncCo = '';
  String get _coPrefix => _coId.isEmpty ? '' : 'co${_coId}_';
  String _k(String key) => '$_coPrefix$key';
  static const List<String> _coKeys = [
    'accounts_data',
    'transactions_data',
    'warehouses_data',
    'items_data',
    'invoices_data',
    'stock_data',
    'moves_data',
    'tax_rate',
    'invoice_counter',
    'shop_name',
    'journal_data',
    'users_data',
    'closed_date',
    'ledger_version',
    'exp_cats',
    'wa_country',
    'cash_closings',
    'groups_data',
    'installments_data',
    'allow_neg_stock',
  ];
  String _invPeriod = 'all';
  String _invFrom = _today();
  String _invTo = _today();
  String _invTypeFilter = 'SALE';
  bool _allowNegStock = true; // السماح بالبيع قبل إدخال فاتورة الشراء
  String _accGroupFilter = '';
  String _itemGroupFilter = '';

  // المزامنة بين الأجهزة (Supabase)
  bool _syncOn = false;
  String _syncUrl = '';
  String _syncKey = '';
  String _syncEmail = '';
  String _syncPass = '';
  int _syncVer = 0; // آخر إصدار سحابي متفق عليه
  bool _syncDirty = false; // تعديلات محلية لم تُرفع
  bool _syncBusy = false;
  bool _syncApplying = false;
  bool _syncAsking = false;
  String _syncLast = '';
  String _syncStatusText = '';
  String? _syncToken;
  DateTime? _syncTokenExp;
  String _syncUid = ''; // معرّف حساب السحابة (user_id)
  bool _cloudOwner = false; // هل الحساب الحالي هو المالك
  String _acctSubText = ''; // حالة اشتراك الحساب
  static const String _dashUrl =
      'https://mohamed82y.github.io/hisba/tools/owner_dashboard.html';
  Timer? _syncTimer;
  Timer? _syncDebounce;

  final _itemSearch = TextEditingController();
  final _invSearch = TextEditingController();
  final _accSearch = TextEditingController();

  static List<Map<String, dynamic>> _defaultAccounts() => [
        {
          'code': '1101',
          'name': 'الصندوق الرئيسي',
          'type': 'أصول',
          'balance': 0.0
        },
        {
          'code': '1201',
          'name': 'الزبائن (الذمم المدينة)',
          'type': 'أصول',
          'balance': 0.0
        },
        {
          'code': '2101',
          'name': 'الموردون (الذمم الدائنة)',
          'type': 'خصوم',
          'balance': 0.0
        },
        {
          'code': '2201',
          'name': 'ضريبة القيمة المضافة',
          'type': 'خصوم',
          'balance': 0.0
        },
        {'code': '4101', 'name': 'المبيعات', 'type': 'إيرادات', 'balance': 0.0},
        {
          'code': '5101',
          'name': 'المصروفات',
          'type': 'مصروفات',
          'balance': 0.0
        },
        {'code': '1301', 'name': 'المخزون', 'type': 'أصول', 'balance': 0.0},
        {
          'code': '5190',
          'name': 'عجز وزيادة الصندوق',
          'type': 'مصروفات',
          'balance': 0.0
        },
        {
          'code': '5201',
          'name': 'تكلفة البضاعة المباعة',
          'type': 'مصروفات',
          'balance': 0.0
        },
      ];

  static List<Map<String, dynamic>> _defaultWarehouses() => [
        {'id': 1, 'name': 'المخزن الرئيسي'},
      ];

  int _newId() => DateTime.now().microsecondsSinceEpoch;

  String _key(int wid, int iid) => '$wid:$iid';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadData();
    _syncTimer =
        Timer.periodic(const Duration(seconds: 25), (_) => _syncTick());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _pausedAt = DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final at = _pausedAt;
      _pausedAt = null;
      _syncTick();
      if (_pinHash.isNotEmpty &&
          at != null &&
          DateTime.now().difference(at).inSeconds > 30) {
        _pinGate();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _syncTimer?.cancel();
    _syncDebounce?.cancel();
    _itemSearch.dispose();
    _invSearch.dispose();
    _accSearch.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _decodeList(String s) => (jsonDecode(s) as List)
      .map((e) => Map<String, dynamic>.from(e as Map))
      .toList();

  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();
    final reg = prefs.getString('companies');
    var cur = prefs.getString('current_co') ?? '';
    var comps = reg != null ? _decodeList(reg) : <Map<String, dynamic>>[];
    if (comps.isEmpty) {
      final nm = prefs.getString('shop_name');
      comps = [
        {
          'id': '',
          'name': (nm != null && nm.isNotEmpty) ? nm : 'برنامج حِسبة - للمحاسبة والمبيعات'
        }
      ];
    }
    for (final c in comps) {
      if (c['name'] == 'برنامج محمد المحاسب') {
        c['name'] = 'برنامج حِسبة - للمحاسبة والمبيعات';
      }
    }
    if (!comps.any((c) => c['id'].toString() == cur)) {
      cur = comps.first['id'].toString();
    }
    final pin = prefs.getString('app_pin');
    final bio = prefs.getBool('app_bio');
    final bioUser = prefs.getString('bio_user');
    final bkFreq = prefs.getString('bk_freq');
    final bkLast = prefs.getString('bk_last');
    final pFmt = prefs.getString('print_fmt');
    final rFoot = prefs.getString('rc_footer');
    final rAddr = prefs.getString('rc_addr');
    final rPhone = prefs.getString('rc_phone');
    final logo64 = prefs.getString('shop_logo') ?? '';
    final sOn = prefs.getBool('sync_on') ?? false;
    final sOwner = prefs.getBool('sync_owner') ?? false;
    final sSub = prefs.getString('sync_sub') ?? '';
    final sEmail = prefs.getString('sync_email') ?? '';
    final sPass = prefs.getString('sync_pass') ?? '';
    final sVer = prefs.getInt('sync_ver') ?? 0;
    final sDirty = prefs.getBool('sync_dirty') ?? false;
    final sLast = prefs.getString('sync_last') ?? '';
    final sCo = prefs.getString('sync_co') ?? '';
    if (!mounted) return;
    setState(() {
      _companies = comps;
      _coId = cur;
      if (pin != null) _pinHash = pin;
      _bioEnabled = (bio ?? false) && _pinHash.isNotEmpty;
      if (bioUser != null) _bioUser = bioUser;
      if (bkFreq != null) _bkFreq = bkFreq;
      if (bkLast != null) _bkLast = bkLast;
      if (pFmt != null) _printFmt = pFmt;
      if (rFoot != null) _rcFooter = rFoot;
      if (rAddr != null) _rcAddress = rAddr;
      if (rPhone != null) _rcPhone = rPhone;
      _logoB64 = logo64;
      ExportService.shopLogo = logo64.isEmpty ? null : base64Decode(logo64);
      _syncOn = sOn && sEmail.isNotEmpty;
      _syncUrl = kSubUrl;
      _syncKey = kSubKey;
      _cloudOwner = sOwner;
      _acctSubText = sSub;
      _syncEmail = sEmail;
      _syncPass = sPass;
      _syncVer = sVer;
      _syncDirty = sDirty;
      _syncLast = sLast;
      _syncCo = sCo;
    });
    await _loadCompanyData();
    _pinGate(then: () => _afterPin());
  }

  /// يعيد بيانات الشركة الحالية في الذاكرة إلى الوضع الافتراضي.
  void _resetCompanyState() {
    _accounts = _defaultAccounts();
    _transactions = [];
    _warehouses = _defaultWarehouses();
    _items = [];
    _invoices = [];
    _moves = [];
    _stock = {};
    _taxRate = 16.0;
    _invoiceCounter = 0;
    _shopName = 'برنامج حِسبة - للمحاسبة والمبيعات';
    _journal = [];
    _users = [];
    _closedDate = '';
    _waCountry = '';
    _closings = [];
    _groups = [];
    _installments = [];
    _allowNegStock = true;
    _accGroupFilter = '';
    _itemGroupFilter = '';
    _ledgerVersion = 2;
  }

  /// يحمّل بيانات الشركة الحالية (حسب _coId).
  Future<void> _loadCompanyData() async {
    var migrated = false;
    final prefs = await SharedPreferences.getInstance();
    String? gs(String k) => prefs.getString(_k(k));
    final acc = gs('accounts_data');
    final trn = gs('transactions_data');
    final wh = gs('warehouses_data');
    final itm = gs('items_data');
    final inv = gs('invoices_data');
    final stk = gs('stock_data');
    final mv = gs('moves_data');
    final tax = prefs.getDouble(_k('tax_rate'));
    final cnt = prefs.getInt(_k('invoice_counter'));
    final shop = gs('shop_name');
    final jr = gs('journal_data');
    final usr = gs('users_data');
    final cls = gs('closed_date');
    final ledgerV = prefs.getInt(_k('ledger_version')) ?? 0;
    final expCats = prefs.getBool(_k('exp_cats')) ?? false;
    final wac = gs('wa_country');
    final cl = gs('cash_closings');
    final grp = gs('groups_data');
    final inst = gs('installments_data');
    final allowNeg = prefs.getBool(_k('allow_neg_stock'));
    if (!mounted) return;
    setState(() {
      _resetCompanyState();
      if (acc != null) _accounts = _decodeList(acc);
      for (final a in _accounts) {
        if (a['name'] == 'الزبائن (الذمم المدينة)') {
          a['name'] = 'الزبائن (الذمم المدينة)';
        }
      }
      if (trn != null) _transactions = _decodeList(trn);
      if (wh != null) _warehouses = _decodeList(wh);
      if (itm != null) _items = _decodeList(itm);
      if (inv != null) _invoices = _decodeList(inv);
      if (mv != null) _moves = _decodeList(mv);
      if (stk != null) {
        _stock = (jsonDecode(stk) as Map)
            .map((k, v) => MapEntry(k.toString(), (v as num).toDouble()));
      }
      if (tax != null) _taxRate = tax;
      if (shop != null && shop.isNotEmpty) {
          _shopName = shop == 'برنامج محمد المحاسب' ? 'برنامج حِسبة - للمحاسبة والمبيعات' : shop;
        }
      if (jr != null) _journal = _decodeList(jr);
      if (usr != null) {
        final ul = _decodeList(usr);
        if (ul.isNotEmpty) _users = ul;
      }
      if (cls != null) _closedDate = cls;
      if (wac != null) _waCountry = wac;
      if (cl != null) _closings = _decodeList(cl);
      if (allowNeg != null) _allowNegStock = allowNeg;
      if (grp != null) {
        _groups = (jsonDecode(grp) as List).map((e) => e.toString()).toList();
      }
      if (inst != null) _installments = _decodeList(inst);
      if (_users.isEmpty) {
        _users = [
          {'username': 'admin', 'pass': 'admin', 'role': 'مدير'}
        ];
      }
      _invoiceCounter = cnt ?? _invoices.length;
      _ensureDefaults();
      if (!expCats) {
        for (final d in _defaultExpenseCats()) {
          if (!_accounts.any((a) => a['code'] == d['code'])) _accounts.add(d);
        }
      }
      if (ledgerV < 2 && (_invoices.isNotEmpty || _transactions.isNotEmpty)) {
        _rebuildLedger(); // ترحيل البيانات القديمة إلى القيود المصحّحة
        migrated = true;
      } else {
        _backfillJournal();
      }
      _ledgerVersion = 2;
    });
    if (migrated) {
      await _saveData();
      _showMsg(tr('تم تحديث القيود والأرصدة تلقائياً للنظام الجديد', 'Entries and balances were updated automatically for the new system'));
    }
  }

  Future<void> _afterPin() async {
    if (_companies.length > 1) await _chooseCompany(startup: true);
    if (!mounted) return;
    if (_bioPassed && _currentUser == null) {
      final m = _bioManager();
      if (m != null) _loginAs(m);
    }
    _bioPassed = false;
    _loginGate();
  }

  Future<void> _saveCompanies() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('companies', jsonEncode(_companies));
    await prefs.setString('current_co', _coId);
  }

  Future<void> _switchCompany(String id) async {
    await _saveData();
    _syncDebounce?.cancel();
    setState(() {
      _coId = id;
      _currentUser = null;
      _tabIndex = 0;
      _nav = 0;
    });
    await _saveCompanies();
    await _loadCompanyData();
  }

  Future<void> _chooseCompany({bool startup = false}) async {
    if (!mounted) return;
    final id = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => CompanyChooserPage(
          companies: _companies,
          currentId: _coId,
          canCancel: !startup,
          onAdd: (name) async {
            final id = DateTime.now().millisecondsSinceEpoch.toString();
            _companies.add({'id': id, 'name': name});
            final prefs = await SharedPreferences.getInstance();
            await prefs.setString('co${id}_shop_name', name);
            await _saveCompanies();
          },
          onRename: (id, name) async {
            final i = _companies.indexWhere((c) => c['id'].toString() == id);
            if (i == -1) return;
            _companies[i]['name'] = name;
            if (id == _coId) {
              setState(() => _shopName = name);
              await _saveData();
            } else {
              final prefs = await SharedPreferences.getInstance();
              await prefs.setString('co${id}_shop_name', name);
            }
            await _saveCompanies();
          },
          onDelete: (id) async {
            if (id == _coId) {
              _showMsg(tr('لا يمكن حذف الشركة المفتوحة حالياً. افتح شركة أخرى ثم احذفها', 'Cannot delete the currently open company. Open another company then delete it'));
              return false;
            }
            if (_companies.length <= 1) return false;
            final prefs = await SharedPreferences.getInstance();
            await _clearCompanyPrefs(prefs, id);
            _companies.removeWhere((c) => c['id'].toString() == id);
            if (_syncCo == id) _syncOn = false;
            await _saveCompanies();
            return true;
          },
        ),
      ),
    );
    if (id != null && id != _coId) await _switchCompany(id);
  }

  Future<void> _clearCompanyPrefs(SharedPreferences prefs, String id) async {
    final pre = id.isEmpty ? '' : 'co${id}_';
    for (final k in _coKeys) {
      await prefs.remove('$pre$k');
    }
  }

  static List<Map<String, dynamic>> _defaultExpenseCats() => [
        for (final e in const [
          ['5102', 'إيجار'],
          ['5103', 'كهرباء وماء'],
          ['5104', 'رواتب وأجور'],
          ['5105', 'مواصلات ونقل'],
          ['5106', 'صيانة'],
          ['5107', 'اتصالات وإنترنت'],
          ['5108', 'مصروفات متنوعة'],
        ])
          {'code': e[0], 'name': e[1], 'type': 'مصروفات', 'balance': 0.0}
      ];

  void _ensureDefaults() {
    if (_warehouses.isEmpty) _warehouses = _defaultWarehouses();
    for (final d in _defaultAccounts()) {
      if (!_accounts.any((a) => a['code'] == d['code'])) _accounts.add(d);
    }
    if (!_accounts.any((a) => a['code'] == kTax)) {
      _accounts.add({
        'code': kTax,
        'name': 'ضريبة القيمة المضافة',
        'type': 'خصوم',
        'balance': 0.0
      });
    }
  }

  Future<void> _saveData() async {
    _syncMark();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_k('accounts_data'), jsonEncode(_accounts));
    await prefs.setString(_k('transactions_data'), jsonEncode(_transactions));
    await prefs.setString(_k('warehouses_data'), jsonEncode(_warehouses));
    await prefs.setString(_k('items_data'), jsonEncode(_items));
    await prefs.setString(_k('invoices_data'), jsonEncode(_invoices));
    await prefs.setString(_k('stock_data'), jsonEncode(_stock));
    await prefs.setString(_k('moves_data'), jsonEncode(_moves));
    await prefs.setDouble(_k('tax_rate'), _taxRate);
    await prefs.setInt(_k('invoice_counter'), _invoiceCounter);
    await prefs.setString(_k('shop_name'), _shopName);
    await prefs.setString(_k('journal_data'), jsonEncode(_journal));
    await prefs.setString(_k('users_data'), jsonEncode(_users));
    await prefs.setString(_k('closed_date'), _closedDate);
    await prefs.setInt(_k('ledger_version'), _ledgerVersion);
    await prefs.setBool(_k('exp_cats'), true);
    await prefs.setString(_k('wa_country'), _waCountry);
    await prefs.setString(_k('groups_data'), jsonEncode(_groups));
    await prefs.setString(_k('installments_data'), jsonEncode(_installments));
    await prefs.setBool(_k('allow_neg_stock'), _allowNegStock);
    await prefs.setString(_k('cash_closings'), jsonEncode(_closings));
    // إعدادات الجهاز (مشتركة بين الشركات)
    await prefs.setString('app_pin', _pinHash);
    await prefs.setBool('app_bio', _bioEnabled);
    await prefs.setString('bio_user', _bioUser);
    await prefs.setString('bk_freq', _bkFreq);
    await prefs.setString('bk_last', _bkLast);
    await prefs.setString('print_fmt', _printFmt);
    await prefs.setString('rc_footer', _rcFooter);
    await prefs.setString('rc_addr', _rcAddress);
    await prefs.setString('rc_phone', _rcPhone);
    // اسم الشركة في سجل الشركات
    final ci = _companies.indexWhere((c) => c['id'].toString() == _coId);
    if (ci != -1 && _companies[ci]['name'] != _shopName) {
      _companies[ci]['name'] = _shopName;
      await prefs.setString('companies', jsonEncode(_companies));
    }
  }

  void _showMsg(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _accName(String code) {
    final i = _accounts.indexWhere((a) => a['code'] == code);
    return i == -1 ? code : _accounts[i]['name'].toString();
  }

  String _accType(String code) {
    final i = _accounts.indexWhere((a) => a['code'] == code);
    return i == -1 ? '' : _accounts[i]['type'].toString();
  }

  double _accBalance(String code) {
    final i = _accounts.indexWhere((a) => a['code'] == code);
    return i == -1 ? 0.0 : _n(_accounts[i]['balance']);
  }

  String _whName(int id) {
    final i = _warehouses.indexWhere((w) => (w['id'] as num).toInt() == id);
    return i == -1 ? 'مخزن محذوف' : _warehouses[i]['name'].toString();
  }

  String _itemName(int id) {
    final i = _items.indexWhere((x) => (x['id'] as num).toInt() == id);
    return i == -1 ? 'صنف محذوف' : _items[i]['name'].toString();
  }

  String _itemUnit(int id) {
    final i = _items.indexWhere((x) => (x['id'] as num).toInt() == id);
    return i == -1 ? '' : _items[i]['unit'].toString();
  }

  /// الكمية المباعة (مبيعات - مرتجعات مبيعات)
  double _itemSoldQty(int iid) {
    var q = 0.0;
    for (final inv in _invoices) {
      final t = inv['type'];
      if (t != 'SALE' && t != 'SALE_RETURN') continue;
      for (final l in (inv['lines'] as List)) {
        if ((l['itemId'] as num).toInt() == iid) {
          q += _n(l['qty']) * (t == 'SALE' ? 1 : -1);
        }
      }
    }
    return q;
  }

  double _itemStockTotal(int iid) {
    double total = 0;
    _stock.forEach((k, v) {
      if (k.endsWith(':$iid')) total += v;
    });
    return total;
  }

  /// 0 = لا صلاحية، 1 = تنتهي قريباً (30 يوماً)، 2 = منتهية.
  int _expiryStatus(Map<String, dynamic> it) {
    final e = (it['expiry'] ?? '').toString();
    if (e.isEmpty) return 0;
    final d = DateTime.tryParse(e);
    if (d == null) return 0;
    final now = DateTime.now();
    final days = d.difference(DateTime(now.year, now.month, now.day)).inDays;
    if (days < 0) return 2;
    if (days <= 30) return 1;
    return 0;
  }

  String _expiryText(Map<String, dynamic> it) {
    final e = (it['expiry'] ?? '').toString();
    final d = DateTime.tryParse(e);
    if (d == null) return '';
    final now = DateTime.now();
    final days = d.difference(DateTime(now.year, now.month, now.day)).inDays;
    if (days < 0) return 'منتهي الصلاحية ($e)';
    if (days == 0) return 'ينتهي اليوم';
    return 'الصلاحية: $e (بعد $days يوم)';
  }

  bool _isLow(Map<String, dynamic> it) {
    final min = _n(it['minQty']);
    if (min <= 0) return false;
    return _itemStockTotal((it['id'] as num).toInt()) <= min;
  }

  void _bal(String? code, double d) {
    final i = _accounts.indexWhere((a) => a['code'] == code);
    if (i != -1) _accounts[i]['balance'] = _n(_accounts[i]['balance']) + d;
  }

  // ───────────────────────── القائمة (الإعدادات/التصدير/النسخ) ─────────────────────────

  // ───────────────────────── الصلاحيات وتسجيل الدخول ─────────────────────────

  bool _can(String action) {
    final r = _currentUser?['role']?.toString() ?? 'كاشير';
    if (r == 'مدير') return true;
    if (r == 'محاسب') {
      return !const ['delete', 'reset', 'restore', 'users', 'period']
          .contains(action);
    }
    return const ['view', 'invoice', 'voucher'].contains(action);
  }

  void _requirePerm(String action, VoidCallback fn) {
    if (_can(action)) {
      fn();
    } else {
      _showMsg(
          'صلاحيتك الحالية (${_currentUser?['role']}) لا تسمح بهذه العملية');
    }
  }

  void _loginGate() {
    if (_currentUser != null || !mounted) return;
    final uCtrl = TextEditingController();
    final pCtrl = TextEditingController();

    void tryLogin() {
      final u = _users.where(
          (x) => x['username'] == uCtrl.text.trim() && x['pass'] == pCtrl.text);
      if (u.isNotEmpty) {
        Navigator.of(context).pop();
        _loginAs(u.first);
      } else {
        _showMsg(tr('بيانات الدخول غير صحيحة', 'Incorrect login details'));
      }
    }

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(tr('تسجيل الدخول', 'Log in')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(tr('المستخدم الافتراضي: admin / admin', 'Default user: admin / admin'),
                style: TextStyle(fontSize: 12, color: Colors.grey)),
            TextField(
              controller: uCtrl,
              decoration: InputDecoration(labelText: tr('اسم المستخدم', 'Username')),
            ),
            TextField(
              controller: pCtrl,
              obscureText: true,
              decoration: InputDecoration(labelText: tr('كلمة المرور', 'Password')),
              onSubmitted: (_) => tryLogin(),
            ),
          ],
        ),
        actions: [
          if (_bioEnabled && _bioManager() != null)
            IconButton(
              tooltip: tr('دخول المدير بالبصمة', 'Admin login with fingerprint'),
              icon: const Icon(Icons.fingerprint),
              onPressed: () async {
                final ok = await _bioAuth();
                final m = _bioManager();
                if (!ok || m == null || !ctx.mounted) return;
                Navigator.of(ctx).pop();
                _loginAs(m);
              },
            ),
          ElevatedButton(onPressed: tryLogin, child: Text(tr('دخول', 'Log in'))),
        ],
      ),
    );
  }

  /// المدير المرتبط بالبصمة (للأجهزة التي فُعّلت قبل التحديث: أول مدير).
  Map<String, dynamic>? _bioManager() {
    final mgrs = _users.where((u) => u['role'] == 'مدير').toList();
    if (_bioUser.isNotEmpty) {
      final f = mgrs.where((u) => u['username'] == _bioUser);
      return f.isNotEmpty ? f.first : null;
    }
    return mgrs.isNotEmpty ? mgrs.first : null;
  }

  void _loginAs(Map<String, dynamic> u) {
    if (!mounted) return;
    setState(() => _currentUser = u);
    _autoBackupCheck();
    _syncTick();
  }

  void _logout() {
    setState(() => _currentUser = null);
    _loginGate();
  }

  // ───────────────────────── محرك القيود المزدوجة ─────────────────────────

  void _applySide(String code, double debit, double credit) {
    final t = _accType(code);
    final delta =
        (t == 'أصول' || t == 'مصروفات') ? debit - credit : credit - debit;
    _bal(code, delta);
  }

  bool _postJournal(String desc, List<List<dynamic>> lines,
      {String? src,
      int? srcId,
      String? date,
      bool updateBalances = true}) {
    double d = 0, c = 0;
    for (final l in lines) {
      d += _n(l[1]);
      c += _n(l[2]);
    }
    if (lines.isEmpty || (d - c).abs() > 0.005) {
      if (mounted) _showMsg(tr('قيد غير متوازن ولم يُرحَّل: $desc', 'Unbalanced entry not posted: $desc'));
      return false;
    }
    if (updateBalances) {
      for (final l in lines) {
        _applySide(l[0].toString(), _n(l[1]), _n(l[2]));
      }
    }
    _journal.insert(0, {
      'id': _newId(),
      'date': date ?? _today(),
      'desc': desc,
      'src': src ?? 'MANUAL',
      'srcId': srcId,
      'lines': lines
          .map((l) => {
                'code': l[0].toString(),
                'debit': _n(l[1]),
                'credit': _n(l[2]),
              })
          .toList(),
    });
    return true;
  }

  List<List<dynamic>> _swapped(List<List<dynamic>> lines) =>
      lines.map((l) => [l[0], l[2], l[1]]).toList();

  /// قيد الفاتورة (والمرتجع عكسه):
  /// بيع: مدين زبون (المتبقي) + صندوق (المدفوع) | دائن مبيعات (الصافي) + ضريبة
  ///      + مدين تكلفة المبيعات / دائن المخزون بتكلفة البضاعة.
  /// شراء: مدين مخزون (الصافي) + ضريبة | دائن صندوق (المدفوع) + مورد (المتبقي).
  List<List<dynamic>> _invoiceJournalLines(Map<String, dynamic> inv) {
    final t = inv['type'].toString();
    final total = _r2(_n(inv['total']));
    final paid = _r2(_n(inv['paid']));
    final tax = _r2(_n(inv['tax']));
    final net = _r2(total - tax); // يضمن توازن القيد
    final party = inv['accountCode']?.toString() ?? kSales;
    final rest = _r2(total - paid);
    if (t == 'SALE') {
      double cogs = 0;
      for (final l in (inv['lines'] as List)) {
        cogs += _n(l['qty']) * _n(l['cost']);
      }
      cogs = _r2(cogs);
      return [
        if (rest > 0.005) [party, rest, 0],
        if (paid > 0.005) [kCash, paid, 0],
        [kSales, 0, net],
        if (tax > 0.005) [kTax, 0, tax],
        if (cogs > 0.005) [kCogs, cogs, 0],
        if (cogs > 0.005) [kInventory, 0, cogs],
      ];
    }
    if (t == 'PURCHASE') {
      return [
        [kInventory, net, 0],
        if (tax > 0.005) [kTax, tax, 0],
        if (paid > 0.005) [kCash, 0, paid],
        if (rest > 0.005) [party, 0, rest],
        if (_n(inv['extra']) > 0.005) [kInventory, _r2(_n(inv['extra'])), 0],
        if (_n(inv['extra']) > 0.005) [kCash, 0, _r2(_n(inv['extra']))],
      ];
    }
    if (t == 'SALE_RETURN') {
      return _swapped(_invoiceJournalLines({...inv, 'type': 'SALE'}));
    }
    return _swapped(_invoiceJournalLines({...inv, 'type': 'PURCHASE'}));
  }

  List<List<dynamic>> _countJournalLines(double value) {
    // value > 0 زيادة جرد (ربح) | value < 0 عجز (خسارة)
    final v = _r2(value.abs());
    if (value >= 0) {
      return [
        [kInventory, v, 0],
        [kExpenses, 0, v],
      ];
    }
    return [
      [kExpenses, v, 0],
      [kInventory, 0, v],
    ];
  }

  List<List<dynamic>> _voucherJournalLines(Map<String, dynamic> t) {
    final isReceipt = t['type'] == 'سند قبض';
    final code = t['accountCode']?.toString() ??
        t['account'].toString().split(' - ').first;
    final amt = _n(t['amount']).abs();
    return isReceipt
        ? [
            [kCash, amt, 0],
            [code, 0, amt],
          ]
        : [
            [code, amt, 0],
            [kCash, 0, amt],
          ];
  }

  /// يولّد قيوداً للبيانات التي لا قيود لها (دون تعديل الأرصدة).
  void _backfillJournal() {
    if (_journal.isNotEmpty) return;
    for (final inv in _invoices.reversed.toList()) {
      if (inv['id'] == null) continue;
      _postJournal(
        '${invTypeLabel(inv['type'].toString())} #${inv['no'] ?? ''}',
        _invoiceJournalLines(inv),
        src: 'INVOICE',
        srcId: (inv['id'] as num).toInt(),
        date: inv['date']?.toString(),
        updateBalances: false,
      );
    }
    for (final t in _transactions.reversed.toList()) {
      _postJournal(
        '${t['type']} - ${t['note']}',
        _voucherJournalLines(t),
        src: 'VOUCHER',
        srcId: t['id'] == null ? null : (t['id'] as num).toInt(),
        date: t['date']?.toString(),
        updateBalances: false,
      );
    }
  }

  /// يعيد بناء كل القيود والأرصدة من الفواتير والسندات وقيود الجرد واليدوية
  /// بترتيبها الزمني. يُصلح أي اختلال سابق بين الأرصدة والقيود.
  void _rebuildLedger() {
    final events = <Map<String, dynamic>>[];
    for (final inv in _invoices) {
      events.add({'id': (inv['id'] as num?)?.toInt() ?? 0, 'k': 'inv', 'd': inv});
    }
    for (final t in _transactions) {
      events.add({'id': (t['id'] as num?)?.toInt() ?? 0, 'k': 'vch', 'd': t});
    }
    for (final m in _moves) {
      if (m['type'] == 'COUNT') {
        events.add({'id': (m['id'] as num?)?.toInt() ?? 0, 'k': 'cnt', 'd': m});
      }
    }
    for (final c in _closings) {
      events.add({'id': (c['id'] as num?)?.toInt() ?? 0, 'k': 'cls', 'd': c});
    }
    for (final a in _accounts) {
      final oid = (a['openId'] as num?)?.toInt();
      if (oid != null &&
          (_n(a['openDebit']) - _n(a['openCredit'])).abs() > 0.005) {
        events.add({'id': oid, 'k': 'opn', 'd': a});
      }
    }
    final manual =
        _journal.where((e) => e['src'] == 'MANUAL').toList().reversed.toList();
    for (final e in manual) {
      events.add({'id': (e['id'] as num?)?.toInt() ?? 0, 'k': 'man', 'd': e});
    }
    events.sort((a, b) => (a['id'] as int).compareTo(b['id'] as int));

    for (final a in _accounts) {
      a['balance'] = 0.0;
    }
    _journal = [];
    for (final ev in events) {
      final d = ev['d'] as Map<String, dynamic>;
      switch (ev['k']) {
        case 'inv':
          _postJournal(
            '${invTypeLabel(d['type'].toString())} #${d['no'] ?? ''}',
            _invoiceJournalLines(d),
            src: 'INVOICE',
            srcId: (d['id'] as num).toInt(),
            date: d['date']?.toString(),
          );
          break;
        case 'vch':
          _postJournal(
            '${d['type']} - ${d['note']}',
            _voucherJournalLines(d),
            src: 'VOUCHER',
            srcId: d['id'] == null ? null : (d['id'] as num).toInt(),
            date: d['date']?.toString(),
          );
          break;
        case 'cnt':
          if (_n(d['value']).abs() > 0.005) {
            _postJournal(
              'تسوية جرد',
              _countJournalLines(_n(d['value'])),
              src: 'COUNT',
              srcId: (d['id'] as num).toInt(),
              date: d['date']?.toString(),
            );
          }
          break;
        case 'cls':
          if (_n(d['diff']).abs() > 0.005) {
            _postJournal('إغلاق اليوم - فرق الصندوق',
                _closingLines(_n(d['diff'])),
                src: 'CLOSING',
                srcId: (d['id'] as num).toInt(),
                date: d['date']?.toString());
          }
          break;
        case 'opn':
          {
            _ensureOpeningAccount();
            final net = _r2(_n(d['openDebit']) - _n(d['openCredit']));
            final code = d['code'].toString();
            _postJournal(
              'رصيد افتتاحي - ${d['name']}',
              net > 0
                  ? [
                      [code, net, 0],
                      [kOpening, 0, net],
                    ]
                  : [
                      [kOpening, -net, 0],
                      [code, 0, -net],
                    ],
              src: 'OPENING',
              srcId: (d['openId'] as num).toInt(),
              date: (d['openDate'] ?? _today()).toString(),
            );
          }
          break;
        case 'man':
          _postJournal(
            d['desc'].toString(),
            (d['lines'] as List)
                .map((l) => [l['code'], _n(l['debit']), _n(l['credit'])])
                .toList(),
            src: 'MANUAL',
            date: d['date']?.toString(),
          );
          break;
      }
    }
  }

  /// يعكس قيود مصدر معين (تعديل/حذف) بقيد عكسي بنفس تاريخ القيد الأصلي،
  /// ويُرحَّل على الأرصدة. يُعلَّم الأصلي 'reversed' كي لا يُعكس مرتين.
  void _reverseJournalFor(int srcId, String why) {
    final orig = _journal
        .where((e) =>
            (e['srcId'] as num?)?.toInt() == srcId &&
            e['src'] != 'REVERSAL' &&
            e['reversed'] != true)
        .toList();
    for (final e in orig) {
      final lines = <Map<String, dynamic>>[];
      for (final l in (e['lines'] as List)) {
        lines.add({
          'code': l['code'],
          'debit': _n(l['credit']),
          'credit': _n(l['debit']),
        });
        _applySide(l['code'].toString(), _n(l['credit']), _n(l['debit']));
      }
      e['reversed'] = true;
      _journal.insert(0, {
        'id': _newId(),
        'date': e['date'],
        'desc': 'عكس: ${e['desc']} ($why)',
        'src': 'REVERSAL',
        'srcId': srcId,
        'lines': lines,
      });
    }
  }

  void _saveManualJournal(String desc, List<Map<String, dynamic>> lines) {
    _postJournal(
      desc.isEmpty ? 'قيد يدوي' : desc,
      lines.map((l) => [l['code'], l['debit'], l['credit']]).toList(),
      src: 'MANUAL',
    );
    _saveData();
  }

  // ───────────────────────── فتح الصفحات الجديدة ─────────────────────────

  void _openJournal() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => JournalPage(
          shopName: _shopName,
          accounts: _accounts,
          journal: _journal,
          onSave: _saveManualJournal,
        ),
      ),
    );
  }

  void _openTrialBalance() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TrialBalancePage(
          shopName: _shopName,
          accounts: _accounts,
          journal: _journal,
        ),
      ),
    );
  }

  Future<void> _confirmRebuild() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('إعادة بناء القيود والأرصدة', 'Rebuild entries and balances')),
        content: Text(
            tr('ستُعاد الأرصدة وكل القيود من الفواتير والسندات والجرد والقيود اليدوية بترتيبها الزمني. ', 'Balances and all entries will be rebuilt from invoices, vouchers, stock counts and manual entries in chronological order. ') +
            tr('يُنصح بأخذ نسخة احتياطية أولاً. متابعة؟', 'A backup first is recommended. Continue?')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('إلغاء', 'Cancel'))),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('إعادة البناء', 'Rebuild'))),
        ],
      ),
    );
    if (yes != true) return;
    setState(_rebuildLedger);
    await _saveData();
    _showMsg(tr('تمت إعادة بناء القيود والأرصدة', 'Entries and balances rebuilt'));
  }

  void _openIncome() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => IncomeStatementPage(
          shopName: _shopName,
          invoices: _invoices,
          accounts: _accounts,
          journal: _journal,
        ),
      ),
    );
  }

  // ───────────────────────── القفل بالرقم السري ─────────────────────────

  String _hashPin(String pin) {
    var h = 2166136261;
    for (final u in 'aseel:$pin:salt'.codeUnits) {
      h = ((h ^ u) * 16777619) & 0xFFFFFFFF;
    }
    return h.toRadixString(16);
  }

  /// يتحقق من البصمة. يعيد false إن لم تتوفر أو فشل أو أُلغي.
  Future<bool> _bioAuth() async {
    try {
      final supported = await _auth.isDeviceSupported();
      final can = await _auth.canCheckBiometrics;
      if (!supported || !can) return false;
      return await _auth.authenticate(
        localizedReason: 'افتح برنامج حِسبة',
        options: const AuthenticationOptions(
          biometricOnly: true,
          stickyAuth: true,
        ),
      );
    } catch (_) {
      return false;
    }
  }

  Future<void> _toggleBio() async {
    if (_currentUser?['role'] != 'مدير') {
      _showMsg(tr('تفعيل البصمة وإيقافها متاحان للمدير فقط', 'Enabling or disabling fingerprint is available to the admin only'));
      return;
    }
    if (_pinHash.isEmpty) {
      _showMsg(tr('عيّن رقماً سرياً أولاً، ثم فعّل البصمة', 'Set a PIN first, then enable fingerprint'));
      return;
    }
    if (_bioEnabled) {
      setState(() {
        _bioEnabled = false;
        _bioUser = '';
      });
      await _saveData();
      _showMsg(tr('أُوقف الفتح بالبصمة', 'Fingerprint unlock disabled'));
      return;
    }
    final ok = await _bioAuth();
    if (!ok) {
      _showMsg(
          tr('تعذر التحقق من البصمة. تأكد أن الجهاز فيه بصمة مسجّلة وأن الإذن مفعّل', 'Could not verify the fingerprint. Make sure a fingerprint is enrolled on the device and permission is granted'));
      return;
    }
    setState(() {
      _bioEnabled = true;
      _bioUser = _currentUser?['username']?.toString() ?? '';
    });
    await _saveData();
    _showMsg(tr('تم تفعيل الفتح بالبصمة: ستدخل مباشرة بصلاحية المدير', 'Fingerprint unlock enabled: you will enter directly as admin'));
  }

  void _pinGate({VoidCallback? then}) {
    if (_pinHash.isEmpty || !mounted) {
      then?.call();
      return;
    }
    if (_pinShowing) return;
    _pinShowing = true;
    final ctrl = TextEditingController();
    Future<void> Function()? bio;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: StatefulBuilder(
          builder: (ctx, setD) {
            Future<void> tryBio() async {
              final ok = await _bioAuth();
              if (!ok || !ctx.mounted || !_pinShowing) return;
              _pinShowing = false;
              Navigator.pop(ctx);
              if (_currentUser == null) {
                if (then != null) {
                  _bioPassed = true; // يُسجَّل دخول المدير بعد اختيار الشركة
                } else {
                  final m = _bioManager();
                  if (m != null) _loginAs(m); // البصمة = دخول المدير مباشرة
                }
              }
              then?.call();
            }

            bio = tryBio;

            void tryUnlock() {
              if (_hashPin(ctrl.text.trim()) == _pinHash) {
                _pinShowing = false;
                Navigator.pop(ctx);
                then?.call();
              } else {
                ctrl.clear();
                _showMsg(tr('الرقم السري غير صحيح', 'Incorrect PIN'));
              }
            }

            return AlertDialog(
              title: Text(tr('التطبيق مقفل', 'The app is locked')),
              content: TextField(
                controller: ctrl,
                autofocus: true,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: tr('الرقم السري', 'PIN')),
                onSubmitted: (_) => tryUnlock(),
              ),
              actions: [
                TextButton(
                  onPressed: () async {
                    final pass = TextEditingController();
                    final ok = await showDialog<bool>(
                      context: ctx,
                      builder: (c2) => AlertDialog(
                        title: Text(tr('نسيت الرقم السري', 'Forgot PIN')),
                        content: TextField(
                          controller: pass,
                          obscureText: true,
                          decoration: InputDecoration(
                              labelText: tr('كلمة مرور المدير', 'Admin password')),
                        ),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.pop(c2, false),
                              child: Text(tr('إلغاء', 'Cancel'))),
                          ElevatedButton(
                              onPressed: () => Navigator.pop(c2, true),
                              child: Text(tr('إزالة القفل', 'Remove lock'))),
                        ],
                      ),
                    );
                    if (ok != true) return;
                    final isAdmin = _users.any(
                        (u) => u['role'] == 'مدير' && u['pass'] == pass.text);
                    if (!isAdmin) {
                      _showMsg(tr('كلمة مرور المدير غير صحيحة', 'Incorrect admin password'));
                      return;
                    }
                    setState(() => _pinHash = '');
                    _saveData();
                    _pinShowing = false;
                    if (ctx.mounted) Navigator.pop(ctx);
                    then?.call();
                  },
                  child: Text(tr('نسيت الرقم', 'Forgot PIN')),
                ),
                if (_bioEnabled)
                  IconButton(
                    tooltip: tr('البصمة', 'Fingerprint'),
                    icon: const Icon(Icons.fingerprint),
                    onPressed: tryBio,
                  ),
                ElevatedButton(onPressed: tryUnlock, child: Text(tr('فتح', 'Open'))),
              ],
            );
          },
        ),
      ),
    );
    if (_bioEnabled) {
      Future.delayed(const Duration(milliseconds: 400), () => bio?.call());
    }
  }

  Future<void> _setPinDialog() async {
    final a = TextEditingController();
    final b = TextEditingController();
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_pinHash.isEmpty ? tr('تعيين رقم سري', 'Set PIN') : tr('تغيير الرقم السري', 'Change PIN')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: a,
              obscureText: true,
              keyboardType: TextInputType.number,
              decoration:
                  InputDecoration(labelText: tr('الرقم الجديد (4 أرقام فأكثر)', 'New PIN (4 digits or more)')),
            ),
            TextField(
              controller: b,
              obscureText: true,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: tr('تأكيد الرقم', 'Confirm PIN')),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('إلغاء', 'Cancel'))),
          if (_pinHash.isNotEmpty)
            TextButton(
                onPressed: () => Navigator.pop(ctx, 'remove'),
                child: Text(tr('إزالة القفل', 'Remove lock'))),
          ElevatedButton(
              onPressed: () {
                if (a.text.trim().length < 4) {
                  _showMsg(tr('الرقم قصير، أدخل 4 أرقام على الأقل', 'PIN is too short, enter at least 4 digits'));
                  return;
                }
                if (a.text != b.text) {
                  _showMsg(tr('الرقمان غير متطابقين', 'PINs do not match'));
                  return;
                }
                Navigator.pop(ctx, a.text.trim());
              },
              child: Text(tr('حفظ', 'Save'))),
        ],
      ),
    );
    if (r == null) return;
    setState(() {
      _pinHash = r == 'remove' ? '' : _hashPin(r);
      if (r == 'remove') _bioEnabled = false;
    });
    await _saveData();
    _showMsg(r == 'remove' ? 'أُزيل القفل' : 'تم تفعيل القفل بالرقم السري');
  }

  // ───────────────────────── إغلاق اليوم (الصندوق) ─────────────────────────

  List<List<dynamic>> _closingLines(double diff) {
    final v = _r2(diff.abs());
    return diff < 0
        ? [
            [kCashDiff, v, 0],
            [kCash, 0, v],
          ]
        : [
            [kCash, v, 0],
            [kCashDiff, 0, v],
          ];
  }

  void _openDailyClose() {
    final today = _today();
    var cin = 0.0, cout = 0.0;
    for (final e in _journal) {
      if (e['date'] != today) continue;
      for (final l in (e['lines'] as List)) {
        if (l['code'].toString() == kCash) {
          cin += _n(l['debit']);
          cout += _n(l['credit']);
        }
      }
    }
    final expected = _accBalance(kCash);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DailyClosePage(
          opening: expected - cin + cout,
          cashIn: cin,
          cashOut: cout,
          expected: expected,
          closings: _closings,
          onClose: (counted, note) async {
            if (_closedDate.isNotEmpty && today.compareTo(_closedDate) <= 0) {
              _showMsg(tr('الفترة مقفلة، لا يمكن تسجيل إغلاق بهذا التاريخ', 'The period is closed, cannot record a closing on this date'));
              return false;
            }
            final exp = _accBalance(kCash);
            final diff = _r2(counted - exp);
            final id = _newId();
            setState(() {
              _closings.insert(0, {
                'id': id,
                'date': today,
                'expected': exp,
                'counted': counted,
                'diff': diff,
                'note': note,
                'user': _currentUser?['username'] ?? '',
              });
              if (diff.abs() > 0.005) {
                _postJournal('إغلاق اليوم - فرق الصندوق', _closingLines(diff),
                    src: 'CLOSING', srcId: id);
              }
            });
            await _saveData();
            _showMsg(diff.abs() < 0.005
                ? tr('تم إغلاق اليوم، الصندوق مطابق', 'Day closed, cash matches')
                : 'تم إغلاق اليوم وتسجيل ${diff < 0 ? 'عجز' : 'زيادة'} ${diff.abs().toStringAsFixed(2)}');
            return true;
          },
        ),
      ),
    );
  }

  // ───────────────────────── واتساب ─────────────────────────

  String _waPhone(String raw) {
    var d = _keepChars(raw, '0123456789+');
    if (d.startsWith('+')) return d.substring(1);
    if (d.startsWith('00')) return d.substring(2);
    if (d.startsWith('0') && _waCountry.isNotEmpty) {
      return _waCountry + d.substring(1);
    }
    return d;
  }

  Future<void> _whatsappRemind(Map<String, dynamic> acc) async {
    final phone = (acc['phone'] ?? '').toString().trim();
    if (phone.isEmpty) {
      _showMsg(tr('أضف رقم هاتف لهذا الحساب من خيار «تعديل» في الحسابات', 'Add a phone number for this account from Edit in Accounts'));
      return;
    }
    final code = acc['code'].toString();
    final bal = _money(_n(acc['balance']));
    final name = acc['name'].toString();
    final isSupplier = acc['type'] == 'خصوم';
    final want = isSupplier ? 'PURCHASE' : 'SALE';
    final open = _invoices
        .where((i) =>
            i['type'] == want &&
            i['accountCode']?.toString() == code &&
            _n(i['total']) - invPaid(i) > 0.005)
        .toList();
    final due = <String>[];
    for (final pl in _installments) {
      if (pl['accountCode']?.toString() != code) continue;
      for (final it in (pl['items'] as List)) {
        final rest = _n(it['amount']) - _n(it['paid']);
        if (rest > 0.005 && it['due'].toString().compareTo(_today()) <= 0) {
          due.add('• قسط مستحق بتاريخ ${it['due']}: ${_money(rest)}');
        }
      }
    }
    final sb = StringBuffer('السلام عليكم $name،\n');
    if (isSupplier) {
      sb.writeln('نود إعلامكم بأن رصيد حسابكم لدى $_shopName هو $bal.');
    } else {
      sb.writeln('نذكّركم بأن رصيدكم المستحق لدى $_shopName هو $bal.');
    }
    if (open.isNotEmpty) {
      sb.writeln('\nالفواتير غير المسددة:');
      for (final i in open.take(8)) {
        sb.writeln(
            '• فاتورة #${i['no']} بتاريخ ${i['date']}: ${_money(_n(i['total']) - invPaid(i))}');
      }
      if (open.length > 8) sb.writeln('… و${open.length - 8} فواتير أخرى');
    }
    if (due.isNotEmpty) {
      sb.writeln('\nالأقساط المستحقة:');
      for (final d in due.take(6)) {
        sb.writeln(d);
      }
    }
    if (!isSupplier) sb.writeln('\nنرجو التكرم بالسداد في أقرب وقت. شكراً لتعاملكم.');
    final text = sb.toString();
    final uri = Uri.parse(
        'https://wa.me/${_waPhone(phone)}?text=${Uri.encodeComponent(text)}');
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok) throw Exception('launch');
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: text));
      _showMsg(tr('تعذر فتح واتساب، نُسخت الرسالة إلى الحافظة', 'Could not open WhatsApp, the message was copied to the clipboard'));
    }
  }

  Future<void> _shareInvoice(Map<String, dynamic> inv) async {
    try {
      final bytes = await _invoiceBytes(inv);
      final total = _n(inv['total']);
      final rest = total - invPaid(inv);
      final no = inv['no'] ?? '';
      await ExportService.sharePdf(
        bytes,
        'invoice-$no.pdf',
        subject: 'فاتورة رقم $no - $_shopName',
        body:
            'مرفق ${invTypeLabel(inv['type'].toString())} رقم $no من $_shopName\nالإجمالي: ${total.toStringAsFixed(2)}${rest > 0.005 ? '\nالمتبقي: ${rest.toStringAsFixed(2)}' : ''}',
      );
    } catch (e) {
      _showMsg(tr('تعذرت المشاركة: $e', 'Sharing failed: $e'));
    }
  }

  // ───────────────────────── فتح التقارير الجديدة ─────────────────────────

  void _openProfitChart() => Navigator.push(context,
      MaterialPageRoute(builder: (_) => ProfitChartPage(invoices: _invoices)));

  void _openProfitability() => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ProfitabilityPage(
            shopName: _shopName,
            invoices: _invoices,
            items: _items,
            accounts: _accounts,
          ),
        ),
      );

  void _openBalanceSheet() => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => BalanceSheetPage(
            shopName: _shopName,
            accounts: _accounts,
            journal: _journal,
          ),
        ),
      );

  void _openDebts({int tab = 0}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DebtsReportPage(
          initialTab: tab,
          shopName: _shopName,
          accounts: _accounts,
          journal: _journal,
          onOpenStatement: (acc) => _openStatement(acc),
          onRemind: (acc) => _whatsappRemind(acc),
          onEdit: _editAccountPerm,
          onDelete: _deleteAccountPerm,
        ),
      ),
    );
  }

  void _openAging() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AgingPage(
          shopName: _shopName,
          accounts: _accounts,
          invoices: _invoices,
        ),
      ),
    );
  }

  void _openUsers() {
    _requirePerm('users', () {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => UsersPage(
            users: _users,
            currentUser: _currentUser,
            onChanged: (u) {
              setState(() => _users = u);
              _saveData();
            },
          ),
        ),
      );
    });
  }

  void _openPeriodClose() {
    _requirePerm('period', () {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PeriodClosePage(
            closedDate: _closedDate,
            onClose: (d) {
              setState(() => _closedDate = d);
              _saveData();
              _showMsg(tr('تم إقفال الفترة حتى $d', 'Period closed until $d'));
            },
          ),
        ),
      );
    });
  }

  void _openReports() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ReportsPage(
          shopName: _shopName,
          accounts: _accounts,
          items: _items,
          invoices: _invoices,
        ),
      ),
    );
  }

  void _onMenu(String v) {
    switch (v) {
      case 'settings':
        _requirePerm('settings', _openSettings);
        break;
      case 'excel':
        _requirePerm('excel', _exportExcel);
        break;
      case 'backup':
        _openBackup();
        break;
      case 'sync':
        _requirePerm('users', _openSync);
        break;
      case 'groups':
        _requirePerm('accounts', _manageGroups);
        break;
      case 'movement':
        _openMovement();
        break;
      case 'groupsreport':
        _openGroupsReport();
        break;
      case 'restore':
        _requirePerm('restore', _openRestore);
        break;
      case 'reset':
        _requirePerm('reset', _confirmReset);
        break;
      case 'journal':
        _requirePerm('journal', _openJournal);
        break;
      case 'trial':
        _openTrialBalance();
        break;
      case 'income':
        _openIncome();
        break;
      case 'chart':
        _openProfitChart();
        break;
      case 'profitability':
        _openProfitability();
        break;
      case 'balance':
        _openBalanceSheet();
        break;
      case 'dayclose':
        _openDailyClose();
        break;
      case 'debts':
        _openDebts();
        break;
      case 'aging':
        _openAging();
        break;
      case 'users':
        _openUsers();
        break;
      case 'period':
        _openPeriodClose();
        break;
      case 'reports':
        _openReports();
        break;
      case 'rebuild':
        _requirePerm('restore', _confirmRebuild);
        break;
      case 'logout':
        _logout();
        break;
    }
  }

  Future<void> _pickLogo() async {
    try {
      final f = await ImagePicker().pickImage(
          source: ImageSource.gallery,
          maxWidth: 400,
          maxHeight: 400,
          imageQuality: 85);
      if (f == null) return;
      final bytes = await f.readAsBytes();
      final prefs = await SharedPreferences.getInstance();
      final b64 = base64Encode(bytes);
      await prefs.setString('shop_logo', b64);
      ExportService.shopLogo = bytes;
      if (mounted) setState(() => _logoB64 = b64);
    } catch (_) {
      _showMsg(tr('تعذر اختيار الصورة', 'Could not pick the image'));
    }
  }

  Future<void> _clearLogo() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('shop_logo');
    ExportService.shopLogo = null;
    if (mounted) setState(() => _logoB64 = '');
  }

  void _openSettings() {
    final taxCtrl = TextEditingController(text: _fmt(_taxRate));
    final shopCtrl = TextEditingController(text: _shopName);
    final waCtrl = TextEditingController(text: _waCountry);
    final footCtrl = TextEditingController(text: _rcFooter);
    final addrCtrl = TextEditingController(text: _rcAddress);
    final phoneCtrl = TextEditingController(text: _rcPhone);
    var allowNeg = _allowNegStock;
    var fmt = _printFmt;
    Widget action(IconData ic, String label, VoidCallback onTap) => Container(
          margin: const EdgeInsets.only(bottom: 8),
          decoration: BoxDecoration(
            border: Border.all(color: kBlue.withValues(alpha: 0.6)),
            borderRadius: BorderRadius.circular(4),
          ),
          child: ListTile(
            dense: true,
            leading: Icon(ic, color: kBlue),
            title: Text(label),
            onTap: onTap,
          ),
        );
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) => FormShell(
            title: tr('الإعدادات', 'Settings'),
            onSave: () {
              final v =
                  double.tryParse(taxCtrl.text.trim().replaceAll(',', '.'));
              if (v == null || v < 0 || v > 100) {
                _showMsg(tr('أدخل نسبة بين 0 و 100', 'Enter a rate between 0 and 100'));
                return;
              }
              setState(() {
                _waCountry = _keepChars(waCtrl.text, '0123456789');
                _taxRate = v;
                _allowNegStock = allowNeg;
                _printFmt = fmt;
                _rcFooter = footCtrl.text.trim();
                _rcAddress = addrCtrl.text.trim();
                _rcPhone = phoneCtrl.text.trim();
                if (shopCtrl.text.trim().isNotEmpty) {
                  _shopName = shopCtrl.text.trim();
                }
              });
              _saveData();
              Navigator.pop(ctx);
            },
            children: [
              FormSection(title: tr('بيانات المحل', 'Shop details'), children: [
                FieldRow(
                  label: tr('شعار المحل', 'Shop logo'),
                  child: Row(children: [
                    if (_logoB64.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(left: 10),
                        child: Image.memory(base64Decode(_logoB64),
                            width: 56, height: 56, fit: BoxFit.contain),
                      ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.image_outlined, size: 18),
                      label: Text(_logoB64.isEmpty ? tr('اختيار شعار', 'Choose logo') : tr('تغيير', 'Change')),
                      onPressed: () async {
                        await _pickLogo();
                        setS(() {});
                      },
                    ),
                    if (_logoB64.isNotEmpty)
                      IconButton(
                        icon: const Icon(Icons.delete_outline, color: Colors.red),
                        onPressed: () async {
                          await _clearLogo();
                          setS(() {});
                        },
                      ),
                  ]),
                ),
                tfRow(tr('اسم المحل', 'Shop name'), shopCtrl, hint: tr('يظهر في PDF', 'Shown in PDF')),
                tfRow(tr('نسبة الضريبة %', 'Tax rate %'), taxCtrl,
                    keyboard: const TextInputType.numberWithOptions(decimal: true), hint: tr('للفواتير الجديدة فقط', 'For new invoices only')),
                tfRow(tr('رمز الدولة', 'Country code'), waCtrl,
                    keyboard: TextInputType.number,
                    hint: tr('واتساب، مثال 970', 'WhatsApp, e.g. 970')),
              ]),
              FormSection(title: tr('الطباعة', 'Printing'), children: [
                FieldRow(
                  label: tr('شكل الفاتورة', 'Invoice format'),
                  child: DropdownButtonFormField<String>(
                    initialValue: fmt,
                    isExpanded: true,
                    items: [
                      DropdownMenuItem(value: 'a4', child: Text(tr('A5 (فاتورة مضغوطة)', 'A5 (compact invoice)'))),
                      DropdownMenuItem(
                          value: '80', child: Text(tr('إيصال حراري 80 ملم', 'Thermal receipt 80mm'))),
                    ],
                    onChanged: (v) => setS(() => fmt = v ?? 'a4'),
                    decoration: const InputDecoration(
                        border: InputBorder.none, isDense: true),
                  ),
                ),
                tfRow(tr('عنوان المحل', 'Shop address'), addrCtrl, hint: tr('يظهر أسفل الإيصال', 'Shown at the bottom of the receipt')),
                tfRow(tr('هاتف المحل', 'Shop phone'), phoneCtrl, hint: tr('جوال / هاتف', 'Mobile / phone')),
                tfRow(tr('ذيل الإيصال', 'Receipt footer'), footCtrl, hint: tr('نسخة مرخصة', 'Licensed copy')),
              ]),
              FormSection(title: tr('المخزون', 'Stock'), children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('السماح بالبيع قبل الشراء', 'Allow selling before purchasing')),
                  subtitle: Text(
                      tr('يسمح برصيد سالب للمادة، وتُدخل فواتير الشراء لاحقاً', 'Allows negative item balance; purchase invoices can be entered later')),
                  value: allowNeg,
                  onChanged: (v) => setS(() => allowNeg = v),
                ),
              ]),
              FormSection(title: tr('الأمان', 'Security'), children: [
                action(
                  Icons.lock,
                  _pinHash.isEmpty
                      ? tr('تعيين رقم سري للتطبيق', 'Set an app PIN')
                      : tr('تغيير / إزالة الرقم السري', 'Change / remove PIN'),
                  () {
                    Navigator.pop(ctx);
                    _setPinDialog();
                  },
                ),
                action(
                  Icons.fingerprint,
                  _bioEnabled
                      ? tr('إيقاف الفتح بالبصمة', 'Disable fingerprint unlock')
                      : tr('تفعيل الفتح بالبصمة', 'Enable fingerprint unlock'),
                  () {
                    Navigator.pop(ctx);
                    _toggleBio();
                  },
                ),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  // ───────────────────────── الأقساط ─────────────────────────

  double _planAmount(Map<String, dynamic> p) =>
      (p['items'] as List).fold(0.0, (a, e) => a + _n(e['amount']));

  double _planPaidSum(Map<String, dynamic> p) =>
      (p['items'] as List).fold(0.0, (a, e) => a + _n(e['paid']));

  bool _itemOverdue(Map e) =>
      _n(e['amount']) - _n(e['paid']) > 0.005 &&
      e['due'].toString().compareTo(_today()) < 0;

  int _overdueCount() {
    var c = 0;
    for (final p in _installments) {
      for (final e in (p['items'] as List)) {
        if (_itemOverdue(e as Map)) c++;
      }
    }
    return c;
  }

  String _addDays(String d, int n) {
    final base = DateTime.tryParse(d) ?? DateTime.now();
    return base.add(Duration(days: n)).toString().split(' ').first;
  }

  void _openInstallments() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setL) {
            final plans = _installments;
            return Scaffold(
              appBar: AppBar(title: Text(tr('الأقساط', 'Installments'))),
              floatingActionButton: FloatingActionButton(
                backgroundColor: kBlue,
                foregroundColor: Colors.white,
                onPressed: () async {
                  await _newPlan();
                  setL(() {});
                },
                child: const Icon(Icons.add),
              ),
              body: plans.isEmpty
                  ? Center(
                      child: Text(tr('لا توجد خطط أقساط، اضغط + لإضافة خطة', 'No installment plans, tap + to add a plan')))
                  : ListView.builder(
                      padding: const EdgeInsets.all(10),
                      itemCount: plans.length,
                      itemBuilder: (c, i) {
                        final pl = plans[i];
                        final tot = _planAmount(pl);
                        final paid = _planPaidSum(pl);
                        final items = (pl['items'] as List)
                            .map((e) => Map<String, dynamic>.from(e as Map))
                            .toList();
                        final next = items.where(
                            (e) => _n(e['amount']) - _n(e['paid']) > 0.005);
                        final nextDue = next.isEmpty ? '' : next.first['due'].toString();
                        final late = items.any(_itemOverdue);
                        final done = tot - paid < 0.005;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            border: Border.all(
                                color: late ? Colors.red : kBlue.withValues(alpha: 0.6)),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: InkWell(
                            onTap: () async {
                              await _planDetails(pl);
                              setL(() {});
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(children: [
                                    Expanded(
                                      child: Text(
                                          _accName(pl['accountCode'].toString()),
                                          style: const TextStyle(
                                              fontSize: 16,
                                              fontWeight: FontWeight.bold)),
                                    ),
                                    Text(
                                        done
                                            ? tr('مكتملة', 'Completed')
                                            : late
                                                ? tr('متأخرة', 'Overdue')
                                                : tr('جارية', 'In progress'),
                                        style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            color: done
                                                ? Colors.green
                                                : late
                                                    ? Colors.red
                                                    : kBlue)),
                                  ]),
                                  const SizedBox(height: 4),
                                  Text(
                                      tr('الإجمالي ${_money(tot)}  |  المسدد ${_money(paid)}  |  المتبقي ${_money(tot - paid)}', 'Total ${_money(tot)}  |  Paid ${_money(paid)}  |  Remaining ${_money(tot - paid)}')),
                                  if (nextDue.isNotEmpty)
                                    Text(tr('القسط القادم: $nextDue', 'Next installment: $nextDue'),
                                        style: TextStyle(
                                            color: late
                                                ? Colors.red
                                                : Colors.black54)),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _newPlan() async {
    final customers = _accounts.where((a) => a['party'] == 'customer').toList();
    if (customers.isEmpty) {
      _showMsg(tr('أضف زبوناً أولاً', 'Add a customer first'));
      return;
    }
    Map<String, dynamic>? acc;
    final totalCtrl = TextEditingController();
    final countCtrl = TextEditingController(text: '3');
    final daysCtrl = TextEditingController(text: '30');
    final startCtrl = TextEditingController(text: _addDays(_today(), 30));
    final noteCtrl = TextEditingController();
    final res = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setD) => FormShell(
            title: tr('خطة أقساط جديدة', 'New installment plan'),
            onSave: () {
              final total = _parse(totalCtrl.text);
              final count = _parse(countCtrl.text).toInt();
              final days = _parse(daysCtrl.text).toInt();
              if (acc == null) {
                _showMsg(tr('اختر الزبون', 'Choose customer'));
                return;
              }
              if (total <= 0 || count < 1 || count > 60 || days < 1) {
                _showMsg(tr('تحقق من المبلغ وعدد الأقساط والفاصل بالأيام', 'Check the amount, number of installments and interval in days'));
                return;
              }
              final each = _r2(total / count);
              final items = <Map<String, dynamic>>[];
              var sum = 0.0;
              for (var i = 0; i < count; i++) {
                final amt = i == count - 1 ? _r2(total - sum) : each;
                sum += amt;
                items.add({
                  'due': _addDays(startCtrl.text, i * days),
                  'amount': amt,
                  'paid': 0.0,
                });
              }
              Navigator.pop(ctx, {
                'id': _newId(),
                'accountCode': acc!['code'].toString(),
                'note': noteCtrl.text.trim(),
                'created': _today(),
                'items': items,
              });
            },
            children: [
              FormSection(title: tr('بيانات الخطة', 'Plan details'), children: [
                FieldRow(
                  label: tr('الزبون', 'Customer'),
                  child: InkWell(
                    onTap: () async {
                      final a = await pickFromList(
                        ctx,
                        title: tr('اختيار الزبون', 'Select customer'),
                        list: customers,
                        titleOf: (x) => x['name'].toString(),
                        subtitleOf: (x) => 'الرصيد ${_money(_n(x['balance']))}',
                      );
                      if (a == null) return;
                      setD(() {
                        acc = a;
                        if (totalCtrl.text.trim().isEmpty && _n(a['balance']) > 0) {
                          totalCtrl.text = _fmt(_n(a['balance']));
                        }
                      });
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(acc == null ? tr('اضغط للاختيار', 'Tap to choose') : acc!['name'].toString(),
                          style: TextStyle(
                              color: acc == null ? Colors.black45 : null)),
                    ),
                  ),
                ),
                tfRow(tr('المبلغ الإجمالي', 'Total amount'), totalCtrl,
                    keyboard: const TextInputType.numberWithOptions(decimal: true), hint: tr('يُملأ برصيد الزبون', 'Filled with the customer balance')),
                tfRow(tr('عدد الأقساط', 'Number of installments'), countCtrl, keyboard: TextInputType.number),
                tfRow(tr('كل (يوم)', 'Every (days)'), daysCtrl, keyboard: TextInputType.number),
                tfRow(
                  tr('أول قسط', 'First installment'),
                  startCtrl,
                  readOnly: true,
                  suffix: const Icon(Icons.edit_calendar, color: kBlue),
                  onTap: () async {
                    final d = await showDatePicker(
                      context: ctx,
                      initialDate: DateTime.tryParse(startCtrl.text) ?? DateTime.now(),
                      firstDate: DateTime(2020),
                      lastDate: DateTime(2100),
                    );
                    if (d != null) {
                      setD(() => startCtrl.text = d.toString().split(' ').first);
                    }
                  },
                ),
                tfRow(tr('ملاحظة', 'Note'), noteCtrl),
              ]),
              Padding(
                padding: EdgeInsets.all(8),
                child: Text(
                    tr('الخطة تنظّم سداد دين قائم على الزبون ولا تغيّر الحسابات، وعند تسديد قسط يُنشأ سند قبض تلقائياً.', 'The plan organizes repayment of an existing customer debt without changing the accounts; paying an installment creates a receipt voucher automatically.'),
                    style: TextStyle(fontSize: 12, color: Colors.black54)),
              ),
            ],
          ),
        ),
      ),
    );
    if (res == null) return;
    setState(() => _installments.insert(0, res));
    await _saveData();
  }

  Future<void> _planDetails(Map<String, dynamic> pl) async {
    final accI = _accounts
        .indexWhere((a) => a['code'].toString() == pl['accountCode'].toString());
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setL) {
            final items = (pl['items'] as List).cast<Map>();
            return Scaffold(
              appBar: AppBar(
                title: Text(_accName(pl['accountCode'].toString())),
                actions: [
                  if (accI != -1)
                    IconButton(
                      tooltip: tr('تذكير واتساب', 'WhatsApp reminder'),
                      icon: const Icon(Icons.chat),
                      onPressed: () => _whatsappRemind(_accounts[accI]),
                    ),
                  IconButton(
                    tooltip: tr('حذف الخطة', 'Delete plan'),
                    icon: const Icon(Icons.delete),
                    onPressed: () async {
                      final yes = await showDialog<bool>(
                        context: ctx,
                        builder: (d) => AlertDialog(
                          title: Text(tr('حذف خطة الأقساط', 'Delete installment plan')),
                          content: Text(
                              tr('تُحذف الخطة فقط، أما السندات المسجلة سابقاً فتبقى.', 'Only the plan is deleted; previously recorded vouchers remain.')),
                          actions: [
                            TextButton(
                                onPressed: () => Navigator.pop(d, false),
                                child: Text(tr('إلغاء', 'Cancel'))),
                            ElevatedButton(
                                onPressed: () => Navigator.pop(d, true),
                                child: Text(tr('حذف', 'Delete'))),
                          ],
                        ),
                      );
                      if (yes != true) return;
                      setState(() => _installments.remove(pl));
                      await _saveData();
                      if (ctx.mounted) Navigator.pop(ctx);
                    },
                  ),
                ],
              ),
              body: ListView(
                padding: const EdgeInsets.all(10),
                children: [
                  if ((pl['note'] ?? '').toString().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(pl['note'].toString()),
                    ),
                  for (var i = 0; i < items.length; i++)
                    Builder(builder: (_) {
                      final e = items[i];
                      final rest = _n(e['amount']) - _n(e['paid']);
                      final done = rest < 0.005;
                      final late = _itemOverdue(e);
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: done
                              ? Colors.green.shade50
                              : late
                                  ? Colors.red.shade50
                                  : Colors.white,
                          border: Border.all(
                              color: done
                                  ? Colors.green
                                  : late
                                      ? Colors.red
                                      : kBlue.withValues(alpha: 0.6)),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('القسط ${i + 1} - ${e['due']}',
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold)),
                                Text(
                                    'المبلغ ${_money(_n(e['amount']))}  |  المسدد ${_money(_n(e['paid']))}'),
                              ],
                            ),
                          ),
                          if (done)
                            const Icon(Icons.check_circle, color: Colors.green)
                          else
                            ElevatedButton(
                              onPressed: () async {
                                await _payInstallment(pl, e, i);
                                setL(() {});
                              },
                              child: Text(tr('تسديد ${_money(rest)}', 'Pay ${_money(rest)}')),
                            ),
                        ]),
                      );
                    }),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _payInstallment(
      Map<String, dynamic> pl, Map e, int index) async {
    if (_closedDate.isNotEmpty && _today().compareTo(_closedDate) <= 0) {
      _showMsg(tr('الفترة مقفلة، لا يمكن قيد سندات بتاريخ اليوم', 'The period is closed, cannot record vouchers dated today'));
      return;
    }
    final rest = _n(e['amount']) - _n(e['paid']);
    final ctrl = TextEditingController(text: _fmt(rest));
    final amt = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('تسديد القسط ${index + 1}', 'Pay installment ${index + 1}')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: tr('المبلغ المقبوض', 'Amount received')),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('إلغاء', 'Cancel'))),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, _parse(ctrl.text)),
              child: Text(tr('قبض', 'Receive'))),
        ],
      ),
    );
    if (amt == null || amt <= 0) return;
    final pay = amt > rest ? rest : amt;
    final vid = _addVoucher(
        'سند قبض', pl['accountCode'].toString(), pay, 'قسط ${index + 1}');
    if (vid == null) return;
    setState(() {
      e['paid'] = _n(e['paid']) + pay;
      final ti = _transactions.indexWhere((x) => x['id'] == vid);
      if (ti != -1) {
        _transactions[ti]['instId'] = pl['id'];
        _transactions[ti]['instIdx'] = index;
        _transactions[ti]['instAmt'] = pay;
      }
    });
    await _saveData();
    _showMsg(tr('تم تسجيل القبض وإنشاء السند', 'Payment recorded and voucher created'));
  }

  // ───────────────────────── تصدير Excel ─────────────────────────

  Future<void> _exportExcel() async {
    try {
      final invRows = <List<dynamic>>[
        [
          tr('رقم', 'No.'),
          tr('التاريخ', 'Date'),
          tr('النوع', 'Type'),
          tr('الزبون/المورد', 'Customer/Supplier'),
          tr('المخزن', 'Warehouse'),
          tr('قبل الخصم', 'Before discount'),
          tr('الخصم', 'Discount'),
          tr('بعد الخصم', 'After discount'),
          tr('الضريبة', 'Tax'),
          tr('الإجمالي', 'Total'),
          tr('المدفوع', 'Paid'),
          tr('المتبقي', 'Remaining'),
          tr('الربح', 'Profit'),
          tr('البيان', 'Details')
        ]
      ];
      final lineRows = <List<dynamic>>[
        [tr('رقم الفاتورة', 'Invoice No.'), tr('الصنف', 'Item'), tr('الكمية', 'Quantity'), tr('السعر', 'Price'), tr('الإجمالي', 'Total')]
      ];
      for (final inv in _invoices) {
        final gross = _grossOf(inv);
        final disc = _n(inv['discount']);
        final tax = _n(inv['tax']);
        final total = _n(inv['total']);
        final paid = _n(inv['paid']);
        invRows.add([
          inv['no'] ?? '',
          inv['date'] ?? '',
          invTypeLabel(inv['type'].toString()),
          _accName(inv['accountCode'].toString()),
          _whName((inv['warehouseId'] as num).toInt()),
          gross,
          disc,
          gross - disc,
          tax,
          total,
          paid,
          total - paid,
          _n(inv['profit']),
          inv['note'] ?? '',
        ]);
        for (final l in (inv['lines'] as List)) {
          final q = _n(l['qty']);
          final p = _n(l['price']);
          lineRows.add([
            inv['no'] ?? '',
            _itemName((l['itemId'] as num).toInt()),
            q,
            p,
            q * p,
          ]);
        }
      }

      final itemRows = <List<dynamic>>[
        [
          tr('الصنف', 'Item'),
          tr('الوحدة', 'Unit'),
          tr('سعر الشراء', 'Purchase price'),
          tr('سعر البيع', 'Sale price'),
          tr('الكمية الإجمالية', 'Total quantity'),
          tr('قيمة المخزون', 'Stock value')
        ]
      ];
      for (final it in _items) {
        final q = _itemStockTotal((it['id'] as num).toInt());
        itemRows.add([
          it['name'],
          it['unit'],
          _n(it['cost']),
          _n(it['price']),
          q,
          q * _n(it['cost']),
        ]);
      }

      final stockRows = <List<dynamic>>[
        [tr('المخزن', 'Warehouse'), tr('الصنف', 'Item'), tr('الكمية', 'Quantity')]
      ];
      for (final e in _stock.entries) {
        if (e.value.abs() < 0.000001) continue;
        final parts = e.key.split(':');
        stockRows.add([
          _whName(int.parse(parts[0])),
          _itemName(int.parse(parts[1])),
          e.value,
        ]);
      }

      final accRows = <List<dynamic>>[
        [tr('الرقم', 'No.'), tr('الاسم', 'Name'), tr('النوع', 'Type'), tr('الرصيد', 'Balance')]
      ];
      for (final a in _accounts) {
        accRows.add([a['code'], a['name'], a['type'], _n(a['balance'])]);
      }

      final jRows = <List<dynamic>>[
        [tr('التاريخ', 'Date'), tr('البيان', 'Details'), tr('الحساب', 'Account'), tr('مدين', 'Debit'), tr('دائن', 'Credit')]
      ];
      for (final e in _journal) {
        for (final l in (e['lines'] as List)) {
          jRows.add([
            e['date'],
            e['desc'],
            _accName(l['code'].toString()),
            _n(l['debit']),
            _n(l['credit']),
          ]);
        }
      }
      final vRows = <List<dynamic>>[
        [tr('التاريخ', 'Date'), tr('النوع', 'Type'), tr('الحساب', 'Account'), tr('المبلغ', 'Amount'), tr('البيان', 'Details')]
      ];
      for (final t in _transactions) {
        vRows.add(
            [t['date'], t['type'], t['account'], _n(t['amount']), t['note']]);
      }

      await ExportService.saveExcel('HISBA_report_${_today()}', {
        tr('الفواتير', 'Invoices'): invRows,
        tr('بنود الفواتير', 'Invoice lines'): lineRows,
        tr('الأصناف', 'Items'): itemRows,
        tr('المخزون بالمخازن', 'Stock by warehouse'): stockRows,
        'الحسابات': accRows,
        'السندات': vRows,
        tr('القيود', 'Entries'): jRows,
      });
      _showMsg(tr('تم إنشاء ملف Excel', 'Excel file created'));
    } catch (e) {
      _showMsg(tr('تعذر التصدير: $e', 'Export failed: $e'));
    }
  }

  // ───────────────────────── PDF ─────────────────────────

  void _pdfSheet(Future<dynamic> Function() build, String name) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.print),
                title: Text(tr('طباعة / معاينة', 'Print / preview')),
                onTap: () async {
                  Navigator.pop(ctx);
                  try {
                    final bytes = await build();
                    await ExportService.printPdf(bytes, name);
                  } catch (e) {
                    _showMsg(tr('تعذر إنشاء PDF: $e', 'Could not create PDF: $e'));
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.share),
                title: Text(tr('مشاركة أو تنزيل PDF', 'Share or download PDF')),
                onTap: () async {
                  Navigator.pop(ctx);
                  try {
                    final bytes = await build();
                    await ExportService.sharePdf(bytes, name);
                  } catch (e) {
                    _showMsg(tr('تعذر إنشاء PDF: $e', 'Could not create PDF: $e'));
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  double _grossOf(Map<String, dynamic> inv) {
    double g = 0;
    for (final l in (inv['lines'] as List)) {
      g += _n(l['qty']) * _n(l['price']);
    }
    return g;
  }

  void _invoicePdfSheet(Map<String, dynamic> inv) {
    final no = inv['no'] ?? '';
    _pdfSheet(() => _invoiceBytes(inv), 'invoice-$no.pdf');
  }

  Future<Uint8List> _invoiceBytes(Map<String, dynamic> inv, {bool? thermal}) {
    final no = inv['no'] ?? '';
    final th = thermal ?? (_printFmt == '80');
    final lines = (inv['lines'] as List).map<List<String>>((l) {
      final id = (l['itemId'] as num).toInt();
      var q = _n(l['qty']);
      var p = _n(l['price']);
      var name = _itemName(id);
      final m = _n(l['mult']);
      if (m > 1) {
        final ii = _items.indexWhere((x) => (x['id'] as num).toInt() == id);
        final u2 = ii == -1 ? '' : (_items[ii]['unit2'] ?? '').toString();
        if (u2.isNotEmpty) name = '$name ($u2)';
        q = q / m;
        p = p * m;
      }
      return [
        name,
        _fmt(q),
        p.toStringAsFixed(2),
        (_n(l['qty']) * _n(l['price'])).toStringAsFixed(2),
      ];
    }).toList();
    final gross = _grossOf(inv);
    final disc = _n(inv['discount']);
    final tax = _n(inv['tax']);
    final rate = _n(inv['taxRate']);
    final total = _n(inv['total']);
    final paid = invPaid(inv);
    final net = <String>[tr('صافي الفاتورة', 'Net invoice'), total.toStringAsFixed(2), 'b'];
    final totals = <List<String>>[
      [tr('المجموع', 'Subtotal'), gross.toStringAsFixed(2)],
      if (disc > 0) [tr('الخصم', 'Discount'), disc.toStringAsFixed(2)],
      if (tax > 0)
        [tr('الضريبة', 'Tax') + ' (${_fmt(rate)}%)', tax.toStringAsFixed(2)],
      net,
      [tr('المدفوع', 'Paid'), paid.toStringAsFixed(2)],
      [tr('المتبقي', 'Remaining'), (total - paid).toStringAsFixed(2)],
    ];
    final title = tr('فاتورة ${invTypeLabel(inv['type'].toString())} رقم $no',
        '${invTypeLabel(inv['type'].toString())} invoice No. $no');
    final party = _accName(inv['accountCode'].toString());
    return ExportService.thermalPdf(
      shopName: _shopName,
      title: title,
      date: inv['date'].toString(),
      party: party,
      lines: lines,
      totals: totals,
      note: (inv['note'] ?? '').toString(),
      footer: _rcFooter,
      no: no.toString(),
      time: (inv['time'] ?? '').toString(),
      cashier: (_currentUser?['username'] ?? '').toString(),
      address: _rcAddress,
      phone: _rcPhone,
      copyLabel: tr('الأصل', 'Original'),
      discount: disc,
      qrData: '$_shopName|$no|${inv['date']}|${total.toStringAsFixed(2)}',
      format: th ? PdfPageFormat.roll80 : PdfPageFormat.a5,
      wide: !th,
    );
  }

  // ───────────────────────── نسخة احتياطية ─────────────────────────

  String _buildBackup() {
    return const JsonEncoder.withIndent('  ').convert({
      'app': 'aseel',
      'version': 4,
      'ledgerVersion': 2,
      'date': _today(),
      'shopName': _shopName,
      'taxRate': _taxRate,
      'invoiceCounter': _invoiceCounter,
      'accounts': _accounts,
      'transactions': _transactions,
      'warehouses': _warehouses,
      'items': _items,
      'invoices': _invoices,
      'moves': _moves,
      'stock': _stock,
      'journal': _journal,
      'users': _users,
      'closedDate': _closedDate,
      'waCountry': _waCountry,
      'closings': _closings,
      'groups': _groups,
      'allowNegStock': _allowNegStock,
      'installments': _installments,
    });
  }

  bool _restore(String s) {
    try {
      final m = jsonDecode(s) as Map<String, dynamic>;
      List<Map<String, dynamic>> lst(String k) => ((m[k] as List?) ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      final accs = lst('accounts');
      if (accs.isEmpty) return false;
      setState(() {
        _accounts = accs;
        _transactions = lst('transactions');
        _warehouses = lst('warehouses');
        _items = lst('items');
        _invoices = lst('invoices');
        _moves = lst('moves');
        _stock = ((m['stock'] as Map?) ?? {})
            .map((k, v) => MapEntry(k.toString(), (v as num).toDouble()));
        _journal = lst('journal');
        _users = lst('users');
        if (_users.isEmpty) {
          _users = [
            {'username': 'admin', 'pass': 'admin', 'role': 'مدير'}
          ];
        }
        _closedDate = m['closedDate']?.toString() ?? '';
        _closings = lst('closings');
        _waCountry = m['waCountry']?.toString() ?? _waCountry;
        _groups = ((m['groups'] as List?) ?? []).map((e) => e.toString()).toList();
        _installments = lst('installments');
        _allowNegStock = m['allowNegStock'] as bool? ?? _allowNegStock;
        _ensureDefaults();
        if (((m['ledgerVersion'] as num?)?.toInt() ?? 0) < 2) {
          _rebuildLedger(); // نسخة قديمة: أعد بناء القيود الصحيحة
        } else {
          _backfillJournal();
        }
        if (m['taxRate'] != null) _taxRate = _n(m['taxRate']);
        _invoiceCounter =
            (m['invoiceCounter'] as num?)?.toInt() ?? _invoices.length;
        final shop = m['shopName']?.toString();
        if (shop != null && shop.isNotEmpty) {
          _shopName = shop == 'برنامج محمد المحاسب' ? 'برنامج حِسبة - للمحاسبة والمبيعات' : shop;
        }
        _ensureDefaults();
      });
      _saveData();
      return true;
    } catch (_) {
      return false;
    }
  }

  // ───────────────────────── استعلامات وأدوات ─────────────────────────

  void _priceQuery() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PriceCheckPage(
          items: _items,
          stockOf: _itemStockTotal,
          shopName: _shopName,
        ),
      ),
    );
  }

  Future<void> _pickWarehouseThen(
      void Function(Map<String, dynamic> w) fn) async {
    if (_warehouses.length == 1) {
      fn(_warehouses.first);
      return;
    }
    final w = await pickFromList(
      context,
      title: tr('اختيار المستودع', 'Select warehouse'),
      list: _warehouses,
      titleOf: (w) => w['name'].toString(),
    );
    if (w != null) fn(w);
  }

  Future<void> _pickAccountStatement() async {
    final a = await pickFromList(
      context,
      title: tr('حركة حساب', 'Account statement'),
      list: _accounts,
      titleOf: (a) => a['name'].toString(),
      subtitleOf: (a) => a['code'].toString(),
    );
    if (a != null) _openStatement(a);
  }

  Future<void> _editPrices(bool sell) async {
    if (_items.isEmpty) {
      _showMsg(tr('لا توجد أصناف', 'No items'));
      return;
    }
    final ok = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => PriceEditPage(sell: sell, items: _items),
      ),
    );
    if (ok == true) {
      setState(() {});
      await _saveData();
      _showMsg(tr('تم حفظ الأسعار', 'Prices saved'));
    }
  }

  void _openItemMovement({Map<String, dynamic>? item}) {
    if (_items.isEmpty) {
      _showMsg(tr('لا توجد أصناف', 'No items'));
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ItemMovementPage(
          initial: item,
          items: _items,
          invoices: _invoices,
          moves: _moves,
          accounts: _accounts,
          stock: {
            for (final it in _items)
              (it['id'] as num).toInt():
                  _itemStockTotal((it['id'] as num).toInt())
          },
        ),
      ),
    );
  }

  void _openItemsTotals() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ItemsTotalsPage(
          items: _items,
          invoices: _invoices,
          stock: {
            for (final it in _items)
              (it['id'] as num).toInt():
                  _itemStockTotal((it['id'] as num).toInt())
          },
        ),
      ),
    );
  }

  // ───────────────────────── المجموعات ─────────────────────────

  Widget _groupRow(String current, ValueChanged<String> onChanged,
      {String label = tr('التصنيف', 'Category')}) {
    if (_groups.isEmpty) return const SizedBox.shrink();
    final v = _groups.contains(current) ? current : '';
    return FieldRow(
      label: label,
      child: DropdownButtonFormField<String>(
        initialValue: v,
        isExpanded: true,
        items: [
          DropdownMenuItem(value: '', child: Text(tr('بدون تصنيف', 'Uncategorized'))),
          ..._groups.map((g) => DropdownMenuItem(value: g, child: Text(g))),
        ],
        onChanged: (x) => onChanged(x ?? ''),
        decoration: const InputDecoration(border: InputBorder.none, isDense: true),
      ),
    );
  }

  Widget _groupBar(String selected, ValueChanged<String> onSelect) {
    final chips = <Widget>[
      ActionChip(
        avatar: const Icon(Icons.folder_open, size: 18),
        label: Text(tr('المجموعات', 'Groups')),
        onPressed: () => _requirePerm('accounts', _manageGroups),
      ),
      if (_groups.isNotEmpty)
        ChoiceChip(
          label: Text(tr('الكل', 'All')),
          selected: selected.isEmpty,
          onSelected: (_) => onSelect(''),
        ),
      for (final g in _groups)
        ChoiceChip(
          label: Text(g),
          selected: selected == g,
          onSelected: (_) => onSelect(selected == g ? '' : g),
        ),
    ];
    return SizedBox(
      height: 48,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        itemCount: chips.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) => chips[i],
      ),
    );
  }

  Future<String?> _askGroupName(String title, String initial) {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c,
          autofocus: true,
          decoration: InputDecoration(labelText: tr('اسم المجموعة', 'Group name')),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('إلغاء', 'Cancel'))),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, c.text.trim()),
              child: Text(tr('حفظ', 'Save'))),
        ],
      ),
    );
  }

  int _groupCount(String g) =>
      _accounts.where((a) => (a['group'] ?? '') == g).length +
      _items.where((i) => (i['group'] ?? '') == g).length;

  void _manageGroups() {
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(tr('المجموعات', 'Groups')),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                    tr('أنشئ مجموعات (مثل: جملة، مفرق، مطاعم، مشروبات) ثم اربط بها الزبائن والموردين والأصناف من شاشة تعديل كل منها.', 'Create groups (e.g. wholesale, retail, restaurants, drinks) then link customers, suppliers and items to them from each edit screen.'),
                    style: TextStyle(fontSize: 12, color: Colors.grey)),
                const SizedBox(height: 8),
                if (_groups.isEmpty)
                  Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(tr('لا توجد مجموعات بعد', 'No groups yet')),
                  )
                else
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final g in List<String>.from(_groups))
                          ListTile(
                            dense: true,
                            title: Text(g),
                            subtitle: Text(tr('مرتبطة بـ ${_groupCount(g)} عنصر', 'Linked to ${_groupCount(g)} items')),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.edit, size: 20),
                                  onPressed: () async {
                                    final n =
                                        await _askGroupName(tr('تعديل المجموعة', 'Edit group'), g);
                                    if (n == null || n.isEmpty || n == g) return;
                                    if (_groups.contains(n)) {
                                      _showMsg(tr('يوجد مجموعة بهذا الاسم', 'A group with this name already exists'));
                                      return;
                                    }
                                    setState(() {
                                      _groups[_groups.indexOf(g)] = n;
                                      for (final a in _accounts) {
                                        if (a['group'] == g) a['group'] = n;
                                      }
                                      for (final i in _items) {
                                        if (i['group'] == g) i['group'] = n;
                                      }
                                      if (_accGroupFilter == g) {
                                        _accGroupFilter = n;
                                      }
                                      if (_itemGroupFilter == g) {
                                        _itemGroupFilter = n;
                                      }
                                    });
                                    setD(() {});
                                    await _saveData();
                                  },
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete,
                                      size: 20, color: Colors.red),
                                  onPressed: () async {
                                    final yes = await showDialog<bool>(
                                      context: ctx,
                                      builder: (c2) => AlertDialog(
                                        title: Text(tr('حذف المجموعة', 'Delete group')),
                                        content: Text(
                                            tr('سيتم حذف المجموعة «$g» وإزالتها من الزبائن والأصناف المرتبطة بها (لا تُحذف الحسابات ولا الأصناف). متأكد؟', 'The group $g will be deleted and removed from linked customers and items (accounts and items are not deleted). Are you sure?')),
                                        actions: [
                                          TextButton(
                                              onPressed: () =>
                                                  Navigator.pop(c2, false),
                                              child: Text(tr('إلغاء', 'Cancel'))),
                                          ElevatedButton(
                                              onPressed: () =>
                                                  Navigator.pop(c2, true),
                                              child: Text(tr('حذف', 'Delete'))),
                                        ],
                                      ),
                                    );
                                    if (yes != true) return;
                                    setState(() {
                                      _groups.remove(g);
                                      for (final a in _accounts) {
                                        if (a['group'] == g) a['group'] = '';
                                      }
                                      for (final i in _items) {
                                        if (i['group'] == g) i['group'] = '';
                                      }
                                      if (_accGroupFilter == g) {
                                        _accGroupFilter = '';
                                      }
                                      if (_itemGroupFilter == g) {
                                        _itemGroupFilter = '';
                                      }
                                    });
                                    setD(() {});
                                    await _saveData();
                                  },
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('إغلاق', 'Close'))),
            ElevatedButton.icon(
              onPressed: () async {
                final n = await _askGroupName(tr('مجموعة جديدة', 'New group'), '');
                if (n == null || n.isEmpty) return;
                if (_groups.contains(n)) {
                  _showMsg(tr('يوجد مجموعة بهذا الاسم', 'A group with this name already exists'));
                  return;
                }
                setState(() => _groups.add(n));
                setD(() {});
                await _saveData();
              },
              icon: const Icon(Icons.add),
              label: Text(tr('مجموعة جديدة', 'New group')),
            ),
          ],
        ),
      ),
    );
  }

  void _openMovement() {
    var sv = 0.0;
    _stock.forEach((k, q) {
      final id = int.tryParse(k.split(':').last) ?? 0;
      final i = _items.indexWhere((x) => (x['id'] as num).toInt() == id);
      if (i != -1 && q > 0) sv += q * _n(_items[i]['cost']);
    });
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MovementSummaryPage(
          shopName: _shopName,
          invoices: _invoices,
          transactions: _transactions,
          journal: _journal,
          accounts: _accounts,
          stockValue: sv,
        ),
      ),
    );
  }

  void _openGroupsReport() {
    final stock = <int, double>{};
    for (final it in _items) {
      final id = (it['id'] as num).toInt();
      stock[id] = _itemStockTotal(id);
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => GroupsReportPage(
          shopName: _shopName,
          groups: List<String>.from(_groups),
          accounts: _accounts,
          items: _items,
          invoices: _invoices,
          stock: stock,
        ),
      ),
    );
  }

  // ───────────────────────── المزامنة بين الأجهزة (Supabase) ─────────────────────────


  Future<(int, String)> _httpCall(String method, String url,
      Map<String, String> headers,
      [String? body]) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await c.openUrl(method, Uri.parse(url));
      headers.forEach(req.headers.set);
      if (body != null) {
        final bytes = utf8.encode(body);
        req.contentLength = bytes.length;
        req.add(bytes);
      }
      final res = await req.close().timeout(const Duration(seconds: 60));
      final txt = await res.transform(utf8.decoder).join();
      return (res.statusCode, txt);
    } finally {
      c.close(force: true);
    }
  }

  Future<void> _syncPersist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('sync_on', _syncOn);
    await prefs.setBool('sync_owner', _cloudOwner);
    await prefs.setString('sync_sub', _acctSubText);
    await prefs.setString('sync_email', _syncEmail);
    await prefs.setString('sync_pass', _syncPass);
    await prefs.setInt('sync_ver', _syncVer);
    await prefs.setBool('sync_dirty', _syncDirty);
    await prefs.setString('sync_last', _syncLast);
    await prefs.setString('sync_co', _syncCo);
  }

  Future<String> _syncAuth() async {
    final exp = _syncTokenExp;
    final t = _syncToken;
    if (t != null &&
        exp != null &&
        exp.isAfter(DateTime.now().add(const Duration(seconds: 60)))) {
      return t;
    }
    final (code, body) = await _httpCall(
      'POST',
      '$_syncUrl/auth/v1/token?grant_type=password',
      {'apikey': _syncKey, 'Content-Type': 'application/json'},
      jsonEncode({'email': _syncEmail, 'password': _syncPass}),
    );
    if (code != 200) {
      throw Exception('فشل الدخول للسحابة ($code): تحقق من البريد وكلمة المرور');
    }
    final m = jsonDecode(body) as Map<String, dynamic>;
    _syncToken = m['access_token'].toString();
    _syncTokenExp = DateTime.now()
        .add(Duration(seconds: (m['expires_in'] as num?)?.toInt() ?? 3600));
    final u = m['user'];
    if (u is Map && u['id'] != null) _syncUid = u['id'].toString();
    await _syncRefreshAccount(_syncToken!);
    subRefreshTick.value++; // يعيد بوابة الاشتراك فحص الحساب من السيرفر
    return _syncToken!;
  }

  /// إنشاء حساب جديد (تجربة مجانية 14 يوماً تُنشأ من السيرفر).
  /// يعيد true إن كان الدخول مباشراً، و false إن كان التأكيد عبر البريد مطلوباً.
  Future<bool> _syncSignUp() async {
    final (code, body) = await _httpCall(
      'POST',
      '$_syncUrl/auth/v1/signup',
      {'apikey': _syncKey, 'Content-Type': 'application/json'},
      jsonEncode({'email': _syncEmail, 'password': _syncPass}),
    );
    if (code != 200 && code != 201) {
      var msg = '';
      try {
        final e = jsonDecode(body) as Map<String, dynamic>;
        msg = (e['msg'] ?? e['error_description'] ?? e['message'] ?? '')
            .toString();
      } catch (_) {}
      if (msg.toLowerCase().contains('already')) {
        throw Exception(tr('هذا البريد مسجل مسبقاً، استخدم «تسجيل الدخول»', 'This email is already registered, use Log in'));
      }
      if (msg.toLowerCase().contains('password')) {
        throw Exception(tr('كلمة المرور ضعيفة (6 أحرف على الأقل)', 'Weak password (at least 6 characters)'));
      }
      throw Exception('تعذر إنشاء الحساب ($code) $msg');
    }
    final m = jsonDecode(body) as Map<String, dynamic>;
    return m['access_token'] != null;
  }

  /// يقرأ حالة اشتراك الحساب وهل هو المالك (لا يوقف المزامنة عند الفشل).
  Future<void> _syncRefreshAccount(String token) async {
    try {
      final h = {
        'apikey': _syncKey,
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      };
      final (c1, b1) = await _httpCall(
        'GET',
        '$_syncUrl/rest/v1/app_subscriptions?user_id=eq.$_syncUid&select=expires_at,plan_type,is_active&limit=1',
        h,
      );
      if (c1 == 200) {
        final l = jsonDecode(b1) as List;
        if (l.isEmpty) {
          _acctSubText = tr('لا يوجد اشتراك', 'No subscription');
        } else {
          final r = l.first as Map;
          final exp = DateTime.tryParse((r['expires_at'] ?? '').toString());
          final active = r['is_active'] != false;
          final trial = (r['plan_type'] ?? '').toString() == 'trial';
          if (!active) {
            _acctSubText = tr('موقوف', 'Suspended');
          } else if (exp == null) {
            _acctSubText = tr('مفعّلة', 'Active');
          } else {
            final days = exp.difference(DateTime.now()).inDays;
            if (exp.isBefore(DateTime.now())) {
              _acctSubText = tr('منتهية', 'Expired');
            } else if (trial) {
              _acctSubText = tr('تجريبية • متبقي ${days + 1} يوم', 'Trial • ${days + 1} days left');
            } else if (exp.year >= 2099) {
              _acctSubText = tr('مفعّلة • مدى الحياة', 'Active • lifetime');
            } else {
              _acctSubText = tr(
                  'مفعّلة حتى ${exp.toLocal().toString().substring(0, 10)}',
                  'Active until ${exp.toLocal().toString().substring(0, 10)}');
            }
          }
        }
      }
      final (c2, b2) =
          await _httpCall('POST', '$_syncUrl/rest/v1/rpc/is_owner', h, '{}');
      if (c2 == 200) {
        final o = b2.trim() == 'true';
        if (o != _cloudOwner && mounted) setState(() => _cloudOwner = o);
        _cloudOwner = o;
      }
      await _syncPersist();
    } catch (_) {}
  }

  Future<Map<String, String>> _syncHeaders({bool prefer = false}) async {
    final t = await _syncAuth();
    return {
      'apikey': _syncKey,
      'Authorization': 'Bearer $t',
      'Content-Type': 'application/json',
      if (prefer) 'Prefer': 'return=representation',
    };
  }

  Future<Map<String, dynamic>> _syncFetch({bool full = false}) async {
    final cols = full ? 'version,data,updated_by' : 'version,updated_by';
    final h = await _syncHeaders();
    final (code, body) = await _httpCall(
      'GET',
      '$_syncUrl/rest/v1/shop_data?user_id=eq.$_syncUid&select=$cols',
      h,
    );
    if (code != 200) {
      throw Exception('تعذر قراءة السحابة ($code) — تأكد من تشغيل ملف SQL في Supabase');
    }
    final l = jsonDecode(body) as List;
    if (l.isEmpty) {
      // حساب جديد لا توجد له بيانات بعد
      return {'version': 0, 'data': '', 'updated_by': ''};
    }
    return Map<String, dynamic>.from(l.first as Map);
  }

  /// true = رُفعت البيانات، false = تعارض (تغيّر الإصدار على السحابة).
  Future<bool> _syncPush() async {
    final next = _syncVer + 1;
    final h = await _syncHeaders(prefer: true);
    final payload = {
      'version': next,
      'data': _buildBackup(),
      'updated_by': _currentUser?['username']?.toString() ?? '',
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    final (code, body) = _syncVer == 0
        ? await _httpCall(
            'POST',
            '$_syncUrl/rest/v1/shop_data?on_conflict=user_id&select=version',
            {
              ...h,
              'Prefer': 'return=representation,resolution=ignore-duplicates'
            },
            jsonEncode({...payload, 'user_id': _syncUid}),
          )
        : await _httpCall(
            'PATCH',
            '$_syncUrl/rest/v1/shop_data?user_id=eq.$_syncUid&version=eq.$_syncVer&select=version',
            h,
            jsonEncode(payload),
          );
    if (code != 200 && code != 201) throw Exception('تعذر رفع البيانات ($code)');
    final l = jsonDecode(body) as List;
    if (l.isEmpty) return false;
    _syncVer = next;
    _syncDirty = false;
    _syncLast = DateTime.now().toString().substring(0, 16);
    await _syncPersist();
    return true;
  }

  Future<bool> _syncPullApply(Map<String, dynamic> row) async {
    final data = (row['data'] ?? '').toString();
    if (data.trim().isEmpty) return false;
    _syncApplying = true;
    final ok = _restore(data);
    _syncApplying = false;
    if (!ok) return false;
    _syncVer = (row['version'] as num).toInt();
    _syncDirty = false;
    _syncLast = DateTime.now().toString().substring(0, 16);
    await _syncPersist();
    return true;
  }

  void _syncMark() {
    if (!_syncOn || _syncApplying || _syncCo != _coId) return;
    _syncDirty = true;
    _syncPersist();
    _syncDebounce?.cancel();
    _syncDebounce = Timer(const Duration(seconds: 3), () => _syncTick());
  }

  /// يفحص السحابة: يرفع التعديلات المحلية، أو يسحب تعديلات الأجهزة الأخرى.
  Future<void> _syncTick({bool manual = false}) async {
    if (!_syncOn || _syncBusy || !mounted || _syncCo != _coId) return;
    _syncBusy = true;
    try {
      final row = await _syncFetch();
      final rv = (row['version'] as num).toInt();
      if (rv == _syncVer) {
        if (_syncDirty) {
          final ok = await _syncPush();
          if (!ok) await _syncConflict();
        }
        _syncStatusText = tr('متزامن', 'Synced');
        if (manual) _showMsg(tr('البيانات متزامنة', 'Data is synced'));
      } else if (rv > _syncVer) {
        if (_syncDirty) {
          await _syncConflict();
        } else if (manual || (ModalRoute.of(context)?.isCurrent ?? true)) {
          final full = await _syncFetch(full: true);
          if (await _syncPullApply(full)) {
            _syncStatusText = tr('متزامن', 'Synced');
            _showMsg(tr('تم تحديث البيانات من جهاز آخر', 'Data updated from another device'));
          }
        }
      } else {
        await _syncConflict(); // السحابة أقدم من هذا الجهاز
      }
    } catch (e) {
      _syncStatusText = tr('تعذر الاتصال', 'Could not connect');
      if (manual) _showMsg('$e');
    } finally {
      _syncBusy = false;
    }
  }

  Future<void> _syncConflict() async {
    if (_syncAsking || !mounted) return;
    _syncAsking = true;
    final c = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(tr('تعارض في البيانات', 'Data conflict')),
        content: Text(
            tr('تغيّرت البيانات على السحابة من جهاز آخر، ويوجد على هذا الجهاز تعديلات لم تُرفع. ', 'Data changed in the cloud from another device, and this device has unsynced changes. ') +
            tr('لا يمكن دمج الاثنين تلقائياً. اختر النسخة المعتمدة:', 'The two cannot be merged automatically. Choose the version to keep:')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'cloud_keep'),
              child: Text(tr('اعتماد السحابة مع حفظ نسخة من بياناتي', 'Use the cloud and keep a copy of my data'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'cloud'),
              child: Text(tr('اعتماد السحابة فقط', 'Use the cloud only'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'local'),
              child: Text(tr('اعتماد بيانات هذا الجهاز', 'Use this device data'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'later'),
              child: Text(tr('لاحقاً', 'Later'))),
        ],
      ),
    );
    _syncAsking = false;
    if (c == null || c == 'later') return;
    try {
      if (c == 'local') {
        final row = await _syncFetch();
        _syncVer = (row['version'] as num).toInt();
        final ok = await _syncPush();
        _showMsg(ok ? tr('تم رفع بيانات هذا الجهاز', 'This device data was uploaded') : tr('تعذر الرفع، حاول مجدداً', 'Upload failed, try again'));
      } else {
        if (c == 'cloud_keep') await _saveBackupToDevice();
        final full = await _syncFetch(full: true);
        final ok = await _syncPullApply(full);
        _showMsg(ok ? tr('تم اعتماد بيانات السحابة', 'Cloud data adopted') : tr('السحابة فارغة', 'The cloud is empty'));
      }
    } catch (e) {
      _showMsg('$e');
    }
  }

  /// يربط هذا الجهاز بالسحابة لأول مرة.
  Future<bool> _syncConnect() async {
    _syncToken = null;
    _syncTokenExp = null;
    _syncBusy = true;
    try {
      final row = await _syncFetch(full: true);
      final rv = (row['version'] as num).toInt();
      final data = (row['data'] ?? '').toString().trim();
      final remoteEmpty = rv == 0 || data.isEmpty || data == '{}';
      final localEmpty =
          _invoices.isEmpty && _transactions.isEmpty && _items.isEmpty;
      _syncVer = rv;
      if (remoteEmpty) {
        final ok = await _syncPush();
        _showMsg(ok
            ? tr('تم رفع بيانات هذا الجهاز إلى السحابة', 'This device data was uploaded to the cloud')
            : tr('تعذر الرفع، حاول مجدداً', 'Upload failed, try again'));
        return ok;
      }
      if (localEmpty) {
        final ok = await _syncPullApply(row);
        _showMsg(ok ? tr('تم تحميل البيانات من السحابة', 'Data downloaded from the cloud') : tr('تعذر تحميل البيانات', 'Could not download the data'));
        return ok;
      }
      final c = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('توجد بيانات في الجهاز وفي السحابة', 'There is data on the device and in the cloud')),
          content: Text(
              tr('أي نسخة تريد اعتمادها؟ النسخة الأخرى ستُستبدل. يُنصح بأخذ نسخة احتياطية أولاً.', 'Which copy do you want to keep? The other copy will be replaced. A backup first is recommended.')),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('إلغاء', 'Cancel'))),
            TextButton(
                onPressed: () => Navigator.pop(ctx, 'cloud'),
                child: Text(tr('اعتماد السحابة', 'Use the cloud'))),
            ElevatedButton(
                onPressed: () => Navigator.pop(ctx, 'local'),
                child: Text(tr('اعتماد هذا الجهاز', 'Use this device'))),
          ],
        ),
      );
      if (c == null) return false;
      if (c == 'cloud') {
        final ok = await _syncPullApply(row);
        _showMsg(ok ? tr('تم تحميل البيانات من السحابة', 'Data downloaded from the cloud') : tr('تعذر تحميل البيانات', 'Could not download the data'));
        return ok;
      }
      final ok = await _syncPush();
      _showMsg(ok ? tr('تم رفع بيانات هذا الجهاز', 'This device data was uploaded') : tr('تعذر الرفع، حاول مجدداً', 'Upload failed, try again'));
      return ok;
    } catch (e) {
      _showMsg('$e');
      return false;
    } finally {
      _syncBusy = false;
    }
  }

  void _openSync() {
    final mailC = TextEditingController(text: _syncEmail);
    final passC = TextEditingController(text: _syncPass);
    var working = false;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          Future<void> go(bool signup) async {
            final mail = mailC.text.trim();
            if (mail.isEmpty || passC.text.isEmpty) {
              _showMsg(tr('أدخل البريد الإلكتروني وكلمة المرور', 'Enter email and password'));
              return;
            }
            setD(() => working = true);
            _syncCo = _coId;
            _syncUrl = kSubUrl;
            _syncKey = kSubKey;
            _syncEmail = mail;
            _syncPass = passC.text;
            _syncToken = null;
            _syncTokenExp = null;
            var ok = false;
            try {
              if (signup) {
                final direct = await _syncSignUp();
                if (!direct) {
                  _showMsg(
                      tr('تم إنشاء الحساب. افتح بريدك واضغط رابط التأكيد ثم اضغط «تسجيل الدخول»', 'Account created. Open your email, tap the confirmation link, then tap Log in'));
                  if (ctx.mounted) setD(() => working = false);
                  return;
                }
              }
              ok = await _syncConnect();
            } catch (e) {
              _showMsg('$e'.replaceFirst('Exception: ', ''));
            }
            if (ok) {
              setState(() {
                _syncOn = true;
                _syncStatusText = tr('متزامن', 'Synced');
              });
            }
            await _syncPersist();
            if (ctx.mounted) {
              if (ok) {
                Navigator.pop(ctx);
              } else {
                setD(() => working = false);
              }
            }
          }

          return AlertDialog(
            title: Text(tr('حساب السحابة والمزامنة', 'Cloud account and sync')),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _syncOn
                        ? (_syncCo == _coId
                            ? 'مفعّلة • $_syncStatusText${_syncLast.isEmpty ? '' : '\nآخر مزامنة: $_syncLast'}'
                            : tr('مفعّلة لشركة أخرى. اضغط «تسجيل الدخول» لنقلها إلى هذه الشركة', 'Enabled for another company. Tap Log in to move it to this company'))
                        : tr('غير مفعّلة', 'Not enabled'),
                    style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: _syncOn ? Colors.green.shade700 : Colors.grey),
                  ),
                  if (_acctSubText.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(tr('الاشتراك: $_acctSubText', 'Subscription: $_acctSubText'),
                          style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: _acctSubText.startsWith(tr('مفعّلة', 'Active'))
                                  ? Colors.green.shade700
                                  : (_acctSubText.startsWith(tr('تجريبية', 'Trial'))
                                      ? Colors.orange.shade800
                                      : Colors.red.shade700))),
                    ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: mailC,
                    keyboardType: TextInputType.emailAddress,
                    decoration:
                        InputDecoration(labelText: tr('البريد الإلكتروني', 'Email')),
                  ),
                  TextField(
                    controller: passC,
                    obscureText: true,
                    decoration:
                        InputDecoration(labelText: tr('كلمة المرور', 'Password')),
                  ),
                  const SizedBox(height: 8),
                  Text(
                      tr('استخدم نفس البريد وكلمة المرور على كل جهاز لتتزامن بياناتك بين أجهزتك فقط. بياناتك مفصولة تماماً عن باقي المشتركين.', 'Use the same email and password on every device so your data syncs between your devices only. Your data is completely separated from other subscribers.'),
                      style: TextStyle(fontSize: 12, color: Colors.grey)),
                ],
              ),
            ),
            actions: [
              if (_syncOn)
                TextButton(
                  onPressed: () async {
                    setState(() => _syncOn = false);
                    await _syncPersist();
                    if (ctx.mounted) Navigator.pop(ctx);
                    _showMsg(tr('أُوقفت المزامنة على هذا الجهاز', 'Sync stopped on this device'));
                  },
                  child: Text(tr('إيقاف', 'Stop')),
                ),
              if (_syncOn)
                TextButton(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await _syncTick(manual: true);
                  },
                  child: Text(tr('مزامنة الآن', 'Sync now')),
                ),
              TextButton(
                onPressed: working ? null : () => go(true),
                child: Text(tr('إنشاء حساب جديد (تجربة مجانية 14 يوماً)', 'Create new account (14-day free trial)')),
              ),
              ElevatedButton(
                onPressed: working ? null : () => go(false),
                child: Text(working ? tr('جاري الاتصال...', 'Connecting...') : tr('تسجيل الدخول', 'Log in')),
              ),
            ],
          );
        },
      ),
    );
  }

  // ───── النسخ الاحتياطي التلقائي (Drive / بريد / واتساب عبر نافذة المشاركة) ─────

  Future<bool> _shareBackup() async {
    try {
      final name = 'HISBA_backup_${_today()}.json';
      final bytes = Uint8List.fromList(utf8.encode(_buildBackup()));
      final ok = await Printing.sharePdf(
        bytes: bytes,
        filename: name,
        subject: 'نسخة احتياطية - $_shopName - ${_today()}',
        body: 'نسخة احتياطية من $_shopName بتاريخ ${_today()}',
      );
      if (!ok) return false;
      setState(() => _bkLast = _today());
      await _saveData();
      return true;
    } catch (e) {
      _showMsg(tr('تعذرت المشاركة: $e', 'Sharing failed: $e'));
      return false;
    }
  }

  Future<bool> _saveBackupToDevice() async {
    try {
      await ExportService.saveBackupFile(
          'HISBA_backup_${_today()}', _buildBackup());
      setState(() => _bkLast = _today());
      await _saveData();
      _showMsg(tr('تم حفظ ملف النسخة الاحتياطية', 'Backup file saved'));
      return true;
    } catch (e) {
      _showMsg(tr('تعذر حفظ الملف: $e', 'Could not save the file: $e'));
      return false;
    }
  }

  bool _bkDue() {
    if (_bkFreq == 'off') return false;
    if (_bkLast.isEmpty) return true;
    final last = DateTime.tryParse(_bkLast);
    if (last == null) return true;
    final days = DateTime.now().difference(last).inDays;
    return days >= (_bkFreq == 'daily' ? 1 : 7);
  }

  /// يُستدعى بعد الدخول: إن حان موعد النسخة يظهر تنبيه بزرّين (إرسال / حفظ).
  void _autoBackupCheck() {
    if (_bkAsking || !_bkDue()) return;
    if (_currentUser?['role'] == 'كاشير') return;
    if (_invoices.isEmpty && _transactions.isEmpty) return;
    _bkAsking = true;
    Future.delayed(const Duration(milliseconds: 900), () {
      if (!mounted) {
        _bkAsking = false;
        return;
      }
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('حان موعد النسخة الاحتياطية', 'Time for a backup')),
          content: Text(_bkLast.isEmpty
              ? tr('لم تؤخذ نسخة احتياطية بعد. احفظ نسخة الآن لحماية بياناتك.', 'No backup has been taken yet. Save a backup now to protect your data.')
              : 'آخر نسخة كانت بتاريخ $_bkLast. احفظ نسخة جديدة الآن.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('لاحقاً', 'Later'))),
            TextButton(
              onPressed: () async {
                Navigator.pop(ctx);
                await _saveBackupToDevice();
              },
              child: Text(tr('حفظ على الجهاز', 'Save to device')),
            ),
            ElevatedButton.icon(
              onPressed: () async {
                Navigator.pop(ctx);
                final ok = await _shareBackup();
                if (ok) _showMsg(tr('تمت مشاركة النسخة الاحتياطية', 'Backup shared'));
              },
              icon: const Icon(Icons.cloud_upload),
              label: Text(tr('إرسال (Drive / بريد)', 'Send (Drive / email)')),
            ),
          ],
        ),
      ).whenComplete(() => _bkAsking = false);
    });
  }

  void _openBackup() {
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(tr('نسخة احتياطية', 'Backup')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                    tr('احفظ نسخة كاملة من بياناتك (حسابات، فواتير، أصناف، مخازن...). ', 'Save a full copy of your data (accounts, invoices, items, warehouses...). ') +
                    tr('اضغط «إرسال» ثم اختر Google Drive أو Gmail لحفظها خارج الجهاز.', 'Tap Send then choose Google Drive or Gmail to keep it off the device.')),
                const SizedBox(height: 8),
                Text(
                  _bkLast.isEmpty
                      ? tr('لم تؤخذ نسخة بعد', 'No backup yet')
                      : 'آخر نسخة: $_bkLast',
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: _bkDue() ? Colors.red : Colors.green.shade700),
                ),
                const Divider(height: 24),
                Text(tr('التذكير التلقائي عند الدخول:', 'Automatic reminder on login:')),
                DropdownButton<String>(
                  value: _bkFreq,
                  isExpanded: true,
                  items: [
                    DropdownMenuItem(value: 'daily', child: Text(tr('كل يوم', 'Every day'))),
                    DropdownMenuItem(value: 'weekly', child: Text(tr('كل أسبوع', 'Every week'))),
                    DropdownMenuItem(value: 'off', child: Text(tr('إيقاف', 'Stop'))),
                  ],
                  onChanged: (v) async {
                    setState(() => _bkFreq = v ?? 'weekly');
                    setD(() {});
                    await _saveData();
                  },
                ),
                const SizedBox(height: 4),
                Text(
                    tr('تنبيه: النسخة تحتوي بيانات المستخدمين وكلمات المرور، فاحفظها في حسابك الخاص فقط.', 'Warning: the backup contains users and passwords, so keep it in your own account only.'),
                    style: TextStyle(fontSize: 12, color: Colors.grey)),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: _buildBackup()));
                if (ctx.mounted) Navigator.pop(ctx);
                _showMsg(tr('تم نسخ النسخة الاحتياطية إلى الحافظة', 'Backup copied to the clipboard'));
              },
              child: Text(tr('نسخ', 'Copy')),
            ),
            TextButton(
              onPressed: () async {
                Navigator.pop(ctx);
                await _saveBackupToDevice();
              },
              child: Text(tr('حفظ كملف', 'Save as file')),
            ),
            ElevatedButton.icon(
              onPressed: () async {
                Navigator.pop(ctx);
                final ok = await _shareBackup();
                if (ok) _showMsg(tr('تمت مشاركة النسخة الاحتياطية', 'Backup shared'));
              },
              icon: const Icon(Icons.cloud_upload),
              label: Text(tr('إرسال', 'Send')),
            ),
          ],
        ),
      ),
    );
  }

  void _openRestore() {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('استعادة نسخة', 'Restore backup')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                  tr('افتح ملف النسخة (.json) وانسخ محتواه كله، ثم الصقه هنا. ', 'Open the backup file (.json), copy all its content, then paste it here. ') +
                  tr('تنبيه: ستُستبدل كل البيانات الحالية.', 'Warning: all current data will be replaced.')),
              const SizedBox(height: 8),
              TextField(
                controller: ctrl,
                maxLines: 6,
                decoration: InputDecoration(
                    border: OutlineInputBorder(), hintText: tr('الصق النسخة هنا', 'Paste the backup here')),
              ),
              TextButton.icon(
                onPressed: () async {
                  final d = await Clipboard.getData('text/plain');
                  ctrl.text = d?.text ?? '';
                },
                icon: const Icon(Icons.paste),
                label: Text(tr('لصق من الحافظة', 'Paste from clipboard')),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('إلغاء', 'Cancel'))),
          ElevatedButton(
            onPressed: () {
              if (_restore(ctrl.text.trim())) {
                Navigator.pop(ctx);
                _showMsg(tr('تمت الاستعادة بنجاح', 'Restore completed successfully'));
              } else {
                _showMsg(tr('النسخة غير صالحة', 'Invalid backup'));
              }
            },
            child: Text(tr('استعادة', 'Restore')),
          ),
        ],
      ),
    );
  }

  // ───────────────────────── السندات ─────────────────────────

  int? _addVoucher(String type, String code, double amount, String note,
      {String? date}) {
    final vd = (date == null || date.isEmpty) ? _today() : date;
    if (_closedDate.isNotEmpty && vd.compareTo(_closedDate) <= 0) {
      _showMsg(tr('الفترة مقفلة، لا يمكن قيد سندات بتاريخ $vd', 'The period is closed, cannot record vouchers dated $vd'));
      return null;
    }
    int? out;
    setState(() {
      final idx = _accounts.indexWhere((a) => a['code'] == code);
      if (idx == -1) return;
      final target = _accounts[idx];
      target['_before'] = _n(target['balance']);
      final isReceipt = type == 'سند قبض';
      final vid = _newId();
      out = vid;

      // القيد المزدوج: قبض = مدين صندوق / دائن الحساب، صرف = العكس
      _postJournal(
        '$type - ${note.isEmpty ? 'بدون بيان' : note}',
        isReceipt
            ? [
                [kCash, amount, 0],
                [code, 0, amount],
              ]
            : [
                [code, amount, 0],
                [kCash, 0, amount],
              ],
        src: 'VOUCHER',
        srcId: vid,
        date: vd,
      );

      final signed = isReceipt ? amount : -amount;
      final accDelta = _n(target['balance']) - _n(target['_before']);

      _transactions.insert(0, {
        'id': vid,
        'no': _transactions.length + 1,
        'type': type,
        'account': '$code - ${target['name']}',
        'accountCode': code,
        'accDelta': accDelta,
        'amount': signed,
        'note': note.isEmpty ? 'بدون بيان' : note,
        'date': vd,
      });
    });
    _saveData();
    return out;
  }

  Widget _dateRow(BuildContext ctx, TextEditingController c,
          {String label = tr('التاريخ', 'Date')}) =>
      tfRow(
        label,
        c,
        readOnly: true,
        suffix: const Icon(Icons.edit_calendar, color: kBlue),
        onTap: () async {
          final d = await showDatePicker(
            context: ctx,
            initialDate: DateTime.tryParse(c.text) ?? DateTime.now(),
            firstDate: DateTime(2020),
            lastDate: DateTime(2100),
          );
          if (d != null) c.text = d.toString().split(' ').first;
        },
      );

  /// تعديل سند (قبض/صرف/مصروف): نوع، حساب، مبلغ، تاريخ، بيان.
  Future<void> _editVoucher(Map<String, dynamic> t) async {
    final id = (t['id'] as num).toInt();
    final oldDate = t['date'].toString();
    if (_closedDate.isNotEmpty && oldDate.compareTo(_closedDate) <= 0) {
      _showMsg(tr('هذه الفترة مقفلة، لا يمكن تعديل سندات فيها', 'This period is closed, cannot edit vouchers in it'));
      return;
    }
    final linked = t['invId'] != null || t['instId'] != null;
    var type = t['type'].toString();
    var code = t['accountCode']?.toString() ??
        t['account'].toString().split(' - ').first;
    final amountCtrl = TextEditingController(text: _fmt(_n(t['amount']).abs()));
    final noteCtrl = TextEditingController(
        text: t['note'].toString() == 'بدون بيان' ? '' : t['note'].toString());
    final dateCtrl = TextEditingController(text: oldDate);
    final res = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setD) {
            final accI = _accounts.indexWhere((a) => a['code'].toString() == code);
            final accName = accI == -1 ? code : _accounts[accI]['name'].toString();
            return FormShell(
              title: 'تعديل $type رقم ${t['no'] ?? ''}',
              onSave: () {
                final amt = _parse(amountCtrl.text);
                if (amt <= 0) {
                  _showMsg(tr('أدخل مبلغاً صحيحاً أكبر من صفر', 'Enter a valid amount greater than zero'));
                  return;
                }
                if (accI == -1) {
                  _showMsg(tr('الحساب غير موجود', 'Account not found'));
                  return;
                }
                final nd = dateCtrl.text.trim();
                if (_closedDate.isNotEmpty && nd.compareTo(_closedDate) <= 0) {
                  _showMsg(tr('الفترة مقفلة، اختر تاريخاً بعد $_closedDate', 'The period is closed, choose a date after $_closedDate'));
                  return;
                }
                Navigator.pop(ctx, true);
              },
              children: [
                FormSection(title: tr('بيانات السند', 'Voucher details'), children: [
                  FieldRow(
                    label: tr('نوع السند', 'Voucher type'),
                    child: DropdownButtonFormField<String>(
                      key: ValueKey('vt$type$linked'),
                      initialValue: type,
                      isExpanded: true,
                      items: [
                        DropdownMenuItem(value: 'سند قبض', child: Text(tr('سند قبض', 'Receipt voucher'))),
                        DropdownMenuItem(value: 'سند صرف', child: Text(tr('سند صرف', 'Payment voucher'))),
                      ],
                      onChanged: linked ? null : (v) => setD(() => type = v ?? type),
                      decoration: const InputDecoration(
                          border: InputBorder.none, isDense: true),
                    ),
                  ),
                  FieldRow(
                    label: tr('الحساب', 'Account'),
                    child: InkWell(
                      onTap: linked
                          ? null
                          : () async {
                              final a = await pickFromList(
                                ctx,
                                title: tr('اختيار الحساب', 'Select account'),
                                list: _accounts
                                    .where((x) => x['code'] != kCash)
                                    .toList(),
                                titleOf: (x) => x['name'].toString(),
                                subtitleOf: (x) => x['code'].toString(),
                              );
                              if (a != null) setD(() => code = a['code'].toString());
                            },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(accName),
                      ),
                    ),
                  ),
                  tfRow(tr('المبلغ', 'Amount'), amountCtrl,
                      keyboard: const TextInputType.numberWithOptions(decimal: true), readOnly: linked),
                  _dateRow(ctx, dateCtrl),
                  tfRow(tr('البيان', 'Details'), noteCtrl),
                ]),
                if (linked)
                  Padding(
                    padding: EdgeInsets.all(8),
                    child: Text(
                        tr('هذا السند مرتبط بفاتورة أو قسط، فالحساب والمبلغ والنوع مقفلة. لتغييرها احذف السند وأنشئ سنداً جديداً.', 'This voucher is linked to an invoice or installment, so the account, amount and type are locked. To change them delete the voucher and create a new one.'),
                        style: TextStyle(fontSize: 12, color: Colors.black54)),
                  ),
              ],
            );
          },
        ),
      ),
    );
    if (res != true) return;
    final amt = _parse(amountCtrl.text);
    final nd = dateCtrl.text.trim();
    final note = noteCtrl.text.trim();
    setState(() {
      _reverseJournalFor(id, tr('تعديل', 'Edit'));
      final ai = _accounts.indexWhere((a) => a['code'].toString() == code);
      final before = _n(_accounts[ai]['balance']);
      t['type'] = type;
      t['accountCode'] = code;
      t['account'] = '$code - ${_accounts[ai]['name']}';
      t['date'] = nd;
      t['note'] = note.isEmpty ? 'بدون بيان' : note;
      t['amount'] = type == 'سند قبض' ? amt : -amt;
      _postJournal('$type - ${t['note']}', _voucherJournalLines(t),
          src: 'VOUCHER', srcId: id, date: nd);
      t['accDelta'] = _n(_accounts[ai]['balance']) - before;
    });
    await _saveData();
    _showMsg(tr('تم تعديل السند', 'Voucher updated'));
  }

  Future<void> _deleteVoucher(Map<String, dynamic> t) async {
    final id = (t['id'] as num).toInt();
    if (_closedDate.isNotEmpty &&
        t['date'].toString().compareTo(_closedDate) <= 0) {
      _showMsg(tr('هذه الفترة مقفلة، لا يمكن حذف سندات فيها', 'This period is closed, cannot delete vouchers in it'));
      return;
    }
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('حذف السند', 'Delete voucher')),
        content: Text(
            'حذف ${t['type']} رقم ${t['no'] ?? ''} بمبلغ ${_fmt(_n(t['amount']).abs())}؟ سيُعكس أثره على الحسابات والصندوق.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('إلغاء', 'Cancel'))),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('حذف', 'Delete'))),
        ],
      ),
    );
    if (yes != true) return;
    setState(() {
      _reverseJournalFor(id, tr('حذف', 'Delete'));
      if (t['invId'] != null) {
        final ii = _invoices.indexWhere((i) => i['id'] == t['invId']);
        if (ii != -1) {
          final left = _n(_invoices[ii]['settled']) - _n(t['settledAmt']);
          _invoices[ii]['settled'] = left < 0 ? 0.0 : left;
        }
      }
      if (t['instId'] != null) {
        final pi = _installments.indexWhere((p) => p['id'] == t['instId']);
        if (pi != -1) {
          final its = (_installments[pi]['items'] as List);
          final k = (t['instIdx'] as num?)?.toInt() ?? -1;
          if (k >= 0 && k < its.length) {
            final left = _n(its[k]['paid']) - _n(t['instAmt']);
            its[k]['paid'] = left < 0 ? 0.0 : left;
          }
        }
      }
      _transactions.removeWhere((x) => x['id'] == t['id']);
    });
    await _saveData();
    _showMsg(tr('تم حذف السند', 'Voucher deleted'));
  }

  List<Map<String, dynamic>> _expenseAccounts() => _accounts
      .where((a) => a['type'] == 'مصروفات' && a['code'] != kCogs)
      .toList();

  void _openVoucherDialog() {
    String type = 'سند قبض'; // سند قبض / سند صرف / مصروف
    var options = _accounts.where((a) => a['code'] != kCash).toList();
    String code = options.first['code'].toString();
    final amountCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    final dateCtrl = TextEditingController(text: _today());
    int? settleId;

    List<Map<String, dynamic>> openInv() {
      if (type == 'مصروف') return [];
      final want = type == 'سند قبض' ? 'SALE' : 'PURCHASE';
      return _invoices
          .where((i) =>
              i['type'] == want &&
              i['accountCode']?.toString() == code &&
              _n(i['total']) - invPaid(i) > 0.005)
          .toList();
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setD) => FormShell(
            title: tr('سند قبض / صرف / مصروف', 'Receipt / payment / expense voucher'),
            onSave: () {
              final val = _parse(amountCtrl.text);
              if (options.isEmpty) {
                _showMsg(tr('لا يوجد حساب مقابل', 'No counter account'));
                return;
              }
              if (val > 0) {
                final vid = _addVoucher(type == 'مصروف' ? 'سند صرف' : type,
                    code, val, noteCtrl.text.trim(),
                    date: dateCtrl.text.trim());
                if (vid != null && settleId != null) {
                  final ii = _invoices.indexWhere((i) => i['id'] == settleId);
                  if (ii != -1) {
                    final inv = _invoices[ii];
                    final rest = _n(inv['total']) - invPaid(inv);
                    final amt = val > rest ? rest : val;
                    setState(() {
                      inv['settled'] = _n(inv['settled']) + amt;
                      final ti = _transactions.indexWhere((x) => x['id'] == vid);
                      if (ti != -1) {
                        _transactions[ti]['invId'] = settleId;
                        _transactions[ti]['settledAmt'] = amt;
                        _transactions[ti]['note'] =
                            '${_transactions[ti]['note']} (فاتورة #${inv['no']})';
                      }
                    });
                    _saveData();
                  }
                }
                Navigator.pop(ctx);
              } else {
                _showMsg(tr('أدخل مبلغاً صحيحاً أكبر من صفر', 'Enter a valid amount greater than zero'));
              }
            },
            children: [
              FormSection(title: tr('بيانات السند', 'Voucher details'), children: [
                FieldRow(
                  label: tr('نوع السند', 'Voucher type'),
                  child: DropdownButtonFormField<String>(
                    initialValue: type,
                    isExpanded: true,
                    items: ['سند قبض', 'سند صرف', 'مصروف']
                        .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                        .toList(),
                    onChanged: (v) => setD(() {
                      settleId = null;
                      type = v!;
                      options = type == 'مصروف'
                          ? _expenseAccounts()
                          : _accounts.where((a) => a['code'] != kCash).toList();
                      if (options.isNotEmpty) code = options.first['code'].toString();
                    }),
                    decoration: const InputDecoration(
                        border: InputBorder.none, isDense: true),
                  ),
                ),
                FieldRow(
                  label: type == 'مصروف' ? 'بند المصروف' : 'الحساب',
                  child: DropdownButtonFormField<String>(
                    key: ValueKey('$type$code'),
                    initialValue: code,
                    isExpanded: true,
                    items: options
                        .map((a) => DropdownMenuItem(
                            value: a['code'].toString(),
                            child: Text('${a['code']} - ${a['name']}',
                                overflow: TextOverflow.ellipsis)))
                        .toList(),
                    onChanged: (v) => setD(() {
                      code = v!;
                      settleId = null;
                    }),
                    decoration: const InputDecoration(
                        border: InputBorder.none, isDense: true),
                  ),
                ),
                if (openInv().isNotEmpty)
                  FieldRow(
                    label: tr('تسديد فاتورة', 'Invoice payment'),
                    child: DropdownButtonFormField<int?>(
                      key: ValueKey('inv$type$code'),
                      initialValue: settleId,
                      isExpanded: true,
                      items: [
                        DropdownMenuItem<int?>(
                            value: null, child: Text(tr('دفعة عامة على الحساب', 'General payment on account'))),
                        ...openInv().map((i) => DropdownMenuItem<int?>(
                            value: (i['id'] as num).toInt(),
                            child: Text(
                                '#${i['no']} - ${i['date']} - متبقي ${_money(_n(i['total']) - invPaid(i))}',
                                overflow: TextOverflow.ellipsis))),
                      ],
                      onChanged: (v) => setD(() {
                        settleId = v;
                        if (v != null && amountCtrl.text.trim().isEmpty) {
                          final inv = _invoices.firstWhere((i) => i['id'] == v);
                          amountCtrl.text =
                              _fmt(_n(inv['total']) - invPaid(inv));
                        }
                      }),
                      decoration: const InputDecoration(
                          border: InputBorder.none, isDense: true),
                    ),
                  ),
                if (type == 'مصروف')
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      icon: const Icon(Icons.add),
                      label: Text(tr('بند مصروف جديد', 'New expense item')),
                      onPressed: () async {
                        final acc = await _addExpenseCategoryDialog();
                        if (acc == null) return;
                        setD(() {
                          options = _expenseAccounts();
                          code = acc['code'].toString();
                        });
                      },
                    ),
                  ),
                tfRow(tr('المبلغ', 'Amount'), amountCtrl, keyboard: const TextInputType.numberWithOptions(decimal: true), autofocus: true),
                _dateRow(ctx, dateCtrl),
                tfRow(tr('البيان', 'Details'), noteCtrl),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  /// كود جديد لبند مصروف (5109 فما فوق).
  String _nextExpenseCode() {
    var max = 5108;
    for (final a in _accounts) {
      final c = a['code'].toString();
      final n = int.tryParse(c) ?? 0;
      if (c.length == 4 && c.startsWith('51') && n > max && n < 5190) max = n;
    }
    return '${max + 1}';
  }

  Future<Map<String, dynamic>?> _addExpenseCategoryDialog() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text(tr('بند مصروف جديد', 'New expense item')),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            decoration: InputDecoration(labelText: tr('اسم البند', 'Item name')),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('إلغاء', 'Cancel'))),
            ElevatedButton(
                onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
                child: Text(tr('إضافة', 'Add'))),
          ],
        ),
      ),
    );
    if (name == null || name.isEmpty) return null;
    if (_accounts.any((a) => a['name'].toString() == name)) {
      _showMsg(tr('يوجد حساب بهذا الاسم مسبقاً', 'An account with this name already exists'));
      return null;
    }
    final acc = {
      'code': _nextExpenseCode(),
      'name': name,
      'type': 'مصروفات',
      'balance': 0.0,
    };
    setState(() => _accounts.add(acc));
    await _saveData();
    return acc;
  }

  // ───────────────────────── سند سريع من كشف الحساب ─────────────────────────

  Future<void> _quickVoucher(Map<String, dynamic> acc) async {
    final code = acc['code'].toString();
    if (code == kCash) {
      _showMsg(tr('لا يمكن إصدار سند على حساب الصندوق نفسه', 'Cannot issue a voucher on the cash account itself'));
      return;
    }
    if (_closedDate.isNotEmpty && _today().compareTo(_closedDate) <= 0) {
      _showMsg(tr('الفترة مقفلة، لا يمكن قيد سندات بتاريخ اليوم أو قبله', 'The period is closed, cannot record vouchers dated today or earlier'));
      return;
    }
    final t = acc['type'].toString();
    final isPayment = t == 'خصوم' || t == 'مصروفات';
    final vType = isPayment ? 'سند صرف' : 'سند قبض';
    final bal = _n(acc['balance']);
    final amountCtrl = TextEditingController(
        text: bal > 0.005 ? bal.toStringAsFixed(2) : '');
    final noteCtrl = TextEditingController();
    final qDate = TextEditingController(text: _today());
    var printAfter = true;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (ctx, setD) => AlertDialog(
            title: Text('$vType - ${acc['name']}'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(tr('الرصيد الحالي: ${bal.toStringAsFixed(2)}', 'Current balance: ${bal.toStringAsFixed(2)}')),
                  TextField(
                    controller: amountCtrl,
                    autofocus: true,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(labelText: tr('المبلغ', 'Amount')),
                  ),
                  TextField(
                    controller: noteCtrl,
                    decoration:
                        InputDecoration(labelText: tr('البيان (اختياري)', 'Note (optional)')),
                  ),
                  TextField(
                    controller: qDate,
                    readOnly: true,
                    decoration: InputDecoration(
                        labelText: tr('التاريخ', 'Date'),
                        suffixIcon: Icon(Icons.edit_calendar)),
                    onTap: () async {
                      final d = await showDatePicker(
                        context: ctx,
                        initialDate: DateTime.tryParse(qDate.text) ?? DateTime.now(),
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2100),
                      );
                      if (d != null) qDate.text = d.toString().split(' ').first;
                    },
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: printAfter,
                    onChanged: (v) => setD(() => printAfter = v ?? true),
                    title: Text(tr('طباعة السند بعد الحفظ', 'Print voucher after saving')),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(tr('إلغاء', 'Cancel'))),
              ElevatedButton(
                onPressed: () {
                  if (_parse(amountCtrl.text) <= 0) {
                    _showMsg(tr('أدخل مبلغاً صحيحاً أكبر من صفر', 'Enter a valid amount greater than zero'));
                    return;
                  }
                  Navigator.pop(ctx, true);
                },
                child: Text(tr('حفظ', 'Save')),
              ),
            ],
          ),
        ),
      ),
    );
    if (ok != true) return;
    final id = _addVoucher(vType, code, _parse(amountCtrl.text),
        noteCtrl.text.trim(),
        date: qDate.text.trim());
    if (id == null || !mounted) return;
    final v = _transactions.firstWhere((x) => x['id'] == id,
        orElse: () => <String, dynamic>{});
    Navigator.pop(context); // أغلق الكشف القديم
    _openStatement(acc); // وأعد فتحه محدّثاً
    if (printAfter && v.isNotEmpty) _printVoucher(v, acc);
  }

  void _printVoucher(Map<String, dynamic> t, [Map<String, dynamic>? acc]) {
    final code = t['accountCode']?.toString() ?? '';
    final a = acc ??
        _accounts.firstWhere((x) => x['code'].toString() == code,
            orElse: () => <String, dynamic>{});
    _pdfSheet(
      () => ExportService.receiptPdf(
        shopName: _shopName,
        isReceipt: t['type'].toString() == 'سند قبض',
        no: '${t['no'] ?? ''}',
        date: t['date'].toString(),
        party: a.isEmpty ? t['account'].toString() : a['name'].toString(),
        amount: _n(t['amount']).abs().toStringAsFixed(2),
        note: t['note'].toString(),
        balanceAfter: a.isEmpty ? '' : _n(a['balance']).toStringAsFixed(2),
      ),
      'voucher-${t['no'] ?? t['id']}.pdf',
    );
  }

  // ───────────────────────── الحسابات ─────────────────────────

  /// كود جديد لزبون (1201NNN) أو مورد (2101NNN).
  String _nextPartyCode(bool customer) {
    final prefix = customer ? '1201' : '2101';
    var max = 0;
    for (final a in _accounts) {
      final c = a['code'].toString();
      if (c.length == 7 && c.startsWith(prefix)) {
        final n = int.tryParse(c.substring(4)) ?? 0;
        if (n > max) max = n;
      }
    }
    return '$prefix${(max + 1).toString().padLeft(3, '0')}';
  }

  /// نافذة إضافة زبون أو مورد. تعيد الحساب الجديد أو null عند الإلغاء.
  Future<Map<String, dynamic>?> _addPartyDialog({bool customer = true}) async {
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final limitCtrl = TextEditingController();
    final addrCtrl = TextEditingController();
    final taxCtrl = TextEditingController();
    final opDebit = TextEditingController();
    final opCredit = TextEditingController();
    var tier = 'retail';
    var grp = '';
    var isCustomer = customer;
    final res = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setD) => FormShell(
            title: isCustomer ? tr('زبون جديد', 'New customer') : tr('مورد جديد', 'New supplier'),
            onSave: () {
              final name = nameCtrl.text.trim();
              if (name.isEmpty) {
                _showMsg(tr('أدخل الاسم', 'Enter the name'));
                return;
              }
              if (_accounts.any((a) => a['name'].toString() == name)) {
                _showMsg(tr('يوجد حساب بهذا الاسم مسبقاً', 'An account with this name already exists'));
                return;
              }
              Navigator.pop(ctx, {
                'code': _nextPartyCode(isCustomer),
                'name': name,
                'type': isCustomer ? 'أصول' : 'خصوم',
                'balance': 0.0,
                'party': isCustomer ? 'customer' : 'supplier',
                'phone': phoneCtrl.text.trim(),
                'creditLimit': isCustomer ? _parse(limitCtrl.text) : 0.0,
                'priceTier': isCustomer ? tier : 'retail',
                'group': grp,
                'address': addrCtrl.text.trim(),
                'taxNo': taxCtrl.text.trim(),
                'openDebit': _parse(opDebit.text),
                'openCredit': _parse(opCredit.text),
              });
            },
            children: [
              FormSection(title: tr('بيانات الحساب', 'Account details'), children: [
                FieldRow(
                  label: tr('النوع', 'Type'),
                  child: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(value: true, label: Text(tr('زبون', 'Customer'))),
                      ButtonSegment(value: false, label: Text(tr('مورد', 'Supplier'))),
                    ],
                    selected: {isCustomer},
                    onSelectionChanged: (v) => setD(() => isCustomer = v.first),
                  ),
                ),
                tfRow(tr('الاسم', 'Name'), nameCtrl, autofocus: true),
                tfRow(tr('الهاتف', 'Phone'), phoneCtrl,
                    keyboard: TextInputType.phone, hint: tr('اختياري', 'Optional')),
                tfRow(tr('العنوان', 'Address'), addrCtrl, hint: tr('اختياري', 'Optional')),
                tfRow(tr('الرقم الضريبي', 'Tax number'), taxCtrl, hint: tr('اختياري', 'Optional')),
                _groupRow(grp, (v) => grp = v, label: tr('المجموعة', 'Group')),
              ]),
              _openingSection(opDebit, opCredit, () => setD(() {})),
              if (isCustomer)
                FormSection(title: tr('الائتمان والأسعار', 'Credit and prices'), children: [
                  tfRow(tr('حد الائتمان', 'Credit limit'), limitCtrl,
                      keyboard: const TextInputType.numberWithOptions(decimal: true), hint: tr('0 = بدون حد', '0 = no limit')),
                  FieldRow(
                    label: tr('فئة السعر', 'Price tier'),
                    child: DropdownButtonFormField<String>(
                      initialValue: tier,
                      isExpanded: true,
                      items: [
                        DropdownMenuItem(value: 'retail', child: Text(tr('مفرد', 'Retail'))),
                        DropdownMenuItem(value: 'wholesale', child: Text(tr('جملة', 'Wholesale'))),
                      ],
                      onChanged: (v) => tier = v ?? 'retail',
                      decoration: const InputDecoration(
                          border: InputBorder.none, isDense: true),
                    ),
                  ),
                ]),
            ],
          ),
        ),
      ),
    );
    if (res == null) return null;
    final od = _n(res['openDebit']);
    final oc = _n(res['openCredit']);
    setState(() {
      _accounts.add(res);
      if ((od - oc).abs() > 0.005) {
        _setOpening(res, od, oc);
      } else {
        res['openDebit'] = 0.0;
        res['openCredit'] = 0.0;
      }
    });
    await _saveData();
    return res;
  }

  static const _systemCodes = [
    kCash,
    kOpening,
    '1201',
    '2101',
    kTax,
    kSales,
    kExpenses,
    kInventory,
    kCogs,
    kCashDiff,
  ];

  bool _accountUsed(String code) {
    if (_invoices.any((i) => i['accountCode']?.toString() == code)) return true;
    final ai = _accounts.indexWhere((a) => a['code'].toString() == code);
    final openId = ai == -1 ? null : (_accounts[ai]['openId'] as num?)?.toInt();
    for (final e in _journal) {
      if (openId != null && (e['srcId'] as num?)?.toInt() == openId) continue;
      for (final l in (e['lines'] as List)) {
        if (l['code'].toString() == code) return true;
      }
    }
    return false;
  }

  Future<void> _editAccount(Map<String, dynamic> acc) async {
    final code = acc['code'].toString();
    final isSystem = _systemCodes.contains(code);
    final nameCtrl = TextEditingController(text: acc['name'].toString());
    final phoneCtrl =
        TextEditingController(text: (acc['phone'] ?? '').toString());
    final hasLimit = !isSystem && acc['type'] == 'أصول';
    var tierEdit = (acc['priceTier'] ?? 'retail').toString();
    var grpEdit = (acc['group'] ?? '').toString();
    final isParty = acc['party'] != null;
    final limitCtrl = TextEditingController(
        text: _n(acc['creditLimit']) > 0 ? _fmt(_n(acc['creditLimit'])) : '');
    final addrCtrl =
        TextEditingController(text: (acc['address'] ?? '').toString());
    final taxCtrl = TextEditingController(text: (acc['taxNo'] ?? '').toString());
    final opDebit = TextEditingController(
        text: _n(acc['openDebit']) > 0 ? _fmt(_n(acc['openDebit'])) : '');
    final opCredit = TextEditingController(
        text: _n(acc['openCredit']) > 0 ? _fmt(_n(acc['openCredit'])) : '');
    final ok = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setD) => FormShell(
          title: tr('تعديل الحساب $code', 'Edit account $code'),
          onSave: () => Navigator.pop(ctx, true),
          children: [
            FormSection(title: tr('بيانات الحساب', 'Account details'), children: [
              tfRow(tr('الاسم', 'Name'), nameCtrl),
              if (!isSystem)
                tfRow(tr('الهاتف', 'Phone'), phoneCtrl, keyboard: TextInputType.phone),
              if (isParty) tfRow(tr('العنوان', 'Address'), addrCtrl),
              if (isParty) tfRow(tr('الرقم الضريبي', 'Tax number'), taxCtrl),
              if (isParty) _groupRow(grpEdit, (v) => grpEdit = v, label: tr('المجموعة', 'Group')),
            ]),
            if (isParty) _openingSection(opDebit, opCredit, () => setD(() {})),
            if (hasLimit)
              FormSection(title: tr('الائتمان والأسعار', 'Credit and prices'), children: [
                tfRow(tr('حد الائتمان', 'Credit limit'), limitCtrl,
                    keyboard: const TextInputType.numberWithOptions(decimal: true), hint: tr('0 = بدون حد', '0 = no limit')),
                FieldRow(
                  label: tr('فئة السعر', 'Price tier'),
                  child: DropdownButtonFormField<String>(
                    initialValue: tierEdit,
                    isExpanded: true,
                    items: [
                      DropdownMenuItem(value: 'retail', child: Text(tr('مفرد', 'Retail'))),
                      DropdownMenuItem(value: 'wholesale', child: Text(tr('جملة', 'Wholesale'))),
                    ],
                    onChanged: (v) => tierEdit = v ?? 'retail',
                    decoration: const InputDecoration(
                        border: InputBorder.none, isDense: true),
                  ),
                ),
              ]),
          ],
        )),
      ),
    );
    if (ok != true) return;
    final name = nameCtrl.text.trim();
    if (name.isEmpty) {
      _showMsg(tr('الاسم مطلوب', 'Name is required'));
      return;
    }
    if (_accounts.any((a) => a['code'] != code && a['name'].toString() == name)) {
      _showMsg(tr('يوجد حساب بهذا الاسم مسبقاً', 'An account with this name already exists'));
      return;
    }
    setState(() {
      acc['name'] = name;
      if (!isSystem) acc['phone'] = phoneCtrl.text.trim();
      if (isParty) {
        acc['group'] = grpEdit;
        acc['address'] = addrCtrl.text.trim();
        acc['taxNo'] = taxCtrl.text.trim();
        final nd = _parse(opDebit.text);
        final nc = _parse(opCredit.text);
        if ((nd - _n(acc['openDebit'])).abs() > 0.004 ||
            (nc - _n(acc['openCredit'])).abs() > 0.004) {
          _setOpening(acc, nd, nc);
        }
      }
      if (hasLimit) {
        acc['creditLimit'] = _parse(limitCtrl.text);
        acc['priceTier'] = tierEdit;
      }
    });
    await _saveData();
    _showMsg(tr('تم تعديل الحساب', 'Account updated'));
  }

  void _ensureOpeningAccount() {
    if (_accounts.any((a) => a['code'].toString() == kOpening)) return;
    _accounts.add({
      'code': kOpening,
      'name': 'أرصدة افتتاحية (رأس المال)',
      'type': 'خصوم',
      'balance': 0.0,
    });
  }

  /// يضبط الرصيد الافتتاحي لزبون/مورد: debit = مدين/عليه، credit = دائن/له.
  /// يُسجَّل بقيد مزدوج مقابل حساب الأرصدة الافتتاحية، ويُعكس القديم عند التعديل.
  void _setOpening(Map<String, dynamic> acc, double debit, double credit) {
    final oldId = (acc['openId'] as num?)?.toInt();
    if (oldId != null) _reverseJournalFor(oldId, tr('تعديل رصيد افتتاحي', 'Edit opening balance'));
    acc['openDebit'] = debit;
    acc['openCredit'] = credit;
    final net = _r2(debit - credit);
    if (net.abs() < 0.005) {
      acc['openId'] = null;
      return;
    }
    _ensureOpeningAccount();
    final id = oldId ?? _newId();
    acc['openId'] = id;
    acc['openDate'] = (acc['openDate'] ?? _today()).toString();
    final code = acc['code'].toString();
    _postJournal(
      'رصيد افتتاحي - ${acc['name']}',
      net > 0
          ? [
              [code, net, 0],
              [kOpening, 0, net],
            ]
          : [
              [kOpening, -net, 0],
              [code, 0, -net],
            ],
      src: 'OPENING',
      srcId: id,
      date: acc['openDate'].toString(),
    );
  }

  void _removeOpening(Map<String, dynamic> acc) {
    final id = (acc['openId'] as num?)?.toInt();
    if (id == null) return;
    _reverseJournalFor(id, tr('حذف', 'Delete'));
    _journal.removeWhere((e) => (e['srcId'] as num?)?.toInt() == id);
    acc['openId'] = null;
  }

  Widget _openingSection(TextEditingController d, TextEditingController c,
      VoidCallback onChange) {
    final net = _parse(d.text) - _parse(c.text);
    return FormSection(title: tr('الرصيد الافتتاحي', 'Opening balance'), children: [
      tfRow(tr('مدين / عليه', 'Debit / owed by'), d,
          keyboard: const TextInputType.numberWithOptions(decimal: true), hint: '0', onChanged: (_) => onChange()),
      tfRow(tr('دائن / له', 'Credit / owed to'), c,
          keyboard: const TextInputType.numberWithOptions(decimal: true), hint: '0', onChanged: (_) => onChange()),
      FieldRow(
        label: tr('الرصيد الافتتاحي', 'Opening balance'),
        child: Container(
          alignment: AlignmentDirectional.centerStart,
          color: const Color(0xFFF1F3F6),
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
          child: Text(
            '${_money(net.abs())}${net > 0.005 ? tr('  مدين', '  Debit') : net < -0.005 ? tr('  دائن', '  Credit') : ''}',
            style: const TextStyle(
                color: kBlue, fontSize: 17, fontWeight: FontWeight.bold),
          ),
        ),
      ),
    ]);
  }

  Future<void> _editAccountPerm(Map<String, dynamic> acc) async {
    if (!_can('accounts')) {
      _showMsg('صلاحيتك الحالية (${_currentUser?['role']}) لا تسمح بتعديل الحسابات');
      return;
    }
    await _editAccount(acc);
  }

  Future<void> _deleteAccountPerm(Map<String, dynamic> acc) async {
    if (!_can('delete')) {
      _showMsg('صلاحيتك الحالية (${_currentUser?['role']}) لا تسمح بالحذف');
      return;
    }
    await _deleteAccount(acc);
  }

  Future<void> _deleteAccount(Map<String, dynamic> acc) async {
    final code = acc['code'].toString();
    if (_systemCodes.contains(code)) {
      _showMsg(tr('هذا حساب أساسي في النظام ولا يمكن حذفه', 'This is a core system account and cannot be deleted'));
      return;
    }
    if (_accountUsed(code)) {
      _showMsg(tr('لا يمكن حذف حساب عليه فواتير أو حركات. يمكنك تعديل اسمه فقط', 'Cannot delete an account with invoices or movements. You can only edit its name'));
      return;
    }
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('حذف الحساب', 'Delete account')),
        content: Text('حذف «${acc['name']}»؟'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('إلغاء', 'Cancel'))),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('حذف', 'Delete'))),
        ],
      ),
    );
    if (yes != true) return;
    setState(() {
      _removeOpening(acc);
      _accounts.removeWhere((a) => a['code'].toString() == code);
    });
    await _saveData();
    _showMsg(tr('تم حذف الحساب', 'Account deleted'));
  }

  /// فحص حد الائتمان قبل حفظ فاتورة بيع آجلة. true = المتابعة.
  Future<bool> _creditOk(
      String code, double rest, Map<String, dynamic>? old) async {
    final i = _accounts.indexWhere((a) => a['code'].toString() == code);
    if (i == -1) return true;
    final acc = _accounts[i];
    final limit = _n(acc['creditLimit']);
    if (limit <= 0) return true;
    var cur = _n(acc['balance']);
    if (old != null && old['accountCode']?.toString() == code) {
      final oRest = _n(old['total']) - _n(old['paid']);
      if (old['type'] == 'SALE') cur -= oRest;
      if (old['type'] == 'SALE_RETURN') cur += oRest;
    }
    final after = cur + rest;
    if (after <= limit + 0.005) return true;
    final canOverride = _can('accounts');
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text(tr('تجاوز حد الائتمان', 'Credit limit exceeded')),
          content: Text(
              'الزبون «${acc['name']}»\nحد الائتمان: ${limit.toStringAsFixed(2)}\n'
              'الرصيد الحالي: ${cur.toStringAsFixed(2)}\n'
              'الرصيد بعد الفاتورة: ${after.toStringAsFixed(2)}'
              '${canOverride ? '' : '\n\nيلزم موافقة المدير أو المحاسب.'}'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('إلغاء', 'Cancel'))),
            if (canOverride)
              ElevatedButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(tr('متابعة رغم ذلك', 'Continue anyway'))),
          ],
        ),
      ),
    );
    return r == true;
  }

  void _openAccountChooser() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.person_add),
                title: Text(tr('زبون جديد', 'New customer')),
                onTap: () {
                  Navigator.pop(ctx);
                  _addPartyDialog(customer: true);
                },
              ),
              ListTile(
                leading: const Icon(Icons.local_shipping),
                title: Text(tr('مورد جديد', 'New supplier')),
                onTap: () {
                  Navigator.pop(ctx);
                  _addPartyDialog(customer: false);
                },
              ),
              ListTile(
                leading: const Icon(Icons.payments),
                title: Text(tr('بند مصروف جديد', 'New expense item')),
                onTap: () {
                  Navigator.pop(ctx);
                  _addExpenseCategoryDialog();
                },
              ),
              ListTile(
                leading: const Icon(Icons.account_tree),
                title: Text(tr('حساب جديد في الشجرة', 'New account in the tree')),
                onTap: () {
                  Navigator.pop(ctx);
                  _openAccountDialog();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openAccountDialog() {
    final codeCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    String cat = 'أصول';

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('حساب جديد في الشجرة', 'New account in the tree')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: codeCtrl,
                keyboardType: TextInputType.number,
                decoration:
                    InputDecoration(labelText: tr('رقم الحساب (مثال: 1205)', 'Account number (e.g. 1205)')),
              ),
              TextField(
                controller: nameCtrl,
                decoration: InputDecoration(labelText: tr('اسم الحساب', 'Account name')),
              ),
              DropdownButtonFormField<String>(
                initialValue: cat,
                items: ['أصول', 'خصوم', 'إيرادات', 'مصروفات']
                    .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                    .toList(),
                onChanged: (v) => cat = v!,
                decoration: InputDecoration(labelText: tr('التصنيف', 'Category')),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('إلغاء', 'Cancel'))),
          ElevatedButton(
            onPressed: () {
              final code = codeCtrl.text.trim();
              final name = nameCtrl.text.trim();
              if (code.isEmpty || name.isEmpty) {
                _showMsg(tr('أكمل رقم واسم الحساب', 'Complete the account number and name'));
                return;
              }
              if (_accounts.any((a) => a['code'] == code)) {
                _showMsg(tr('رقم الحساب موجود مسبقاً', 'Account number already exists'));
                return;
              }
              setState(() => _accounts.add(
                  {'code': code, 'name': name, 'type': cat, 'balance': 0.0}));
              _saveData();
              Navigator.pop(ctx);
            },
            child: Text(tr('إضافة', 'Add')),
          ),
        ],
      ),
    );
  }

  // ───────────────────────── كشف الحساب ─────────────────────────

  void _openStatement(Map<String, dynamic> acc) {
    final code = acc['code'].toString();
    final type = acc['type'].toString();
    final debitNature = type == 'أصول' || type == 'مصروفات';
    final rows = <Map<String, dynamic>>[];

    // كشف الحساب من دفتر القيود (يشمل الفواتير والمرتجعات والسندات والجرد)
    for (final e in _journal) {
      for (final l in (e['lines'] as List)) {
        if (l['code'].toString() != code) continue;
        final d = _n(l['debit']);
        final c = _n(l['credit']);
        rows.add({
          'ts': (e['id'] as num?)?.toInt() ?? 0,
          'date': e['date'],
          'desc': e['desc'],
          'delta': debitNature ? d - c : c - d,
        });
      }
    }

    rows.sort((a, b) => (a['ts'] as int).compareTo(b['ts'] as int));
    double run = 0;
    for (final r in rows) {
      run += _n(r['delta']);
      r['balance'] = run;
    }

    final title = '${acc['code']} - ${acc['name']}';
    final balance = _n(acc['balance']);

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => StatementPage(
          title: title,
          balance: balance,
          rows: rows,
          voucherLabel: code == kCash
              ? null
              : (type == 'خصوم' || type == 'مصروفات')
                  ? tr('سند دفع', 'Payment voucher')
                  : 'سند قبض',
          onVoucher: () => _quickVoucher(acc),
          onWhatsapp: (type == 'أصول' || type == 'خصوم')
              ? () => _whatsappRemind(acc)
              : null,
          onPdf: () => _pdfSheet(
            () => ExportService.statementPdf(
              shopName: _shopName,
              title: title,
              balance: balance.toStringAsFixed(2),
              rows: rows
                  .map<List<String>>((r) => [
                        r['date'].toString(),
                        r['desc'].toString(),
                        _n(r['delta']).toStringAsFixed(2),
                        _n(r['balance']).toStringAsFixed(2),
                      ])
                  .toList(),
            ),
            'statement-$code.pdf',
          ),
        ),
      ),
    );
  }

  // ───────────────────────── المخازن ─────────────────────────

  void _openWarehouseDialog({Map<String, dynamic>? wh}) {
    final nameCtrl = TextEditingController(text: wh?['name']?.toString() ?? '');
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(wh == null ? tr('مخزن جديد', 'New warehouse') : tr('تعديل المخزن', 'Edit warehouse')),
        content: TextField(
          controller: nameCtrl,
          decoration: InputDecoration(labelText: tr('اسم المخزن', 'Warehouse name')),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('إلغاء', 'Cancel'))),
          ElevatedButton(
            onPressed: () {
              final name = nameCtrl.text.trim();
              if (name.isEmpty) {
                _showMsg(tr('أدخل اسم المخزن', 'Enter the warehouse name'));
                return;
              }
              setState(() {
                if (wh == null) {
                  _warehouses.add({'id': _newId(), 'name': name});
                } else {
                  wh['name'] = name;
                }
              });
              _saveData();
              Navigator.pop(ctx);
            },
            child: Text(tr('حفظ', 'Save')),
          ),
        ],
      ),
    );
  }

  /// جرد مخزن: يُدخل المستخدم الكمية الفعلية، وتُسوَّى الفروقات.
  Future<void> _openCount(Map<String, dynamic> w) async {
    if (_items.isEmpty) {
      _showMsg(tr('لا توجد أصناف للجرد', 'No items to count'));
      return;
    }
    final wid = (w['id'] as num).toInt();
    final system = <int, double>{
      for (final it in _items)
        (it['id'] as num).toInt():
            _stock[_key(wid, (it['id'] as num).toInt())] ?? 0.0
    };
    final result = await Navigator.push<List<Map<String, dynamic>>>(
      context,
      MaterialPageRoute(
        builder: (_) => StockCountPage(
          warehouseName: w['name'].toString(),
          items: _items,
          system: system,
        ),
      ),
    );
    if (result == null) return;
    if (result.isEmpty) {
      _showMsg(tr('لا توجد فروقات في الجرد', 'No count differences'));
      return;
    }
    setState(() {
      double value = 0;
      for (final l in result) {
        final iid = (l['itemId'] as num).toInt();
        _stock[_key(wid, iid)] = _n(l['counted']);
        value += _n(l['diff']) * _n(l['cost']);
      }
      // العجز مصروف والزيادة ربح، بقيد مزدوج مع حساب المخزون
      final mid = _newId();
      if (value.abs() > 0.005) {
        _postJournal('تسوية جرد - ${w['name']}', _countJournalLines(value),
            src: 'COUNT', srcId: mid);
      }
      _moves.insert(0, {
        'id': mid,
        'type': 'COUNT',
        'date': _today(),
        'warehouseId': wid,
        'lines': result,
        'value': value,
      });
    });
    _saveData();
    _showMsg(tr('تمت تسوية الجرد (${result.length} صنف)', 'Count settled (${result.length} items)'));
  }

  void _openTransferDialog() {
    if (_warehouses.length < 2) {
      _showMsg(tr('أضف مخزناً ثانياً أولاً', 'Add a second warehouse first'));
      return;
    }
    if (_items.isEmpty) {
      _showMsg(tr('أضف صنفاً أولاً', 'Add an item first'));
      return;
    }
    int from = (_warehouses[0]['id'] as num).toInt();
    int to = (_warehouses[1]['id'] as num).toInt();
    int item = (_items.first['id'] as num).toInt();
    final qtyCtrl = TextEditingController();

    List<DropdownMenuItem<int>> whItems() => _warehouses
        .map((w) => DropdownMenuItem<int>(
            value: (w['id'] as num).toInt(), child: Text(w['name'].toString())))
        .toList();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('تحويل بين المخازن', 'Transfer between warehouses')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<int>(
                initialValue: from,
                isExpanded: true,
                items: whItems(),
                onChanged: (v) => from = v!,
                decoration: InputDecoration(labelText: tr('من مخزن', 'From warehouse')),
              ),
              DropdownButtonFormField<int>(
                initialValue: to,
                isExpanded: true,
                items: whItems(),
                onChanged: (v) => to = v!,
                decoration: InputDecoration(labelText: tr('إلى مخزن', 'To warehouse')),
              ),
              DropdownButtonFormField<int>(
                initialValue: item,
                isExpanded: true,
                items: _items
                    .map((it) => DropdownMenuItem<int>(
                        value: (it['id'] as num).toInt(),
                        child: Text(it['name'].toString(),
                            overflow: TextOverflow.ellipsis)))
                    .toList(),
                onChanged: (v) => item = v!,
                decoration: InputDecoration(labelText: tr('الصنف', 'Item')),
              ),
              TextField(
                controller: qtyCtrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: tr('الكمية', 'Quantity')),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('إلغاء', 'Cancel'))),
          ElevatedButton(
            onPressed: () {
              final qty = _parse(qtyCtrl.text);
              if (from == to) {
                _showMsg(tr('اختر مخزنين مختلفين', 'Choose two different warehouses'));
                return;
              }
              if (qty <= 0) {
                _showMsg(tr('أدخل كمية أكبر من صفر', 'Enter a quantity greater than zero'));
                return;
              }
              final avail = _stock[_key(from, item)] ?? 0.0;
              if (qty > avail + 0.000001) {
                _showMsg(tr('المتاح في المخزن المصدر ${_fmt(avail)} فقط', 'Only ${_fmt(avail)} available in the source warehouse'));
                return;
              }
              setState(() {
                _stock[_key(from, item)] = avail - qty;
                _stock[_key(to, item)] = (_stock[_key(to, item)] ?? 0.0) + qty;
                _moves.insert(0, {
                  'id': _newId(),
                  'type': 'TRANSFER',
                  'date': _today(),
                  'fromId': from,
                  'toId': to,
                  'itemId': item,
                  'qty': qty,
                });
              });
              _saveData();
              Navigator.pop(ctx);
              _showMsg(tr('تم التحويل', 'Transfer completed'));
            },
            child: Text(tr('تحويل', 'Transfer')),
          ),
        ],
      ),
    );
  }

  void _openMoves() {
    final rows = _moves.map<Map<String, String>>((m) {
      if (m['type'] == 'COUNT') {
        final lines = (m['lines'] as List);
        final v = _n(m['value']);
        return {
          'title': 'جرد - ${_whName((m['warehouseId'] as num).toInt())}',
          'subtitle':
              '${m['date']} | ${lines.length} صنف بفروقات | قيمة الفروقات ${v.toStringAsFixed(2)}',
          'kind': 'COUNT',
        };
      }
      return {
        'title':
            'تحويل ${_itemName((m['itemId'] as num).toInt())}: ${_fmt(_n(m['qty']))}',
        'subtitle':
            '${m['date']} | من ${_whName((m['fromId'] as num).toInt())} إلى ${_whName((m['toId'] as num).toInt())}',
        'kind': 'TRANSFER',
      };
    }).toList();
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => StockMovesPage(rows: rows)),
    );
  }

  // ───────────────────────── الأصناف ─────────────────────────

  void _openItemDialog(
      {Map<String, dynamic>? item,
      List<Map<String, dynamic>>? siblings,
      bool replace = false}) {
    final nameCtrl =
        TextEditingController(text: item?['name']?.toString() ?? '');
    final unitCtrl =
        TextEditingController(text: item?['unit']?.toString() ?? 'قطعة');
    final costCtrl =
        TextEditingController(text: item == null ? '' : _fmt(_n(item['cost'])));
    final priceCtrl = TextEditingController(
        text: item == null ? '' : _fmt(_n(item['price'])));
    final minCtrl = TextEditingController(
        text: item == null ? '' : _fmt(_n(item['minQty'])));
    final wholeCtrl = TextEditingController(
        text: item == null || _n(item['wholesale']) == 0
            ? ''
            : _fmt(_n(item['wholesale'])));
    final expCtrl =
        TextEditingController(text: (item?['expiry'] ?? '').toString());
    final barCtrl =
        TextEditingController(text: (item?['barcode'] ?? '').toString());
    final unit2Ctrl =
        TextEditingController(text: (item?['unit2'] ?? '').toString());
    final factorCtrl = TextEditingController(
        text: _n(item?['factor']) > 0 ? _fmt(_n(item?['factor'])) : '');
    var grp = (item?['group'] ?? '').toString();
    Map<String, dynamic>? current = item;

    final route = MaterialPageRoute(
        builder: (ctx) {
          bool save() {
            final item = current;
            final name = nameCtrl.text.trim();
            if (name.isEmpty) {
              _showMsg(tr('أدخل اسم المادة', 'Enter the item name'));
              return false;
            }
            final unit =
                unitCtrl.text.trim().isEmpty ? 'قطعة' : unitCtrl.text.trim();
            final bar = barCtrl.text.trim();
            if (bar.isNotEmpty &&
                _items.any((x) =>
                    x != item && (x['barcode'] ?? '').toString() == bar)) {
              _showMsg(tr('هذا الباركود مستخدم لمادة أخرى', 'This barcode is used by another item'));
              return false;
            }
            final unit2 = unit2Ctrl.text.trim();
            final factor = _parse(factorCtrl.text);
            if (unit2.isNotEmpty && factor <= 0) {
              _showMsg(tr('أدخل عدد الوحدات الأساسية داخل ${unit2Ctrl.text.trim()}', 'Enter the number of base units inside ${unit2Ctrl.text.trim()}'));
              return false;
            }
            setState(() {
              if (item == null) {
                final nm = {
                  'id': _newId(),
                  'name': name,
                  'unit': unit,
                  'cost': _parse(costCtrl.text),
                  'price': _parse(priceCtrl.text),
                  'wholesale': _parse(wholeCtrl.text),
                  'minQty': _parse(minCtrl.text),
                  'expiry': expCtrl.text.trim(),
                  'barcode': bar,
                  'group': grp,
                  'unit2': unit2,
                  'factor': unit2.isEmpty ? 0.0 : factor,
                };
                _items.add(nm);
                current = nm;
              } else {
                item['name'] = name;
                item['unit'] = unit;
                item['cost'] = _parse(costCtrl.text);
                item['price'] = _parse(priceCtrl.text);
                item['wholesale'] = _parse(wholeCtrl.text);
                item['minQty'] = _parse(minCtrl.text);
                item['expiry'] = expCtrl.text.trim();
                item['barcode'] = bar;
                item['group'] = grp;
                item['unit2'] = unit2;
                item['factor'] = unit2.isEmpty ? 0.0 : factor;
              }
            });
            _saveData();
            return true;
          }

          void go(int delta) {
            final list = siblings ?? _items;
            final cur = current;
            final i = cur == null ? -1 : list.indexOf(cur);
            final j = i + delta;
            if (cur == null || j < 0 || j >= list.length) {
              _showMsg(delta > 0 ? tr('هذه آخر مادة', 'This is the last item') : tr('هذه أول مادة', 'This is the first item'));
              return;
            }
            if (!save()) return;
            _openItemDialog(
                item: list[j], siblings: siblings, replace: true);
          }

          return FormShell(
          title: current == null ? tr('مادة جديدة', 'New item') : nameCtrl.text.trim().isEmpty ? tr('تعديل المادة', 'Edit item') : nameCtrl.text.trim(),
          actions: [
            if (current != null) ...[
              TextButton(
                  onPressed: () => go(-1),
                  child: Text(tr('السابق', 'Previous'),
                      style: TextStyle(color: Colors.white))),
              TextButton(
                  onPressed: () => go(1),
                  child: Text(tr('التالي', 'Next'),
                      style: TextStyle(color: Colors.white))),
            ],
          ],
          onSave: () async {
            if (!save()) return;
            final choice = await showDialog<String>(
              context: ctx,
              builder: (dc) => Directionality(
                textDirection: TextDirection.rtl,
                child: SimpleDialog(
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6)),
                  children: [
                    for (final o in [
                      ('new', tr('فتح نافذة جديدة', 'Open a new window')),
                      ('close', tr('إغلاق النافذة الحالية فقط', 'Close the current window only')),
                      ('stay', tr('البقاء ضمن النافذة الحالية', 'Stay in the current window')),
                    ])
                      SimpleDialogOption(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 24, vertical: 14),
                        onPressed: () => Navigator.pop(dc, o.$1),
                        child:
                            Text(o.$2, style: const TextStyle(fontSize: 16)),
                      ),
                  ],
                ),
              ),
            );
            if (!ctx.mounted) return;
            if (choice == 'new') {
              _openItemDialog(replace: true);
            } else if (choice == 'stay') {
              setState(() {});
            } else {
              Navigator.pop(ctx);
            }
          },
          children: [
            FormSection(title: tr('بيانات المادة', 'Item details'), children: [
              tfRow(tr('اسم المادة', 'Item name'), nameCtrl, autofocus: current == null),
              tfRow(
                tr('الباركود', 'Barcode'),
                barCtrl,
                hint: tr('اختياري', 'Optional'),
                suffix: IconButton(
                  tooltip: tr('مسح بالكاميرا', 'Scan with camera'),
                  icon: const Icon(Icons.qr_code_scanner, color: kBlue),
                  onPressed: () async {
                    final c = await Navigator.push<String>(
                      ctx,
                      MaterialPageRoute(
                        builder: (_) => BarcodeScannerPage(
                            title: tr('مسح باركود المادة', 'Scan item barcode'), single: true),
                      ),
                    );
                    if (c != null) barCtrl.text = c;
                  },
                ),
              ),
              tfRow(tr('الوحدة', 'Unit'), unitCtrl),
              tfRow(tr('الوحدة الثانوية', 'Secondary unit'), unit2Ctrl, hint: tr('علبة / كرتونة (اختياري)', 'Box / carton (optional)')),
              tfRow(tr('تحتوي على', 'Contains'), factorCtrl,
                  keyboard: const TextInputType.numberWithOptions(decimal: true), hint: tr('عدد الوحدات الأساسية، مثال 12', 'Number of base units, e.g. 12')),
              _groupRow(grp, (v) => grp = v),
            ]),
            FormSection(title: tr('الأسعار', 'Prices'), children: [
              tfRow(tr('سعر الشراء', 'Purchase price'), costCtrl, keyboard: const TextInputType.numberWithOptions(decimal: true), hint: tr('متوسط التكلفة', 'Average cost')),
              tfRow(tr('سعر البيع', 'Sale price'), priceCtrl, keyboard: const TextInputType.numberWithOptions(decimal: true), hint: tr('قبل الضريبة', 'Before tax')),
              tfRow(tr('سعر الجملة', 'Wholesale price'), wholeCtrl,
                  keyboard: const TextInputType.numberWithOptions(decimal: true), hint: tr('اختياري - لزبائن الجملة', 'Optional - for wholesale customers')),
            ]),
            FormSection(title: tr('المخزون والصلاحية', 'Stock and expiry'), children: [
              tfRow(tr('الحد الأدنى', 'Minimum'), minCtrl, keyboard: const TextInputType.numberWithOptions(decimal: true), hint: tr('للتنبيه', 'For alerts')),
              tfRow(
                tr('تاريخ الصلاحية', 'Expiry date'),
                expCtrl,
                readOnly: true,
                hint: tr('اختياري', 'Optional'),
                suffix: IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: () => expCtrl.clear(),
                ),
                onTap: () async {
                  final d = await showDatePicker(
                    context: ctx,
                    initialDate: DateTime.tryParse(expCtrl.text) ??
                        DateTime.now().add(const Duration(days: 180)),
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (d != null) {
                    expCtrl.text = d.toString().split(' ').first;
                  }
                },
              ),
            ]),
          ],
        );
        });
    if (replace) {
      Navigator.pushReplacement(context, route);
    } else {
      Navigator.push(context, route);
    }
  }

  // ───────────────────────── الفواتير ─────────────────────────

  /// sign = 1 تطبيق أثر الفاتورة على المخزون وتكلفة الشراء، sign = -1 عكسه.
  /// الأثر على الأرصدة يتم عبر القيود المزدوجة (_postJournal / _reverseJournalFor).
  /// بيع ومرتجع مشتريات: المخزون - | شراء ومرتجع مبيعات: المخزون +
  void _applyInvoice(Map<String, dynamic> inv, int sign) {
    final t = inv['type'].toString();
    final wid = (inv['warehouseId'] as num).toInt();
    final isIn = t == 'PURCHASE' || t == 'SALE_RETURN';

    for (final l in (inv['lines'] as List)) {
      final iid = (l['itemId'] as num).toInt();
      final qty = _n(l['qty']);
      final key = _key(wid, iid);

      // متوسط التكلفة المرجّح عند الشراء فقط
      if (t == 'PURCHASE' && sign == 1) {
        final ii = _items.indexWhere((x) => (x['id'] as num).toInt() == iid);
        var linesVal = 0.0;
        for (final x in (inv['lines'] as List)) {
          linesVal += _n(x['qty']) * _n(x['price']);
        }
        final extraK =
            linesVal > 0 ? 1 + _n(inv['extra']) / linesVal : 1.0;
        if (ii != -1) {
          double onHand = 0;
          _stock.forEach((k, v) {
            if (k.endsWith(':$iid') && v > 0) onHand += v;
          });
          final oldCost = _n(_items[ii]['cost']);
          _items[ii]['cost'] =
              (onHand * oldCost + qty * _n(l['price']) * extraK) /
                  (onHand + qty);
        }
      }
      _stock[key] = (_stock[key] ?? 0.0) + qty * (isIn ? 1 : -1) * sign;
    }
  }

  /// يطبّق التغيير ويتحقق من عدم نزول المخزون عن الصفر، وإلا يتراجع.
  bool _runStockSafe(void Function() change) {
    final stockBak = Map<String, double>.from(_stock);
    final balBak = {
      for (final a in _accounts) a['code'].toString(): _n(a['balance'])
    };
    final costBak = {
      for (final it in _items) (it['id'] as num).toInt(): _n(it['cost'])
    };
    final journalBak = jsonEncode(_journal);
    change();
    if (!_allowNegStock && _stock.values.any((q) => q < -0.000001)) {
      _stock = stockBak;
      _journal = _decodeList(journalBak);
      for (final a in _accounts) {
        a['balance'] = balBak[a['code'].toString()]!;
      }
      for (final it in _items) {
        it['cost'] = costBak[(it['id'] as num).toInt()]!;
      }
      return false;
    }
    return true;
  }

  Future<void> _openInvoice(
      {Map<String, dynamic>? invoice, String type = 'SALE'}) async {
    final dateCheck = invoice == null ? _today() : invoice['date'].toString();
    if (_closedDate.isNotEmpty && dateCheck.compareTo(_closedDate) <= 0) {
      _showMsg(tr('هذه الفترة مقفلة، لا يمكن إضافة أو تعديل فواتير فيها', 'This period is closed, cannot add or edit invoices in it'));
      return;
    }
    if (_items.isEmpty) {
      _showMsg(tr('أضف صنفاً واحداً على الأقل من تبويب الأصناف', 'Add at least one item from the items tab'));
      return;
    }
    final excluded = [kCash, kTax, kSales, kExpenses, kInventory, kCogs];
    final options =
        _accounts.where((a) => !excluded.contains(a['code'])).toList();
    if (invoice != null &&
        !options.any((a) => a['code'] == invoice['accountCode'])) {
      final i =
          _accounts.indexWhere((a) => a['code'] == invoice['accountCode']);
      if (i != -1) options.add(_accounts[i]);
    }
    if (options.isEmpty) {
      _showMsg(tr('أضف حساب زبون أو مورد أولاً', 'Add a customer or supplier account first'));
      return;
    }

    final result = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder: (_) => InvoicePage(
          accounts: options,
          warehouses: _warehouses,
          items: _items,
          invoice: invoice,
          initialType: type,
          newId: _newId(),
          newNo: _invoiceCounter + 1,
          defaultTaxRate: _taxRate,
          closedDate: _closedDate,
          onAddParty: (customer) => _addPartyDialog(customer: customer),
          creditCheck: (code, rest) => _creditOk(code, rest, invoice),
        ),
      ),
    );
    if (result == null) return;
    final doPrint = result.remove('print') == true;

    var ok = false;
    setState(() {
      ok = _runStockSafe(() {
        if (invoice != null) {
          _reverseJournalFor((invoice['id'] as num).toInt(), tr('تعديل', 'Edit'));
          _applyInvoice(invoice, -1);
        }
        _applyInvoice(result, 1);
      });
      if (ok) {
        _postJournal(
          '${invTypeLabel(result['type'].toString())} #${result['no'] ?? ''}',
          _invoiceJournalLines(result),
          src: 'INVOICE',
          srcId: (result['id'] as num).toInt(),
          date: result['date']?.toString(),
        );
        final idx = _invoices.indexWhere((i) => i['id'] == result['id']);
        if (idx == -1) {
          _invoices.insert(0, result);
          _invoiceCounter++;
        } else {
          _invoices[idx] = result;
        }
      }
    });
    if (ok) {
      _saveData();
      if (doPrint) _invoicePdfSheet(result);
      final neg = _stock.values.any((q) => q < -0.000001);
      _showMsg((invoice == null ? tr('تم حفظ الفاتورة', 'Invoice saved') : tr('تم تعديل الفاتورة', 'Invoice updated')) +
          (neg
              ? '\nتنبيه: رصيد بعض الأصناف سالب، أدخل فواتير الشراء لتصحيحه'
              : ''));
    } else {
      _showMsg(tr('الكمية في المخزن غير كافية، لم يتم الحفظ', 'Insufficient quantity in the warehouse, not saved'));
    }
  }

  Future<void> _deleteInvoice(Map<String, dynamic> inv) async {
    if (_closedDate.isNotEmpty &&
        inv['date'].toString().compareTo(_closedDate) <= 0) {
      _showMsg(tr('هذه الفترة مقفلة، لا يمكن حذف فواتير فيها', 'This period is closed, cannot delete invoices in it'));
      return;
    }
    if (!_can('delete')) {
      _showMsg('صلاحيتك (${_currentUser?['role']}) لا تسمح بحذف الفواتير');
      return;
    }
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('حذف الفاتورة', 'Delete invoice')),
        content: Text(
            tr('سيتم عكس أثرها على المخزون والحسابات والصندوق والضريبة. متأكد؟', 'Its effect on stock, accounts, cash and tax will be reversed. Are you sure?')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('إلغاء', 'Cancel'))),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('حذف', 'Delete'))),
        ],
      ),
    );
    if (yes != true) return;
    var ok = false;
    setState(() {
      ok = _runStockSafe(() {
        _applyInvoice(inv, -1);
        _reverseJournalFor((inv['id'] as num).toInt(), tr('حذف', 'Delete'));
      });
      if (ok) _invoices.removeWhere((i) => i['id'] == inv['id']);
    });
    if (ok) {
      _saveData();
    } else {
      _showMsg(tr('لا يمكن الحذف: سينزل المخزون تحت الصفر', 'Cannot delete: stock would go below zero'));
    }
  }

  // ───────────────────────── تصفير ─────────────────────────

  Future<void> _confirmReset() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('تصفير البيانات', 'Reset data')),
        content: Text(
            tr('سيتم حذف كل البيانات (سندات، أصناف، فواتير...). يُنصح بأخذ نسخة احتياطية أولاً. متأكد؟', 'All data (vouchers, items, invoices...) will be deleted. A backup first is recommended. Are you sure?')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('إلغاء', 'Cancel'))),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('حذف', 'Delete'))),
        ],
      ),
    );
    if (ok != true) return;
    if (_syncCo == _coId) _syncOn = false; // لا نمسح بيانات السحابة
    _syncDebounce?.cancel();
    final prefs = await SharedPreferences.getInstance();
    await _clearCompanyPrefs(prefs, _coId);
    if (!mounted) return;
    setState(() {
      _accounts = _defaultAccounts()..addAll(_defaultExpenseCats());
      _transactions = [];
      _warehouses = _defaultWarehouses();
      _items = [];
      _invoices = [];
      _moves = [];
      _stock = {};
      _taxRate = 16.0;
      _invoiceCounter = 0;
      _journal = [];
      _closedDate = '';
      _closings = [];
      _waCountry = '';
      _groups = [];
      _installments = [];
      _ledgerVersion = 2;
      _users = [
        {'username': 'admin', 'pass': 'admin', 'role': 'مدير'}
      ];
      _currentUser = null;
    });
    _loginGate();
  }

  // ───────────────────────── الواجهة ─────────────────────────

  double _statW = 160;

  Widget _statCard(String title, double value, Color color, IconData icon) {
    return SizedBox(
      width: _statW,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(icon, size: 18, color: color),
                const SizedBox(width: 6),
                Expanded(
                    child: Text(title,
                        style: const TextStyle(fontSize: 12),
                        overflow: TextOverflow.ellipsis)),
              ]),
              const SizedBox(height: 8),
              Text(value.toStringAsFixed(2),
                  style: TextStyle(
                      fontSize: 18, fontWeight: FontWeight.bold, color: color)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dashboardTab() {
    final today = _today();
    double salesToday = 0, profitToday = 0, purchasesToday = 0;
    double receivedToday = 0, spentToday = 0;

    for (final inv in _invoices) {
      if (inv['date'] != today) continue;
      final paidV = _n(inv['paid']);
      switch (inv['type']) {
        case 'SALE':
          salesToday += _n(inv['total']);
          profitToday += _n(inv['profit']);
          receivedToday += paidV;
          break;
        case 'SALE_RETURN':
          salesToday -= _n(inv['total']);
          profitToday += _n(inv['profit']); // الربح مخزّن بالسالب للمرتجع
          spentToday += paidV;
          break;
        case 'PURCHASE':
          purchasesToday += _n(inv['total']);
          spentToday += paidV;
          break;
        case 'PURCHASE_RETURN':
          purchasesToday -= _n(inv['total']);
          receivedToday += paidV;
          break;
      }
    }
    for (final t in _transactions) {
      if (t['date'] != today) continue;
      final amt = _n(t['amount']);
      if (amt >= 0) {
        receivedToday += amt;
      } else {
        spentToday += -amt;
      }
    }

    double receivable = 0, payable = 0;
    for (final a in _accounts) {
      final code = a['code'].toString();
      if (code == kCash || code == kTax || code == kInventory) continue;
      if (a['type'] == 'أصول') receivable += _n(a['balance']);
      if (a['type'] == 'خصوم') payable += _n(a['balance']);
    }

    final lowItems = _items.where(_isLow).toList();
    final expItems = _items
        .where((it) =>
            _expiryStatus(it) > 0 &&
            _itemStockTotal((it['id'] as num).toInt()) > 0)
        .toList();

    _statW = (MediaQuery.of(context).size.width - 32 - 8) / 2;
    final alerts = lowItems.length + expItems.length;

    Widget quick(IconData icon, String label, VoidCallback onTap) {
      return Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(children: [
              CircleAvatar(
                radius: 24,
                backgroundColor: const Color(0xFFE8EAF6),
                child: Icon(icon, color: const Color(0xFF283593)),
              ),
              const SizedBox(height: 6),
              Text(label,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12)),
            ]),
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // بطاقة رئيسية: الصندوق + أهم أرقام اليوم
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            gradient: const LinearGradient(
              colors: [Color(0xFF3949AB), Color(0xFF1A237E)],
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('رصيد الصندوق  •  $today', 'Cash balance  •  $today'),
                  style: const TextStyle(color: Colors.white70, fontSize: 13)),
              const SizedBox(height: 6),
              Text(_accBalance(kCash).toStringAsFixed(2),
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 32,
                      fontWeight: FontWeight.bold)),
              const SizedBox(height: 14),
              Row(children: [
                Expanded(
                  child: _heroMini(tr('مبيعات اليوم', 'Today sales'), salesToday),
                ),
                Container(width: 1, height: 34, color: Colors.white24),
                Expanded(
                  child: _heroMini(tr('ربح اليوم', 'Today profit'), profitToday),
                ),
              ]),
            ],
          ),
        ),
        const SizedBox(height: 8),
        // اختصارات سريعة
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(children: [
              quick(Icons.note_add, tr('فاتورة جديدة', 'New invoice'), () => _openInvoice()),
              quick(Icons.receipt_long, tr('سند جديد', 'New voucher'), _openVoucherDialog),
              quick(Icons.inventory_2, tr('صنف جديد', 'New item'), () => _openItemDialog()),
              quick(Icons.person_add, tr('زبون جديد', 'New customer'),
                  () => _addPartyDialog(customer: true)),
            ]),
          ),
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(tr('ملخص اليوم والذمم', 'Today and receivables summary'),
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              TextButton.icon(
                onPressed: _openDebts,
                icon: const Icon(Icons.account_balance_wallet, size: 18),
                label: Text(tr('تقرير الديون', 'Debts report')),
              ),
            ],
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            _statCard(tr('المشتريات', 'Purchases'), purchasesToday, Colors.orange.shade800,
                Icons.shopping_cart),
            _statCard(tr('ضريبة مستحقة', 'Tax due'), _accBalance(kTax),
                Colors.purple.shade700, Icons.receipt),
            _statCard(tr('المقبوض', 'Received'), receivedToday, Colors.blue.shade700,
                Icons.south_west),
            _statCard(
                tr('المصروف', 'Paid out'), spentToday, Colors.red.shade700, Icons.north_east),
            _statCard(tr('مستحق على الزبائن', 'Owed by customers'), receivable, Colors.green.shade800,
                Icons.people),
            _statCard(tr('مستحق للموردين', 'Owed to suppliers'), payable, Colors.red.shade800,
                Icons.local_shipping),
          ],
        ),
        if (alerts > 0) ...[
          const SizedBox(height: 8),
          Card(
            color: const Color(0xFFFFF4E5),
            child: ExpansionTile(
              shape: const Border(),
              collapsedShape: const Border(),
              leading: const Icon(Icons.notifications_active,
                  color: Colors.deepOrange),
              title: Text(tr('تنبيهات المخزون ($alerts)', 'Stock alerts ($alerts)'),
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text(
                  tr('${lowItems.length} قارب على النفاد • ${expItems.length} صلاحية', '${lowItems.length} running low • ${expItems.length} expiring'),
                  style: const TextStyle(fontSize: 12)),
              children: [
                for (final it in expItems)
                  ListTile(
                    dense: true,
                    leading: Icon(Icons.event_busy,
                        color: _expiryStatus(it) == 2
                            ? Colors.red
                            : Colors.orange.shade800),
                    title: Text(it['name'].toString()),
                    subtitle: Text(_expiryText(it)),
                    trailing: Text(
                        '${_fmt(_itemStockTotal((it['id'] as num).toInt()))} ${it['unit']}'),
                  ),
                for (final it in lowItems)
                  ListTile(
                    dense: true,
                    leading:
                        const Icon(Icons.warning_amber, color: Colors.red),
                    title: Text(it['name'].toString()),
                    trailing: Text(
                        '${_fmt(_itemStockTotal((it['id'] as num).toInt()))} / حد ${_fmt(_n(it['minQty']))}'),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _heroMini(String label, double v) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(color: Colors.white70, fontSize: 12)),
          const SizedBox(height: 2),
          Text(v.toStringAsFixed(2),
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  Widget _searchBox(TextEditingController c, String hint) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: TextField(
        controller: c,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          hintText: hint,
          prefixIcon: const Icon(Icons.search),
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }

  Widget _vouchersTab() {
    if (_transactions.isEmpty) {
      return Center(child: Text(tr('لا توجد سندات مسجلة بعد', 'No vouchers recorded yet')));
    }
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _transactions.length,
      itemBuilder: (c, i) {
        final t = _transactions[i];
        final amt = _n(t['amount']);
        return Card(
          child: ListTile(
            title: Text('${t['type']} (${t['account']})'),
            subtitle: Text('${t['note']} | ${t['date']}'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(amt.toStringAsFixed(2),
                    style: TextStyle(
                        color: amt >= 0 ? Colors.green : Colors.red,
                        fontWeight: FontWeight.bold)),
                IconButton(
                  tooltip: tr('طباعة السند', 'Print voucher'),
                  icon: const Icon(Icons.print),
                  onPressed: () => _printVoucher(t),
                ),
                PopupMenuButton<String>(
                  onSelected: (v) {
                    if (v == 'edit') {
                      _requirePerm('accounts', () => _editVoucher(t));
                    } else {
                      _requirePerm('delete', () => _deleteVoucher(t));
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'edit', child: Text(tr('تعديل', 'Edit'))),
                    PopupMenuItem(value: 'delete', child: Text(tr('حذف', 'Delete'))),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  bool _accKindMatch(Map<String, dynamic> a) {
    switch (_accKind) {
      case 'customer':
        return a['party'] == 'customer';
      case 'supplier':
        return a['party'] == 'supplier';
      case 'cash':
        return a['code'].toString().startsWith('11');
      case 'pl':
        return a['type'] == 'مصروفات' || a['type'] == 'إيرادات';
      default:
        return true;
    }
  }

  /// بناء شجرة الحسابات من الحسابات الفعلية
  TreeNode _buildAccountsTree() {
    TreeNode leaf(Map<String, dynamic> a) => TreeNode(
        a['name'].toString(),
        acc: a,
        amount: _n(a['balance']));
    TreeNode group(String label, Iterable<Map<String, dynamic>> accs) {
      final n = TreeNode(label, children: accs.map(leaf).toList());
      n.amount = n.children.fold<double>(0, (t, c) => t + (c.amount ?? 0));
      return n;
    }

    TreeNode branch(String label, List<TreeNode> kids) {
      final n = TreeNode(label, children: kids);
      n.amount = kids.fold<double>(0, (t, c) => t + (c.amount ?? 0));
      return n;
    }

    final used = <String>{};
    List<Map<String, dynamic>> pick(bool Function(Map<String, dynamic>) f) {
      final out = <Map<String, dynamic>>[];
      for (final a in _accounts) {
        final c = a['code'].toString();
        if (used.contains(c) || !f(a)) continue;
        used.add(c);
        out.add(a);
      }
      return out;
    }

    String code(Map<String, dynamic> a) => a['code'].toString();
    final cash = pick((a) => code(a).startsWith('11'));
    final stock = pick((a) => code(a) == kInventory);
    final cust = pick((a) => a['party'] == 'customer');
    final custMain = pick((a) => code(a) == '1201');
    final otherAssets = pick((a) => a['type'] == 'أصول');
    final supp = pick((a) => a['party'] == 'supplier');
    final suppMain = pick((a) => code(a) == '2101');
    final tax = pick((a) => code(a) == kTax);
    final otherLiab = pick((a) => a['type'] == 'خصوم');
    final income = pick((a) => a['type'] == 'إيرادات');
    final cogs = pick((a) => code(a) == kCogs || code(a) == kCashDiff);
    final exp = pick((a) => a['type'] == 'مصروفات');
    final rest = pick((_) => true);

    TreeNode part(String label, List<Map<String, dynamic>> l) =>
        group(label, l);

    final current = branch(tr('الأصول المتداولة (قصيرة الأمد)', 'Current assets (short term)'), [
      if (cash.isNotEmpty) part(tr('الصناديق والبنوك', 'Cash & banks'), cash),
      if (stock.isNotEmpty) part('المخزون', stock),
      if (custMain.isNotEmpty || cust.isNotEmpty)
        part(tr('الزبائن', 'Customers'), [...custMain, ...cust]),
      if (otherAssets.isNotEmpty) part(tr('أصول أخرى', 'Other assets'), otherAssets),
    ]);
    final currentLiab = branch(tr('الخصوم المتداولة (قصيرة الأمد)', 'Current liabilities (short term)'), [
      if (suppMain.isNotEmpty || supp.isNotEmpty)
        part(tr('الموردون', 'Suppliers'), [...suppMain, ...supp]),
      if (tax.isNotEmpty) part(tr('الضرائب', 'Taxes'), tax),
      if (otherLiab.isNotEmpty) part(tr('خصوم أخرى', 'Other liabilities'), otherLiab),
    ]);
    return TreeNode(tr('شجرة الحسابات', 'Chart of accounts'), children: [
      branch(tr('الأصول', 'Assets'), [
        TreeNode(tr('الأصول الثابتة (طويلة الأمد)', 'Fixed assets (long term)')),
        current,
      ]),
      branch(tr('الخصوم', 'Liabilities'), [
        TreeNode(tr('الخصوم الثابتة (طويلة الأمد)', 'Long-term liabilities')),
        currentLiab,
      ]),
      part(tr('الإيرادات', 'Revenues'), income),
      branch('المصروفات', [
        if (cogs.isNotEmpty) part(tr('تكلفة البضاعة وفروق الجرد', 'Cost of goods and count differences'), cogs),
        if (exp.isNotEmpty) part(tr('مصاريف تشغيلية', 'Operating expenses'), exp),
        if (rest.isNotEmpty) part(tr('حسابات أخرى', 'Other accounts'), rest),
      ]),
    ]);
  }

  void _openAccountsTable() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AccountsTablePage(
          accounts: _accounts,
          onOpen: (acc) => _openStatement(acc),
        ),
      ),
    );
  }

  void _openAccountsTree() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AccountsTreePage(
          root: _buildAccountsTree(),
          onOpen: (acc) => _openStatement(acc),
        ),
      ),
    );
  }

  void _openAccounts(String kind) {
    setState(() {
      _accKind = kind;
      _accSearch.clear();
      _tabIndex = 6;
    });
  }

  Widget _accountsTab() {
    final q = _accSearch.text.trim();
    final list = _accounts
        .where((a) =>
            q.isEmpty ||
            a['name'].toString().contains(q) ||
            a['code'].toString().contains(q))
        .where((a) =>
            _accGroupFilter.isEmpty || (a['group'] ?? '') == _accGroupFilter)
        .where(_accKindMatch)
        .toList();
    return Column(
      children: [
        BlueTabs(
          items: [
            ('all', tr('الكل', 'All')),
            ('customer', tr('الزبائن', 'Customers')),
            ('supplier', tr('الموردون', 'Suppliers')),
            ('cash', 'الصناديق'),
            ('pl', 'المصاريف'),
          ],
          selected: _accKind,
          onChanged: (k) => setState(() => _accKind = k),
        ),
        _searchBox(_accSearch, tr('بحث في الحسابات', 'Search accounts')),
        _groupBar(_accGroupFilter, (g) => setState(() => _accGroupFilter = g)),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
          child: Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _addPartyDialog(customer: true),
                icon: const Icon(Icons.person_add),
                label: Text(tr('زبون جديد', 'New customer')),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _addPartyDialog(customer: false),
                icon: const Icon(Icons.local_shipping),
                label: Text(tr('مورد جديد', 'New supplier')),
              ),
            ),
          ]),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: list.length,
            itemBuilder: (c, i) {
              final a = list[i];
              return Card(
                child: ListTile(
                  onTap: () => _openStatement(a),
                  leading: CircleAvatar(
                      child: Text(a['code'].toString(),
                          style: const TextStyle(fontSize: 12))),
                  title: Text(a['name'].toString(),
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text(
                      '${a['party'] == 'customer' ? 'زبون' : a['party'] == 'supplier' ? 'مورد' : a['type']}'
                      '${(a['phone'] ?? '').toString().isNotEmpty ? ' • ${a['phone']}' : ''}'
                      '${_n(a['creditLimit']) > 0 ? ' • حد ${_fmt(_n(a['creditLimit']))}' : ''}'
                      '${(a['group'] ?? '').toString().isNotEmpty ? ' • مجموعة: ${a['group']}' : ''}'
                      + tr(' • اضغط لعرض كشف الحساب', ' • Tap to view the statement')),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_n(a['balance']).toStringAsFixed(2),
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                      PopupMenuButton<String>(
                        onSelected: (v) {
                          if (v == 'edit') {
                            _requirePerm('accounts', () => _editAccount(a));
                          } else {
                            _requirePerm('delete', () => _deleteAccount(a));
                          }
                        },
                        itemBuilder: (_) => [
                          PopupMenuItem(value: 'edit', child: Text(tr('تعديل', 'Edit'))),
                          PopupMenuItem(value: 'delete', child: Text(tr('حذف', 'Delete'))),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _warehousesTab() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _openTransferDialog,
                  icon: const Icon(Icons.swap_horiz),
                  label: Text(tr('تحويل بين المخازن', 'Transfer between warehouses')),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _openMoves,
                  icon: const Icon(Icons.history),
                  label: Text(tr('سجل الجرد والتحويل', 'Stock count and transfer log')),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: _warehouses.length,
            itemBuilder: (c, i) {
              final w = _warehouses[i];
              final wid = (w['id'] as num).toInt();
              final rows = _stock.entries
                  .where((e) =>
                      e.key.startsWith('$wid:') && e.value.abs() > 0.000001)
                  .toList();
              return Card(
                child: ExpansionTile(
                  leading: const Icon(Icons.warehouse),
                  title: Text(w['name'].toString(),
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text(tr('${rows.length} صنف', '${rows.length} items')),
                  trailing: PopupMenuButton<String>(
                    onSelected: (v) {
                      if (v == 'edit') _openWarehouseDialog(wh: w);
                      if (v == 'count') _openCount(w);
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'count', child: Text(tr('جرد المخزن', 'Warehouse count'))),
                      PopupMenuItem(value: 'edit', child: Text(tr('تعديل الاسم', 'Edit name'))),
                    ],
                  ),
                  children: rows.isEmpty
                      ? [ListTile(title: Text(tr('المخزن فارغ', 'The warehouse is empty')))]
                      : rows.map((e) {
                          final iid = int.parse(e.key.split(':')[1]);
                          return ListTile(
                            dense: true,
                            title: Text(_itemName(iid)),
                            trailing: Text('${_fmt(e.value)} ${_itemUnit(iid)}',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold)),
                          );
                        }).toList(),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// قائمة خيارات تظهر عند الضغط على بطاقة المادة
  Future<void> _itemMenu(
      Map<String, dynamic> it, List<Map<String, dynamic>> list) async {
    final c = await showDialog<String>(
      context: context,
      builder: (dc) => Directionality(
        textDirection: TextDirection.rtl,
        child: SimpleDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          children: [
            for (final o in [
              ('open', tr('فتح بطاقة المادة', 'Open item card')),
              ('move', tr('استعراض حركة المادة', 'View item movement')),
              ('del', tr('حذف هذه المادة', 'Delete this item')),
            ])
              SimpleDialogOption(
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                onPressed: () => Navigator.pop(dc, o.$1),
                child: Text(o.$2, style: const TextStyle(fontSize: 16)),
              ),
          ],
        ),
      ),
    );
    if (c == 'open') {
      _openItemDialog(item: it, siblings: list);
    } else if (c == 'move') {
      _openItemMovement(item: it);
    } else if (c == 'del') {
      await _deleteItem(it);
    }
  }

  Future<void> _deleteItem(Map<String, dynamic> it) async {
    if (!_can('delete')) {
      _showMsg(
          'صلاحيتك الحالية (${_currentUser?['role']}) لا تسمح بهذه العملية');
      return;
    }
    final id = (it['id'] as num).toInt();
    final inInvoice = _invoices.any((inv) =>
        (inv['lines'] as List).any((l) => (l['itemId'] as num).toInt() == id));
    final inMoves =
        _moves.any((m) => (m['itemId'] as num?)?.toInt() == id);
    if (inInvoice || inMoves) {
      _showMsg(tr('لا يمكن حذف مادة عليها حركة (فواتير أو جرد/تحويل)', 'Cannot delete an item with movements (invoices or count/transfer)'));
      return;
    }
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dc) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text(tr('حذف المادة', 'Delete item')),
          content: Text('هل تريد حذف "${it['name']}"؟'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dc, false),
                child: Text(tr('إلغاء', 'Cancel'))),
            TextButton(
                onPressed: () => Navigator.pop(dc, true),
                child: Text(tr('حذف', 'Delete'),
                    style: TextStyle(color: Colors.red))),
          ],
        ),
      ),
    );
    if (ok != true) return;
    setState(() {
      _items.remove(it);
      _stock.removeWhere((k, v) => k.endsWith(':$id'));
    });
    await _saveData();
    _showMsg(tr('تم حذف المادة', 'Item deleted'));
  }

  Widget _itemsTab() {
    final q = _itemSearch.text.trim();
    final list = _items
        .where((it) =>
            q.isEmpty ||
            it['name'].toString().contains(q) ||
            (it['barcode'] ?? '').toString().contains(q))
        .where((it) =>
            _itemGroupFilter.isEmpty || (it['group'] ?? '') == _itemGroupFilter)
        .toList();
    return Column(
      children: [
        _searchBox(_itemSearch, tr('بحث بالاسم أو الباركود', 'Search by name or barcode')),
        _groupBar(_itemGroupFilter, (g) => setState(() => _itemGroupFilter = g)),
        Expanded(
          child: list.isEmpty
              ? Center(child: Text(tr('لا توجد أصناف، اضغط + لإضافة صنف', 'No items, tap + to add an item')))
              : ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: list.length,
                  itemBuilder: (c, i) {
                    final it = list[i];
                    final iid = (it['id'] as num).toInt();
                    final low = _isLow(it);
                    final ex = _expiryStatus(it);
                    final avail = _itemStockTotal(iid);
                    final sold = _itemSoldQty(iid);
                    final unit = (it['unit'] ?? '').toString();
                    Widget box(String l, double v, {Color? color}) => Expanded(
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            color: const Color(0xFFF1F3F6),
                            child: Column(children: [
                              Text(l,
                                  style: const TextStyle(
                                      fontSize: 11, color: Colors.black54)),
                              Text(_fmt(v),
                                  style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: color)),
                            ]),
                          ),
                        );
                    final grp = (it['group'] ?? '').toString();
                    return Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: ex == 2
                            ? Colors.red.shade50
                            : ex == 1
                                ? Colors.orange.shade50
                                : Colors.white,
                        border: Border.all(color: const Color(0xFFE3E6EC), width: 1.4),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(18),
                        onTap: () => _itemMenu(it, list),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(children: [
                                Expanded(
                                  child: Text('${i + 1}- ${it['name']}',
                                      style: const TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.bold)),
                                ),
                                if (low)
                                  const Icon(Icons.warning_amber,
                                      color: Colors.red, size: 20),
                              ]),
                              if (grp.isNotEmpty)
                                Text(grp,
                                    style: const TextStyle(
                                        color: Color(0xFF2E9E4F),
                                        fontWeight: FontWeight.w600)),
                              const SizedBox(height: 6),
                              Row(children: [
                                box(tr('الكمية الكلية', 'Total quantity'), avail + sold),
                                box(tr('الكمية المباعة', 'Quantity sold'), sold),
                                box(tr('الكمية المتوفرة', 'Quantity available'), avail,
                                    color: avail < -0.000001
                                        ? Colors.red
                                        : (low ? Colors.deepOrange : null)),
                              ]),
                              const SizedBox(height: 6),
                              Text(
                                  'شراء: ${_fmt(_n(it['cost']))}  |  بيع: ${_fmt(_n(it['price']))}${_n(it['wholesale']) > 0 ? '  |  جملة: ${_fmt(_n(it['wholesale']))}' : ''}  |  $unit',
                                  style: const TextStyle(
                                      fontSize: 12, color: Colors.black87)),
                              if (avail < -0.000001)
                                Text(tr('⚠ رصيد سالب (بيع قبل الشراء)', 'Negative balance (sold before purchase)'),
                                    style: TextStyle(
                                        fontSize: 12, color: Colors.red)),
                              if (_expiryText(it).isNotEmpty)
                                Text(_expiryText(it),
                                    style: const TextStyle(fontSize: 12)),
                              if ((it['barcode'] ?? '').toString().isNotEmpty)
                                Text('باركود: ${it['barcode']}',
                                    style: const TextStyle(
                                        fontSize: 12, color: Colors.black54)),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  List<Map<String, dynamic>> _filteredInvoices() {
    final q = _invSearch.text.trim();
    return _invoices.where((inv) {
      if (_invTypeFilter.isNotEmpty && inv['type'] != _invTypeFilter) {
        return false;
      }
      if (!periodHas(_invPeriod, _invFrom, _invTo, inv['date'].toString())) {
        return false;
      }
      if (q.isEmpty) return true;
      return _accName(inv['accountCode'].toString()).contains(q) ||
          (inv['no']?.toString() ?? '').contains(q) ||
          (inv['note']?.toString() ?? '').contains(q);
    }).toList();
  }

  String _invTitle() {
    switch (_invTypeFilter) {
      case 'SALE':
        return tr('فواتير المبيعات', 'Sales invoices');
      case 'PURCHASE':
        return tr('فواتير المشتريات', 'Purchase invoices');
      case 'SALE_RETURN':
        return tr('مرتجعات المبيعات', 'Sales returns');
      case 'PURCHASE_RETURN':
        return tr('مرتجعات المشتريات', 'Purchase returns');
      default:
        return tr('الفواتير', 'Invoices');
    }
  }

  void _showInvoices(String type) {
    setState(() {
      _invTypeFilter = type;
      _invPeriod = 'all';
      _invSearch.clear();
      _tabIndex = 1;
    });
  }

  Widget _invoiceTotalsBar() {
    final list = _filteredInvoices();
    var tot = 0.0, paid = 0.0;
    for (final inv in list) {
      tot += _n(inv['total']);
      paid += _n(inv['paid']);
    }
    final isSale =
        _invTypeFilter == 'SALE' || _invTypeFilter == 'SALE_RETURN';
    Widget cell(String l, double v) => Expanded(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: double.infinity,
              color: kBlue,
              padding: const EdgeInsets.symmetric(vertical: 8),
              alignment: Alignment.center,
              child: Text(l,
                  style: const TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold)),
            ),
            Container(
              width: double.infinity,
              color: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 10),
              alignment: Alignment.center,
              child: Text(_money(v),
                  style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
          ]),
        );
    return SafeArea(
      top: false,
      child: Row(children: [
        cell(tr('الإجمالي', 'Total'), tot),
        cell(isSale ? tr('المقبوض', 'Received') : tr('المدفوع', 'Paid'), paid),
        cell(tr('المتبقي', 'Remaining'), tot - paid),
      ]),
    );
  }

  Widget _invoicesTab() {
    final list = _filteredInvoices();
    return Column(
      children: [
        PeriodBar(
          kind: _invPeriod,
          from: _invFrom,
          to: _invTo,
          onChanged: (k, f, t) => setState(() {
            _invPeriod = k;
            _invFrom = f;
            _invTo = t;
          }),
        ),
        _searchBox(_invSearch, tr('بحث برقم الفاتورة أو الزبون أو البيان', 'Search by invoice number, customer or note')),
        Expanded(
          child: list.isEmpty
              ? Center(child: Text(tr('لا توجد فواتير في هذه الفترة', 'No invoices in this period')))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(0, 6, 0, 90),
                  itemCount: list.length,
                  itemBuilder: (c, i) => _invoiceCard(list[i]),
                ),
        ),
      ],
    );
  }

  Widget _invoiceCard(Map<String, dynamic> inv) {
    final t = inv['type'].toString();
    final isSale = t == 'SALE' || t == 'SALE_RETURN';
    final total = _n(inv['total']);
    final paid = invPaid(inv);
    final rest = total - paid;
    final payLabel = paid >= total - 0.005
        ? tr('نقداً', 'Cash')
        : paid <= 0.005
            ? tr('آجل', 'Credit')
            : tr('جزئي', 'Partial');
    final payColor = paid >= total - 0.005
        ? Colors.green.shade700
        : paid <= 0.005
            ? Colors.red.shade700
            : Colors.orange.shade800;
    Widget amount(String label, double v) => Expanded(
          child: Column(children: [
            Text(label, style: const TextStyle(color: kBlue, fontSize: 13)),
            const SizedBox(height: 6),
            Text(_money(v),
                style: const TextStyle(
                    fontSize: 16, fontWeight: FontWeight.w500)),
          ]),
        );
    final note = (inv['note'] ?? '').toString();
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 5, 12, 5),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: kBlue, width: 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => _openInvoice(invoice: inv),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(
                  child: Text('فاتورة ${invTypeLabel(t)} رقم ${inv['no'] ?? ''}',
                      style: const TextStyle(
                          color: kBlue,
                          fontSize: 16,
                          fontWeight: FontWeight.bold)),
                ),
                InkWell(
                  onTap: () => _shareInvoice(inv),
                  child: const Icon(Icons.share, size: 20, color: Colors.green),
                ),
                const SizedBox(width: 12),
                InkWell(
                  onTap: () => _invoicePdfSheet(inv),
                  child: Icon(Icons.picture_as_pdf,
                      size: 20, color: Colors.indigo.shade700),
                ),
                const SizedBox(width: 12),
                InkWell(
                  onTap: () => _pdfSheet(
                      () => _invoiceBytes(inv, thermal: true),
                      'receipt-${inv['no'] ?? ''}.pdf'),
                  child: Icon(Icons.receipt,
                      size: 20, color: Colors.brown.shade600),
                ),
                const SizedBox(width: 12),
                InkWell(
                  onTap: () => _deleteInvoice(inv),
                  child: const Icon(Icons.delete, size: 20, color: Colors.red),
                ),
              ]),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Text(_accName(inv['accountCode'].toString()),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: isSale
                                ? Colors.green.shade700
                                : Colors.orange.shade800)),
                  ),
                  Text(payLabel,
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: payColor)),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(_whName((inv['warehouseId'] as num).toInt()),
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600)),
                  Text(inv['date'].toString()),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.grey.shade600),
                ),
                child: Row(children: [
                  amount(tr('مبلغ الفاتورة', 'Invoice amount'), total),
                  amount(isSale ? tr('المبلغ المقبوض', 'Amount received') : tr('المبلغ المدفوع', 'Amount paid'), paid),
                  amount(tr('المبلغ المتبقي', 'Remaining amount'), rest),
                ]),
              ),
              if (note.isNotEmpty || (isSale && inv['profit'] != null))
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '$note${note.isNotEmpty && isSale && inv['profit'] != null ? '  |  ' : ''}'
                    '${isSale && inv['profit'] != null ? 'ربح: ${_money(_n(inv['profit']))}' : ''}',
                    style: const TextStyle(fontSize: 14),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ───────────────────────── الرئيسية + التبويبات السفلية ─────────────────────────

  Widget _navBody() {
    switch (_nav) {
      case 1:
        return _accTab();
      case 2:
        return _moreTab();
      default:
        return _homeTab();
    }
  }

  Widget _bottomNav() {
    final l = AppLocalizations.of(context);
    final items = [
      (Icons.home_outlined, Icons.home, l.navHome),
      (Icons.account_balance_wallet_outlined, Icons.account_balance_wallet,
          l.navAccounts),
      (Icons.grid_view_outlined, Icons.grid_view_rounded, l.navMore),
    ];
    return NavigationBarTheme(
      data: NavigationBarThemeData(
        backgroundColor: Colors.white,
        indicatorColor: const Color(0xFFE0E7FF),
        indicatorShape: const StadiumBorder(),
        elevation: 8,
        height: 68,
        iconTheme: WidgetStateProperty.resolveWith((st) => IconThemeData(
            color: st.contains(WidgetState.selected)
                ? _kNavy
                : const Color(0xFF64748B))),
        labelTextStyle: WidgetStateProperty.resolveWith((st) => TextStyle(
            fontSize: 12,
            fontWeight: st.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
            color: st.contains(WidgetState.selected)
                ? _kNavy
                : const Color(0xFF64748B))),
      ),
      child: NavigationBar(
        selectedIndex: _nav,
        onDestinationSelected: (i) => setState(() => _nav = i),
        destinations: [
          for (final it in items)
            NavigationDestination(
              icon: Icon(it.$1),
              selectedIcon: Icon(it.$2),
              label: it.$3,
            ),
        ],
      ),
    );
  }

  Widget _secTitle(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
        child: Text(t,
            style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: Color(0xFF475569))),
      );

  // ───── 1) الرئيسية ─────
  Widget _homeTab() {
    final l = AppLocalizations.of(context);
    final today = _today();
    var salesToday = 0.0, profitToday = 0.0;
    for (final inv in _invoices) {
      if (inv['date'] != today) continue;
      if (inv['type'] == 'SALE') {
        salesToday += _n(inv['total']);
        profitToday += _n(inv['profit']);
      } else if (inv['type'] == 'SALE_RETURN') {
        salesToday -= _n(inv['total']);
        profitToday += _n(inv['profit']);
      }
    }
    final alerts = _items.where(_isLow).length +
        _items
            .where((it) =>
                _expiryStatus(it) > 0 &&
                _itemStockTotal((it['id'] as num).toInt()) > 0)
            .length;

    Widget mini(String label, String value, Color c) => Expanded(
          child: Column(children: [
            Text(value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: c, fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 3),
            Text(label,
                style: const TextStyle(
                    color: Color(0xFF64748B), fontSize: 12)),
          ]),
        );

    return ListView(
      padding: const EdgeInsets.only(bottom: 20),
      children: [
        const SubscriptionBanner(),
        // ترويسة زرقاء + بطاقة الملخص العائمة
        Stack(children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 64,
            child: Container(color: _kNavy),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
            child: Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => setState(() => _tabIndex = 7),
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: const [
                      BoxShadow(
                          color: Color(0x26000000),
                          blurRadius: 16,
                          offset: Offset(0, 6)),
                    ],
                  ),
                  child: Column(children: [
                    Row(children: [
                      Expanded(
                        flex: 5,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(l.cashBalance,
                                style: const TextStyle(
                                    color: Color(0xFF64748B), fontSize: 13)),
                            const SizedBox(height: 4),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: AlignmentDirectional.centerStart,
                              child: Text(_money(_accBalance(kCash)),
                                  style: const TextStyle(
                                      fontSize: 28,
                                      fontWeight: FontWeight.w800,
                                      color: _kNavy)),
                            ),
                          ],
                        ),
                      ),
                      Container(
                          width: 1,
                          height: 46,
                          color: const Color(0xFFE2E8F0)),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 6,
                        child: Row(children: [
                          mini(l.salesToday, _money(salesToday), _kGreen),
                          mini(l.profitToday, _money(profitToday), _kGreen),
                        ]),
                      ),
                    ]),
                    if (alerts > 0) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFF7ED),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(children: [
                          const Icon(Icons.warning_amber_rounded,
                              size: 18, color: _kOrange),
                          const SizedBox(width: 6),
                          Text(l.alertsBanner(alerts),
                              style: const TextStyle(
                                  fontSize: 12.5, color: _kOrange)),
                        ]),
                      ),
                    ],
                  ]),
                ),
              ),
            ),
          ),
        ]),
        // زر المبيعات الرئيسي
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 0),
          child: Material(
            color: _kGreen,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => _openInvoice(type: 'SALE'),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.note_add_outlined, color: Colors.white, size: 26),
                    const SizedBox(width: 10),
                    Text(l.newSalesInvoice,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ),
          ),
        ),
        _secTitle(l.quickAccess),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(children: [
            Expanded(
                child: _QuickTile(
                    icon: Icons.shopping_cart_outlined,
                    label: l.purchaseInvoice,
                    tone: 0,
                    onTap: () => _openInvoice(type: 'PURCHASE'))),
            const SizedBox(width: 8),
            Expanded(
                child: _QuickTile(
                    icon: Icons.receipt_long_outlined,
                    label: l.newVoucher,
                    tone: 1,
                    onTap: _openVoucherDialog)),
            const SizedBox(width: 8),
            Expanded(
                child: _QuickTile(
                    icon: Icons.assignment_return_outlined,
                    label: l.salesReturn,
                    tone: 2,
                    onTap: () => _openInvoice(type: 'SALE_RETURN'))),
          ]),
        ),
        _secTitle(l.invoicesAndVouchers),
        _RowCard(
            icon: Icons.assignment_return_outlined,
            label: l.purchaseReturn,
            tone: 2,
            onTap: () => _openInvoice(type: 'PURCHASE_RETURN')),
        _RowCard(
            icon: Icons.file_copy_outlined,
            label: l.browseSales,
            tone: 1,
            onTap: () => _showInvoices('SALE')),
        _RowCard(
            icon: Icons.file_copy_outlined,
            label: l.browsePurchases,
            tone: 0,
            onTap: () => _showInvoices('PURCHASE')),
        _RowCard(
            icon: Icons.assignment_return_outlined,
            label: l.salesReturnsList,
            tone: 2,
            onTap: () => _showInvoices('SALE_RETURN')),
        _RowCard(
            icon: Icons.assignment_return_outlined,
            label: l.purchaseReturnsList,
            tone: 2,
            onTap: () => _showInvoices('PURCHASE_RETURN')),
        _RowCard(
            icon: Icons.receipt_long_outlined,
            label: l.browseVouchers,
            tone: 1,
            onTap: () => setState(() => _tabIndex = 2)),
        _secTitle(l.itemsAndStock),
        _RowCard(
            icon: Icons.sell_outlined,
            label: l.itemCards,
            tone: 0,
            onTap: () => setState(() => _tabIndex = 3)),
        _RowCard(
            icon: Icons.category_outlined,
            label: l.itemGroups,
            tone: 0,
            onTap: () => _onMenu('groups')),
        _RowCard(
            icon: Icons.fact_check_outlined,
            label: l.warehouseCount,
            tone: 0,
            onTap: () => _pickWarehouseThen(_openCount)),
        _RowCard(
            icon: Icons.warehouse_outlined,
            label: l.warehousesTransfer,
            tone: 0,
            onTap: () => setState(() => _tabIndex = 5)),
        _RowCard(
            icon: Icons.edit_note,
            label: l.editSalePrices,
            tone: 0,
            onTap: () => _editPrices(true)),
        _RowCard(
            icon: Icons.edit_note,
            label: l.editPurchasePrices,
            tone: 0,
            onTap: () => _editPrices(false)),
      ],
    );
  }

  // ───── 2) الحسابات والديون ─────
  Widget _accTab() {
    final l = AppLocalizations.of(context);
    return ListView(
      padding: const EdgeInsets.only(bottom: 20),
      children: [
        _secTitle(l.navAccounts),
        _RowCard(
            icon: Icons.people_alt_outlined,
            label: l.customers,
            tone: 0,
            onTap: () => _openAccounts('customer')),
        _RowCard(
            icon: Icons.local_shipping_outlined,
            label: l.suppliers,
            tone: 0,
            onTap: () => _openAccounts('supplier')),
        _RowCard(
            icon: Icons.account_balance_outlined,
            label: l.cashAndBanks,
            tone: 1,
            onTap: () => _openAccounts('cash')),
        _RowCard(
            icon: Icons.swap_vert,
            label: l.expensesRevenues,
            tone: 1,
            onTap: () => _openAccounts('pl')),
        _RowCard(
            icon: Icons.account_tree_outlined,
            label: l.accountsTree,
            tone: 0,
            onTap: _openAccountsTree),
        _RowCard(
            icon: Icons.list_alt,
            label: l.allAccountsList,
            tone: 0,
            onTap: _openAccountsTable),
        _secTitle(l.debtsAndQueries),
        _RowCard(
            icon: Icons.south_east,
            label: l.debtsOwedToUs,
            tone: 2,
            onTap: () => _openDebts(tab: 0)),
        _RowCard(
            icon: Icons.north_west,
            label: l.debtsWeOwe,
            tone: 2,
            onTap: () => _openDebts(tab: 1)),
        _RowCard(
            icon: Icons.event_repeat,
            label: _overdueCount() > 0
                ? l.installmentsOverdue(_overdueCount())
                : l.installments,
            tone: 2,
            onTap: _openInstallments),
        _RowCard(
            icon: Icons.hourglass_bottom,
            label: l.debtAging,
            tone: 2,
            onTap: () => _onMenu('aging')),
        _RowCard(
            icon: Icons.manage_search,
            label: l.accountStatement,
            tone: 0,
            onTap: _pickAccountStatement),
        _RowCard(
            icon: Icons.inventory_2_outlined,
            label: l.itemMovement,
            tone: 0,
            onTap: _openItemMovement),
        _RowCard(
            icon: Icons.menu_book_outlined,
            label: l.generalJournal,
            tone: 0,
            onTap: () => _onMenu('journal')),
        _RowCard(
            icon: Icons.inventory_outlined,
            label: l.itemsTotals,
            tone: 0,
            onTap: _openItemsTotals),
      ],
    );
  }

  // ───── 3) المزيد ─────
  void _showOpts(String title, List<_DrawerOpt> opts) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFFF4F6F9),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.8),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
                child: Text(title,
                    style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: _kNavy)),
              ),
              for (final o in opts)
                _RowCard(
                  icon: Icons.chevron_left,
                  label: o.label,
                  fg: o.color ?? _kNavy,
                  bg: const Color(0xFFEEF2FF),
                  onTap: () {
                    Navigator.pop(ctx);
                    o.fn();
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _pickLanguage() {
    final l = AppLocalizations.of(context);
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFFF4F6F9),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
              child: Text(l.chooseLanguage,
                  style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: _kNavy)),
            ),
            for (final o in const [('ar', 'العربية'), ('en', 'English')])
              _RowCard(
                icon: isArabicLang() == (o.$1 == 'ar')
                    ? Icons.check_circle
                    : Icons.language,
                label: o.$2,
                tone: 0,
                onTap: () async {
                  Navigator.pop(ctx);
                  await setAppLanguage(o.$1);
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _moreTab() {
    final l = AppLocalizations.of(context);
    return ListView(
      padding: const EdgeInsets.only(bottom: 20),
      children: [
        Container(
          color: _kNavy,
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 20),
          child: Row(children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.15),
                  shape: BoxShape.circle),
              child: const Icon(Icons.person_outline,
                  color: Colors.white, size: 28),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${_currentUser?['username'] ?? ''}',
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold)),
                  const SizedBox(height: 2),
                  Text(_shopName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white70)),
                ],
              ),
            ),
          ]),
        ),
        const SizedBox(height: 14),
        _RowCard(
            icon: Icons.business_outlined,
            label: l.companiesAccounts,
            tone: 0,
            onTap: _chooseCompany),
        if (_cloudOwner)
          _RowCard(
              icon: Icons.dashboard_customize_outlined,
              label: l.ownerDashboard,
              tone: 0,
              onTap: () async {
                final ok = await launchUrl(Uri.parse(_dashUrl),
                    mode: LaunchMode.externalApplication);
                if (!ok) _showMsg(l.cannotOpenLink);
              }),
        _RowCard(
            icon: Icons.bar_chart,
            label: l.financialReports,
            tone: 0,
            onTap: () => _showOpts(l.financialReports, [
                  _DrawerOpt(l.incomeStatement, () => _onMenu('income')),
                  _DrawerOpt(l.movementSummary, () => _onMenu('movement')),
                  _DrawerOpt(l.trialBalance, () => _onMenu('trial')),
                  _DrawerOpt(l.balanceSheet, () => _onMenu('balance')),
                  _DrawerOpt(l.profitChart, () => _onMenu('chart')),
                  _DrawerOpt(l.profitabilityReport, () => _onMenu('profitability')),
                  _DrawerOpt(l.groupsReport, () => _onMenu('groupsreport')),
                  _DrawerOpt(l.detailedReports, () => _onMenu('reports')),
                  _DrawerOpt(l.closeDay, () => _onMenu('dayclose')),
                  _DrawerOpt(l.todayDashboard,
                      () => setState(() => _tabIndex = 7)),
                ])),
        _RowCard(
            icon: Icons.cloud_sync_outlined,
            label: l.backupSync,
            tone: 0,
            onTap: () => _showOpts(l.backupSync, [
                  _DrawerOpt(l.backup, () => _onMenu('backup')),
                  _DrawerOpt(l.restoreBackup, () => _onMenu('restore')),
                  _DrawerOpt(l.exportExcel, () => _onMenu('excel')),
                  _DrawerOpt(l.syncDevices, () => _onMenu('sync')),
                ])),
        _RowCard(
            icon: Icons.admin_panel_settings_outlined,
            label: l.adminSubscription,
            tone: 0,
            subtitle:
                _acctSubText.isEmpty ? null : l.subscriptionLabel(_acctSubText),
            onTap: () => _showOpts(l.adminSubscription, [
                  _DrawerOpt(l.usersPermissions, () => _onMenu('users')),
                  _DrawerOpt(l.cloudAccountSub, () => _onMenu('sync')),
                  _DrawerOpt(l.closePeriods, () => _onMenu('period')),
                  _DrawerOpt(l.rebuildEntries, () => _onMenu('rebuild'),
                      color: Colors.orange.shade800),
                  _DrawerOpt(l.resetData, () => _onMenu('reset'),
                      color: Colors.red.shade700),
                ])),
        _RowCard(
            icon: Icons.language,
            label: l.language,
            tone: 0,
            subtitle: isArabicLang() ? l.arabic : l.english,
            onTap: _pickLanguage),
        _RowCard(
            icon: Icons.settings_outlined,
            label: l.settings,
            tone: 0,
            onTap: () => _onMenu('settings')),
        const SizedBox(height: 8),
        _RowCard(
            icon: Icons.logout,
            label: l.logout,
            tone: 0,
            fg: const Color(0xFFDC2626),
            bg: const Color(0xFFFEF2F2),
            onTap: () => _onMenu('logout')),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // 0 الرئيسية | 1 الفواتير | 2 السندات | 3 الأصناف | 4 (غير مستخدم)
    // 5 المخازن | 6 الحسابات | 7 لوحة اليوم والتنبيهات
    final tabs = [
      _homeTab(),
      _invoicesTab(),
      _vouchersTab(),
      _itemsTab(),
      const SizedBox.shrink(),
      _warehousesTab(),
      _accountsTab(),
      _dashboardTab(),
    ];
    final fabActions = <VoidCallback?>[
      null,
      () => _openInvoice(type: _invTypeFilter.isEmpty ? 'SALE' : _invTypeFilter),
      _openVoucherDialog,
      () => _openItemDialog(),
      null,
      () => _openWarehouseDialog(),
      _openAccountChooser,
      null,
    ];
    final titles = [
      _shopName,
      _invTitle(),
      'السندات',
      tr('بطاقات المواد', 'Item cards'),
      '',
      tr('المخازن', 'Warehouses'),
      _accKind == 'customer'
          ? tr('الزبائن', 'Customers')
          : _accKind == 'supplier'
              ? tr('الموردون', 'Suppliers')
              : _accKind == 'cash'
                  ? tr('الصناديق والبنوك', 'Cash & banks')
                  : _accKind == 'pl'
                      ? tr('المصاريف والإيرادات', 'Expenses & revenues')
                      : tr('قائمة الحسابات', 'Accounts list'),
      tr('لوحة اليوم والتنبيهات', 'Today & alerts'),
    ];
    final isHome = _tabIndex == 0 && _nav == 0;
    final atRoot = _tabIndex == 0;
    final l = AppLocalizations.of(context);
    final navTitles = [l.appName, l.accountsAndDebts, l.navMore];

    return PopScope(
      canPop: isHome,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        setState(() {
          if (_tabIndex != 0) {
            _tabIndex = 0;
          } else {
            _nav = 0;
          }
        });
      },
      child: Scaffold(
        key: _scaffoldKey,
        appBar: AppBar(
          title: Text(atRoot ? navTitles[_nav] : titles[_tabIndex]),
          centerTitle: true,
          automaticallyImplyLeading: false,
          leading: atRoot
              ? null
              : IconButton(
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () => setState(() => _tabIndex = 0),
                ),
          actions: [
            if (atRoot && _nav == 0)
              IconButton(
                tooltip: l.searchItemPrice,
                icon: const Icon(Icons.search),
                onPressed: _priceQuery,
              ),
          ],
        ),
        body: atRoot ? _navBody() : tabs[_tabIndex],
        floatingActionButton: fabActions[_tabIndex] == null
            ? null
            : FloatingActionButton(
                onPressed: fabActions[_tabIndex],
                child: const Icon(Icons.add),
              ),
        bottomNavigationBar: atRoot
            ? _bottomNav()
            : (_tabIndex == 1 ? _invoiceTotalsBar() : null),
      ),
    );
  }
}

// ═════════════════════════ كشف الحساب ═════════════════════════

class StatementPage extends StatelessWidget {
  final String title;
  final double balance;
  final List<Map<String, dynamic>> rows;
  final VoidCallback onPdf;
  final String? voucherLabel;
  final VoidCallback? onVoucher;
  final VoidCallback? onWhatsapp;

  const StatementPage({
    super.key,
    required this.title,
    required this.balance,
    required this.rows,
    required this.onPdf,
    this.voucherLabel,
    this.onVoucher,
    this.onWhatsapp,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: voucherLabel == null || onVoucher == null
          ? null
          : FloatingActionButton.extended(
              onPressed: onVoucher,
              icon: const Icon(Icons.receipt_long),
              label: Text(voucherLabel!),
            ),
      appBar: AppBar(
        title: Text(tr('كشف حساب: $title', 'Account statement: $title')),
        centerTitle: true,
        actions: [
          if (onWhatsapp != null)
            IconButton(
              tooltip: tr('تذكير عبر واتساب', 'WhatsApp reminder'),
              icon: const Icon(Icons.chat),
              onPressed: onWhatsapp,
            ),
          IconButton(
            tooltip: tr('طباعة / PDF', 'Print / PDF'),
            icon: const Icon(Icons.picture_as_pdf),
            onPressed: onPdf,
          ),
        ],
      ),
      body: Column(
        children: [
          Card(
            margin: const EdgeInsets.all(16),
            color: Colors.indigo.shade800,
            child: ListTile(
              title: Text(tr('الرصيد الحالي', 'Current balance'),
                  style: TextStyle(color: Colors.white70)),
              trailing: Text(balance.toStringAsFixed(2),
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.bold)),
            ),
          ),
          Expanded(
            child: rows.isEmpty
                ? Center(child: Text(tr('لا توجد حركات على هذا الحساب', 'No movements on this account')))
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    itemCount: rows.length,
                    itemBuilder: (c, i) {
                      final r = rows[i];
                      final d = _n(r['delta']);
                      return Card(
                        child: ListTile(
                          title: Text(r['desc'].toString()),
                          subtitle: Text(r['date'].toString()),
                          trailing: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                  '${d >= 0 ? '+' : ''}${d.toStringAsFixed(2)}',
                                  style: TextStyle(
                                      color: d >= 0 ? Colors.green : Colors.red,
                                      fontWeight: FontWeight.bold)),
                              Text(
                                  'الرصيد: ${_n(r['balance']).toStringAsFixed(2)}',
                                  style: const TextStyle(fontSize: 12)),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════ شاشة الجرد ═════════════════════════

class StockCountPage extends StatefulWidget {
  final String warehouseName;
  final List<Map<String, dynamic>> items;
  final Map<int, double> system;

  const StockCountPage({
    super.key,
    required this.warehouseName,
    required this.items,
    required this.system,
  });

  @override
  State<StockCountPage> createState() => _StockCountPageState();
}

class _StockCountPageState extends State<StockCountPage> {
  final Map<int, TextEditingController> _ctrls = {};
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    for (final it in widget.items) {
      final id = (it['id'] as num).toInt();
      _ctrls[id] = TextEditingController(text: _fmt(widget.system[id] ?? 0));
    }
  }

  @override
  void dispose() {
    for (final c in _ctrls.values) {
      c.dispose();
    }
    _search.dispose();
    super.dispose();
  }

  /// mode: 0 الكل، -1 تسوية النقص فقط، 1 تسوية الزيادة فقط
  void _save([int mode = 0]) {
    final out = <Map<String, dynamic>>[];
    for (final it in widget.items) {
      final id = (it['id'] as num).toInt();
      final sys = widget.system[id] ?? 0.0;
      final txt = _ctrls[id]!.text.trim();
      if (txt.isEmpty) continue;
      final counted = _parse(txt);
      if (counted < 0) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(tr('الكمية لا يمكن أن تكون سالبة', 'Quantity cannot be negative'))));
        return;
      }
      final diff = counted - sys;
      if (mode == -1 && diff >= 0) continue;
      if (mode == 1 && diff <= 0) continue;
      if (diff.abs() > 0.000001) {
        out.add({
          'itemId': id,
          'system': sys,
          'counted': counted,
          'diff': diff,
          'cost': _n(it['cost']),
        });
      }
    }
    Navigator.pop(context, out);
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.text.trim();
    final shown = widget.items
        .where((it) =>
            q.isEmpty ||
            it['name'].toString().contains(q) ||
            (it['barcode'] ?? '').toString().contains(q))
        .toList();
    Widget head(String t, {int flex = 1}) => Expanded(
          flex: flex,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 8),
            color: kBlue,
            alignment: Alignment.center,
            child: Text(t,
                style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        );
    Widget bottomBtn(String t, Color c, int mode) => Expanded(
          child: Material(
            color: c,
            child: InkWell(
              onTap: () => _save(mode),
              child: SizedBox(
                height: 54,
                child: Center(
                  child: Text(t,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold)),
                ),
              ),
            ),
          ),
        );
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('جرد: ${widget.warehouseName}', 'Count: ${widget.warehouseName}')),
        centerTitle: true,
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
          child: TextField(
            controller: _search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: tr('بحث عن مادة', 'Search for an item'),
              prefixIcon: Icon(Icons.search),
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
        ),
        Row(children: [
          head(tr('المادة', 'Item'), flex: 5),
          head(tr('الكمية الفعلية', 'Actual quantity'), flex: 3),
          head(tr('الوحدة', 'Unit'), flex: 2),
        ]),
        Expanded(
          child: ListView.builder(
            itemCount: shown.length,
            itemBuilder: (c, i) {
              final it = shown[i];
              final id = (it['id'] as num).toInt();
              return Container(
                decoration: BoxDecoration(
                  color: i.isEven ? Colors.white : const Color(0xFFF4F8FE),
                  border: Border(bottom: BorderSide(color: Colors.grey.shade300)),
                ),
                child: Row(children: [
                  Expanded(
                    flex: 5,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(it['name'].toString(),
                              style:
                                  const TextStyle(fontWeight: FontWeight.w600)),
                          Text(tr('في النظام: ${_fmt(widget.system[id] ?? 0)}', 'In system: ${_fmt(widget.system[id] ?? 0)}'),
                              style: const TextStyle(
                                  fontSize: 11, color: Colors.black54)),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 3,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: TextField(
                        controller: _ctrls[id],
                        textAlign: TextAlign.center,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: const InputDecoration(
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 2,
                    child: Text((it['unit'] ?? '').toString(),
                        textAlign: TextAlign.center),
                  ),
                ]),
              );
            },
          ),
        ),
      ]),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Row(children: [
          bottomBtn(tr('تسوية النقص', 'Settle shortage'), const Color(0xFFD32F2F), -1),
          bottomBtn(tr('تسوية الزيادة', 'Settle surplus'), const Color(0xFF2E9E4F), 1),
        ]),
      ),
    );
  }
}

// ═════════════════════════ سجل الجرد والتحويلات ═════════════════════════

class StockMovesPage extends StatelessWidget {
  final List<Map<String, String>> rows;

  const StockMovesPage({super.key, required this.rows});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar:
          AppBar(title: Text(tr('سجل الجرد والتحويل', 'Stock count and transfer log')), centerTitle: true),
      body: rows.isEmpty
          ? Center(child: Text(tr('لا توجد عمليات بعد', 'No operations yet')))
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: rows.length,
              itemBuilder: (c, i) {
                final r = rows[i];
                final isCount = r['kind'] == 'COUNT';
                return Card(
                  child: ListTile(
                    leading: CircleAvatar(
                      child:
                          Icon(isCount ? Icons.fact_check : Icons.swap_horiz),
                    ),
                    title: Text(r['title'] ?? ''),
                    subtitle: Text(r['subtitle'] ?? ''),
                  ),
                );
              },
            ),
    );
  }
}

// ═════════════════════════ شاشة إنشاء/تعديل الفاتورة ═════════════════════════

class InvoicePage extends StatefulWidget {
  final List<Map<String, dynamic>> accounts;
  final List<Map<String, dynamic>> warehouses;
  final List<Map<String, dynamic>> items;
  final Map<String, dynamic>? invoice;
  final String initialType;
  final int newId;
  final int newNo;
  final double defaultTaxRate;
  final String closedDate;
  final Future<Map<String, dynamic>?> Function(bool customer)? onAddParty;
  final Future<bool> Function(String code, double rest)? creditCheck;

  const InvoicePage({
    super.key,
    required this.accounts,
    required this.warehouses,
    required this.items,
    required this.invoice,
    this.initialType = 'SALE',
    required this.newId,
    required this.newNo,
    required this.defaultTaxRate,
    required this.closedDate,
    this.onAddParty,
    this.creditCheck,
  });

  @override
  State<InvoicePage> createState() => _InvoicePageState();
}

class _InvoicePageState extends State<InvoicePage> {
  late String _type;
  late String _accountCode;
  late int _warehouseId;
  late TextEditingController _noteCtrl;
  late TextEditingController _dateCtrl;
  late TextEditingController _paidCtrl;
  late TextEditingController _discCtrl;
  late List<Map<String, dynamic>> _lines;
  final _quickCtrl = TextEditingController();
  late bool _taxOn;
  late double _rate;
  String _payType = 'CASH'; // CASH / CREDIT / PARTIAL
  String _discType = 'AMOUNT'; // AMOUNT / PERCENT
  int _step = 0; // 0 البنود، 1 بيانات الفاتورة
  final ScrollController _linesScroll = ScrollController();
  int _lastAdded = 0;
  late TextEditingController _timeCtrl;
  late TextEditingController _refCtrl;
  late TextEditingController _extraCtrl;
  bool _printAfter = false;

  @override
  void initState() {
    super.initState();
    final inv = widget.invoice;
    _type = inv?['type']?.toString() ?? widget.initialType;
    _accountCode = inv?['accountCode']?.toString() ??
        widget.accounts.first['code'].toString();
    _warehouseId = inv != null
        ? (inv['warehouseId'] as num).toInt()
        : (widget.warehouses.first['id'] as num).toInt();
    _noteCtrl = TextEditingController(text: inv?['note']?.toString() ?? '');
    _timeCtrl = TextEditingController(
        text: inv?['time']?.toString() ??
            DateTime.now().toString().substring(11, 16));
    _refCtrl = TextEditingController(text: inv?['ref']?.toString() ?? '');
    _extraCtrl = TextEditingController(
        text: _n(inv?['extra']) > 0 ? _fmt(_n(inv?['extra'])) : '');
    _dateCtrl =
        TextEditingController(text: inv?['date']?.toString() ?? _today());
    _lines = inv == null
        ? []
        : (inv['lines'] as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();

    final oldRate = _n(inv?['taxRate']);
    _taxOn =
        inv == null ? (_type == 'SALE' || _type == 'SALE_RETURN') : oldRate > 0;
    _rate = oldRate > 0 ? oldRate : widget.defaultTaxRate;

    _discCtrl = TextEditingController();
    if (inv != null && _n(inv['discount']) > 0) {
      _discType = inv['discountType']?.toString() ?? 'AMOUNT';
      final dv = inv['discountValue'] ?? inv['discount'];
      _discCtrl.text = _fmt(_n(dv));
    }

    _paidCtrl = TextEditingController();
    if (inv != null) {
      final total = _n(inv['total']);
      final paid = _n(inv['paid']);
      if (paid >= total - 0.005) {
        _payType = 'CASH';
      } else if (paid <= 0.005) {
        _payType = 'CREDIT';
      } else {
        _payType = 'PARTIAL';
        _paidCtrl.text = _fmt(paid);
      }
    }
  }

  @override
  void dispose() {
    _quickCtrl.dispose();
    _linesScroll.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _quickMatches() {
    final t = _quickCtrl.text.trim().toLowerCase();
    if (t.isEmpty) return [];
    return widget.items
        .where((it) =>
            it['name'].toString().toLowerCase().contains(t) ||
            (it['barcode'] ?? '').toString().toLowerCase().contains(t))
        .take(6)
        .toList();
  }

  /// ينقل الشاشة إلى البطاقة التي أُضيفت أو زيدت كميتها
  void _scrollToLine(int idx) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_linesScroll.hasClients) return;
      final max = _linesScroll.position.maxScrollExtent;
      final last = idx >= _lines.length - 1;
      final target = last ? max : (idx * 140.0).clamp(0.0, max).toDouble();
      _linesScroll.animateTo(target,
          duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    });
  }

  void _addItemQuick(Map<String, dynamic> it) {
    final id = (it['id'] as num).toInt();
    final price = _defaultPrice(id);
    if (_type == 'SALE') {
      final e = (it['expiry'] ?? '').toString();
      if (e.isNotEmpty && e.compareTo(_today()) < 0) {
        _msg('تنبيه: ${it['name']} منتهي الصلاحية منذ $e');
      }
    }
    setState(() {
      final j = _lines.indexWhere((l) =>
          (l['itemId'] as num).toInt() == id &&
          (_n(l['mult']) == 0 || _n(l['mult']) == 1) &&
          (_n(l['price']) - price).abs() < 0.0001);
      if (j == -1) {
        _lines.add({'itemId': id, 'qty': 1.0, 'price': price, 'mult': 1.0});
        _lastAdded = _lines.length - 1;
      } else {
        _lines[j] = {..._lines[j], 'qty': _n(_lines[j]['qty']) + 1};
        _lastAdded = j;
      }
      _scrollToLine(_lastAdded);
      _quickCtrl.clear();
    });
  }

  double get _subtotal =>
      _lines.fold(0.0, (s, l) => s + _n(l['qty']) * _n(l['price']));

  double get _discount {
    final v = _parse(_discCtrl.text);
    final d = _discType == 'PERCENT' ? _subtotal * v / 100 : v;
    if (d < 0) return 0.0;
    if (d > _subtotal) return _r2(_subtotal);
    return _r2(d);
  }

  double get _net => _r2(_subtotal - _discount);

  double get _tax => _taxOn ? _r2(_net * _rate / 100) : 0.0;

  double get _total => _r2(_net + _tax);

  double get _paid {
    switch (_payType) {
      case 'CASH':
        return _total;
      case 'CREDIT':
        return 0.0;
      default:
        return _parse(_paidCtrl.text);
    }
  }

  String _itemName(int id) {
    final i = widget.items.indexWhere((x) => (x['id'] as num).toInt() == id);
    return i == -1 ? 'صنف محذوف' : widget.items[i]['name'].toString();
  }

  void _msg(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  double _priceFor(int itemId, String code) {
    final i =
        widget.items.indexWhere((x) => (x['id'] as num).toInt() == itemId);
    if (i == -1) return 0;
    final usePrice = _type == 'SALE' || _type == 'SALE_RETURN';
    if (!usePrice) return _n(widget.items[i]['cost']);
    final ai = widget.accounts.indexWhere((a) => a['code'].toString() == code);
    final wholesale = ai != -1 && widget.accounts[ai]['priceTier'] == 'wholesale';
    final w = _n(widget.items[i]['wholesale']);
    return (wholesale && w > 0) ? w : _n(widget.items[i]['price']);
  }

  double _defaultPrice(int itemId) => _priceFor(itemId, _accountCode);

  /// عند تغيير الزبون: تحديث أسعار البنود التي كانت على السعر الافتراضي.
  void _repriceLines(String oldCode) {
    if (widget.invoice != null || _accountCode == oldCode) return;
    setState(() {
      for (var i = 0; i < _lines.length; i++) {
        final id = (_lines[i]['itemId'] as num).toInt();
        if ((_n(_lines[i]['price']) - _priceFor(id, oldCode)).abs() < 0.0001) {
          _lines[i] = {..._lines[i], 'price': _priceFor(id, _accountCode)};
        }
      }
    });
  }

  double _itemCost(int itemId) {
    final i =
        widget.items.indexWhere((x) => (x['id'] as num).toInt() == itemId);
    return i == -1 ? 0 : _n(widget.items[i]['cost']);
  }

  /// يضيف صنفاً بالباركود (يزيد الكمية إن كان موجوداً). يعيد رسالة للعرض.
  String _addByBarcode(String code) {
    final i = widget.items
        .indexWhere((x) => (x['barcode'] ?? '').toString() == code.trim());
    if (i == -1) return 'لا يوجد صنف بالباركود $code';
    final it = widget.items[i];
    final id = (it['id'] as num).toInt();
    final price = _defaultPrice(id);
    String extra = '';
    if (_type == 'SALE') {
      final e = (it['expiry'] ?? '').toString();
      if (e.isNotEmpty && e.compareTo(_today()) < 0) {
        extra = tr(' ⚠ منتهي الصلاحية', ' ⚠ Expired');
      }
    }
    setState(() {
      final j = _lines.indexWhere((l) =>
          (l['itemId'] as num).toInt() == id &&
          (_n(l['mult']) == 0 || _n(l['mult']) == 1) &&
          (_n(l['price']) - price).abs() < 0.0001);
      if (j == -1) {
        _lines.add({'itemId': id, 'qty': 1.0, 'price': price, 'mult': 1.0});
        _lastAdded = _lines.length - 1;
      } else {
        _lines[j] = {..._lines[j], 'qty': _n(_lines[j]['qty']) + 1};
        _lastAdded = j;
      }
      _scrollToLine(_lastAdded);
    });
    return '✔ ${it['name']}$extra';
  }

  Future<void> _scanBarcodes() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => BarcodeScannerPage(
          title: tr('مسح أصناف الفاتورة', 'Clear invoice items'),
          onCode: _addByBarcode,
        ),
      ),
    );
  }

  Future<void> _addFromPicker() async {
    final id = await _pickItem(-1);
    if (id == null) return;
    final i = widget.items.indexWhere((x) => (x['id'] as num).toInt() == id);
    if (i != -1) _addItemQuick(widget.items[i]);
  }

  String _itemUnit2(int id) {
    final i = widget.items.indexWhere((x) => (x['id'] as num).toInt() == id);
    return i == -1 ? '' : (widget.items[i]['unit2'] ?? '').toString();
  }

  double _itemFactor(int id) {
    final i = widget.items.indexWhere((x) => (x['id'] as num).toInt() == id);
    return i == -1 ? 0.0 : _n(widget.items[i]['factor']);
  }

  String _itemUnit(int id) {
    final i = widget.items.indexWhere((x) => (x['id'] as num).toInt() == id);
    return i == -1 ? '' : (widget.items[i]['unit'] ?? '').toString();
  }

  /// نافذة بحث عن صنف بالاسم أو الباركود. تعيد رقم الصنف أو null.
  /// قائمة اختيار المادة: فقاعة صغيرة (180) تحت حقل البحث ومزاحة لليسار، 5 نتائج كحد أقصى
  Future<int?> _pickItem(int current) {
    final q = TextEditingController();
    return showDialog<int>(
      context: context,
      barrierColor: Colors.black26,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          final t = q.text.trim().toLowerCase();
          final shown = widget.items
              .where((it) {
                if (t.isEmpty) return true;
                return it['name'].toString().toLowerCase().contains(t) ||
                    (it['barcode'] ?? '').toString().toLowerCase().contains(t);
              })
              .take(5)
              .toList();
          return Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: EdgeInsets.only(
                  left: 40, top: MediaQuery.of(ctx).padding.top + 92),
              child: SizedBox(
                width: 180,
                child: Material(
                  elevation: 6,
                  color: const Color(0xFFF7F7F7),
                  borderRadius: BorderRadius.circular(4),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 4, 10, 0),
                        child: TextField(
                          controller: q,
                          autofocus: true,
                          onChanged: (_) => setD(() {}),
                          style: const TextStyle(fontSize: 14),
                          decoration: InputDecoration(
                            hintText: tr('بحث', 'Search'),
                            isDense: true,
                            prefixIcon: Icon(Icons.search, size: 18),
                            prefixIconConstraints:
                                BoxConstraints(minWidth: 28, minHeight: 28),
                          ),
                        ),
                      ),
                      if (shown.isEmpty)
                        Padding(
                          padding: EdgeInsets.all(12),
                          child: Text(tr('لا توجد مواد', 'No items'),
                              style: TextStyle(fontSize: 14)),
                        ),
                      for (var k = 0; k < shown.length; k++) ...[
                        Divider(
                            height: 2,
                            thickness: 1.5,
                            color: Colors.grey.shade300),
                        InkWell(
                          onTap: () =>
                              Navigator.pop(ctx, (shown[k]['id'] as num).toInt()),
                          child: Container(
                            width: double.infinity,
                            color: (shown[k]['id'] as num).toInt() == current
                                ? const Color(0xFFE3EEFC)
                                : null,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 10),
                            child: Text(
                              shown[k]['name'].toString(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 15),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _next() {
    if (_lines.isEmpty) {
      _msg(tr('أضف بنداً واحداً على الأقل', 'Add at least one line'));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _step = 1);
  }

  Future<void> _save() async {
    if (_lines.isEmpty) {
      _msg(tr('أضف بنداً واحداً على الأقل', 'Add at least one line'));
      return;
    }
    if (widget.closedDate.isNotEmpty &&
        _dateCtrl.text.compareTo(widget.closedDate) <= 0) {
      _msg('هذه الفترة مقفلة، اختر تاريخاً بعد ${widget.closedDate}');
      return;
    }
    final total = _total;
    final paid = _r2(_paid);
    if (paid < 0 || paid > total + 0.005) {
      _msg(tr('المبلغ المدفوع يجب أن يكون بين 0 والإجمالي', 'The paid amount must be between 0 and the total'));
      return;
    }
    final restAmt = _r2(total - paid);
    if (_type == 'SALE' && restAmt > 0.005 && widget.creditCheck != null) {
      final ok = await widget.creditCheck!(_accountCode, restAmt);
      if (!ok || !mounted) return;
    }

    // التكلفة وقت البيع لحساب الربح
    double profit = 0;
    final isSaleType = _type == 'SALE' || _type == 'SALE_RETURN';
    final lines = _lines.map((l) {
      final m = Map<String, dynamic>.from(l);
      final cost = _itemCost((l['itemId'] as num).toInt());
      m['cost'] = cost;
      if (isSaleType) {
        final p = _n(l['qty']) * (_n(l['price']) - cost);
        profit += (_type == 'SALE_RETURN') ? -p : p;
      }
      return m;
    }).toList();
    // الخصم يخفض ربح البيع ويرفع خسارة المرتجع
    profit -= _type == 'SALE_RETURN' ? -_discount : _discount;

    Navigator.pop(context, {
      'id': widget.invoice?['id'] ?? widget.newId,
      'no': widget.invoice?['no'] ?? widget.newNo,
      'type': _type,
      'accountCode': _accountCode,
      'warehouseId': _warehouseId,
      'date': widget.invoice?['date'] ?? _dateCtrl.text,
      'note': _noteCtrl.text.trim(),
      'time': _timeCtrl.text.trim(),
      'ref': _refCtrl.text.trim(),
      'extra': _type == 'PURCHASE' ? _parse(_extraCtrl.text) : 0.0,
      'print': _printAfter,
      'subtotal': _r2(_subtotal),
      'discountType': _discType,
      'discountValue': _parse(_discCtrl.text),
      'discount': _discount,
      'net': _net,
      'taxRate': _taxOn ? _rate : 0.0,
      'tax': _tax,
      'total': total,
      'paid': paid,
      'profit': isSaleType ? _r2(profit) : 0.0,
      'lines': lines,
    });
  }

  Widget _noBorderDd<T>({
    Key? key,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) =>
      DropdownButtonFormField<T>(
        key: key,
        initialValue: value,
        isExpanded: true,
        items: items,
        onChanged: onChanged,
        decoration:
            const InputDecoration(border: InputBorder.none, isDense: true),
      );

  Widget _stepItems() {
    var qtySum = 0.0;
    for (final l in _lines) {
      qtySum += _n(l['qty']);
    }
    final matches = _quickCtrl.text.trim().isEmpty
        ? <Map<String, dynamic>>[]
        : _quickMatches().take(5).toList(); // 5 نتائج كحد أقصى
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
        child: tfRow(
          tr('المادة', 'Item'),
          _quickCtrl,
          hint: tr('ادخل اسم المادة', 'Enter the item name'),
          onChanged: (_) => setState(() {}),
          suffix: Row(mainAxisSize: MainAxisSize.min, children: [
            if (_quickCtrl.text.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.clear),
                onPressed: () => setState(_quickCtrl.clear),
              ),
            IconButton(
              tooltip: tr('مسح باركود بالكاميرا', 'Scan barcode with camera'),
              icon: const Icon(Icons.qr_code_scanner, color: kBlue),
              onPressed: _scanBarcodes,
            ),
            IconButton(
              tooltip: tr('قائمة المواد', 'Items list'),
              icon: const Icon(Icons.list_alt, color: kBlue),
              onPressed: _addFromPicker,
            ),
          ]),
        ),
      ),
      Expanded(
        child: Stack(children: [
          ListView(
            controller: _linesScroll,
            padding: const EdgeInsets.all(10),
            children: [
              if (_lines.isEmpty)
                Padding(
                  padding: EdgeInsets.all(40),
                  child: Center(
                      child: Text(tr('ابحث عن مادة أو امسح الباركود لإضافتها', 'Search for an item or scan a barcode to add it'),
                          style: TextStyle(color: Colors.black54))),
                ),
              for (var i = 0; i < _lines.length; i++)
                _LineCard(
                  key: ObjectKey(_lines[i]),
                  index: i + 1,
                  line: _lines[i],
                  name: _itemName((_lines[i]['itemId'] as num).toInt()),
                  unit: _itemUnit((_lines[i]['itemId'] as num).toInt()),
                  unit2: _itemUnit2((_lines[i]['itemId'] as num).toInt()),
                  factor: _itemFactor((_lines[i]['itemId'] as num).toInt()),
                  onChanged: () => setState(() {}),
                  onDelete: () => setState(() => _lines.removeAt(i)),
                ),
            ],
          ),
          // فقاعة نتائج البحث فوق البطاقات: صغيرة ومزاحة نحو يسار الشاشة
          if (_quickCtrl.text.trim().isNotEmpty)
            Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 40),
                child: SizedBox(
                  width: 180,
                  child: Material(
                    elevation: 6,
                    color: const Color(0xFFF7F7F7),
                    borderRadius: BorderRadius.circular(4),
                    clipBehavior: Clip.antiAlias,
                    child: matches.isEmpty
                        ? Padding(
                            padding: EdgeInsets.all(12),
                            child: Text(tr('لا توجد مواد', 'No items'),
                                style: TextStyle(fontSize: 14)),
                          )
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var k = 0; k < matches.length; k++) ...[
                                if (k > 0)
                                  Divider(
                                      height: 2,
                                      thickness: 1.5,
                                      color: Colors.grey.shade300),
                                InkWell(
                                  onTap: () => _addItemQuick(matches[k]),
                                  child: Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 14, vertical: 10),
                                    child: Text(
                                      matches[k]['name'].toString(),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 15),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                  ),
                ),
              ),
            ),
        ]),
      ),
      Container(
        color: const Color(0xFFFFF6DC),
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            Text(tr('بنود: ${_lines.length}', 'Lines: ${_lines.length}'),
                style: const TextStyle(fontWeight: FontWeight.bold)),
            Text(tr('كمية: ${_fmt(qtySum)}', 'Qty: ${_fmt(qtySum)}'),
                style: const TextStyle(fontWeight: FontWeight.bold)),
            Text(tr('مجموع: ${_money(_subtotal)}', 'Total: ${_money(_subtotal)}'),
                style: const TextStyle(
                    fontWeight: FontWeight.bold, color: kBlueDark)),
          ],
        ),
      ),
    ]);
  }

  bool get _isSaleType => _type == 'SALE' || _type == 'SALE_RETURN';

  Widget _roRow(String label, double v) => FieldRow(
        label: label,
        child: Container(
          alignment: AlignmentDirectional.centerStart,
          color: const Color(0xFFF1F3F6),
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
          child: Text(_money(v), style: const TextStyle(fontSize: 15)),
        ),
      );

  Widget _payOpt(String v, String label) {
    final on = _payType == v;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _payType = v),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(on ? Icons.radio_button_checked : Icons.radio_button_off,
                color: kBlue, size: 22),
            const SizedBox(width: 4),
            Text(label),
          ]),
        ),
      ),
    );
  }

  String _balanceText() {
    final i = widget.accounts.indexWhere((a) => a['code'].toString() == _accountCode);
    if (i == -1) return '';
    final a = widget.accounts[i];
    final bal = _n(a['balance']);
    final asset = a['type'] == 'أصول';
    final debit = asset ? bal >= 0 : bal < 0;
    return 'الرصيد ${_money(bal.abs())} (${debit ? 'مدين / عليه' : tr('دائن / له', 'Credit / owed to')})';
  }

  String _accountName() {
    final i = widget.accounts.indexWhere((a) => a['code'].toString() == _accountCode);
    return i == -1 ? '' : widget.accounts[i]['name'].toString();
  }

  Future<void> _chooseAccount() async {
    final a = await pickFromList(
      context,
      title: tr('اختيار الحساب', 'Select account'),
      list: widget.accounts,
      titleOf: (x) => x['name'].toString(),
      subtitleOf: (x) => x['code'].toString(),
    );
    if (a == null) return;
    final old = _accountCode;
    setState(() => _accountCode = a['code'].toString());
    _repriceLines(old);
  }

  Widget _stepDetails() {
    final total = _total;
    final paid = _r2(_paid);
    return ListView(
      padding: const EdgeInsets.all(10),
      children: [
        FieldRow(
          label: tr('اسم الحساب', 'Account name'),
          child: Row(children: [
            Expanded(
              child: InkWell(
                onTap: _chooseAccount,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(_accountName(),
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15)),
                ),
              ),
            ),
            if (widget.onAddParty != null)
              IconButton(
                tooltip: tr('إضافة زبون أو مورد', 'Add customer or supplier'),
                icon: const Icon(Icons.person_add_alt_1, color: kBlue),
                onPressed: () async {
                  final acc = await widget.onAddParty!(_isSaleType);
                  if (acc == null || !mounted) return;
                  setState(() {
                    widget.accounts.add(acc);
                    _accountCode = acc['code'].toString();
                  });
                },
              ),
            IconButton(
              icon: const Icon(Icons.search, color: kBlue),
              onPressed: _chooseAccount,
            ),
          ]),
        ),
        Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border.all(color: kBlue.withValues(alpha: 0.7)),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(_balanceText(),
              style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
        FieldRow(
          label: tr('نمط الدفع', 'Payment mode'),
          child: Row(children: [
            _payOpt('CASH', tr('نقداً', 'Cash')),
            _payOpt('CREDIT', tr('آجل', 'Credit')),
            _payOpt('PARTIAL', tr('جزئي', 'Partial')),
          ]),
        ),
        FieldRow(
          label: tr('المخزن', 'Warehouse'),
          child: _noBorderDd<int>(
            value: _warehouseId,
            items: widget.warehouses
                .map((w) => DropdownMenuItem<int>(
                    value: (w['id'] as num).toInt(),
                    child: Text(w['name'].toString())))
                .toList(),
            onChanged: (v) => _warehouseId = v!,
          ),
        ),
        _roRow(tr('مجموع الفاتورة', 'Invoice total'), _subtotal),
        Row(children: [
          Expanded(
            flex: 3,
            child: tfRow(_isSaleType ? tr('حسم ممنوح', 'Discount given') : tr('حسم مكتسب', 'Discount earned'), _discCtrl,
                keyboard: const TextInputType.numberWithOptions(decimal: true), onChanged: (_) => setState(() {})),
          ),
          const SizedBox(width: 6),
          Expanded(
            flex: 2,
            child: FieldRow(
              label: tr('نوعه', 'Type'),
              child: _noBorderDd<String>(
                value: _discType,
                items: [
                  DropdownMenuItem(value: 'AMOUNT', child: Text(tr('مبلغ', 'Amount'))),
                  DropdownMenuItem(value: 'PERCENT', child: Text('%')),
                ],
                onChanged: (v) => setState(() => _discType = v!),
              ),
            ),
          ),
        ]),
        FieldRow(
          label: tr('ضريبة ${_fmt(_rate)}%', 'Tax ${_fmt(_rate)}%'),
          child: Row(children: [
            Expanded(child: Text(_taxOn ? _money(_tax) : tr('غير مطبقة', 'Not applied'))),
            Switch(value: _taxOn, onChanged: (v) => setState(() => _taxOn = v)),
          ]),
        ),
        _roRow(tr('صافي الفاتورة', 'Net invoice'), total),
        if (_type == 'PURCHASE')
          tfRow(tr('تكاليف إضافية', 'Additional costs'), _extraCtrl,
              keyboard: const TextInputType.numberWithOptions(decimal: true), hint: tr('شحن/جمارك: تُدفع نقداً وتُضاف لتكلفة المواد', 'Shipping/customs: paid in cash and added to item cost')),
        if (_payType == 'PARTIAL')
          tfRow(_isSaleType ? tr('المبلغ المقبوض', 'Amount received') : tr('المبلغ المدفوع', 'Amount paid'), _paidCtrl,
              keyboard: const TextInputType.numberWithOptions(decimal: true), onChanged: (_) => setState(() {}))
        else
          _roRow(_isSaleType ? tr('المبلغ المقبوض', 'Amount received') : tr('المبلغ المدفوع', 'Amount paid'), paid),
        _roRow(tr('المبلغ المتبقي', 'Remaining amount'), total - paid),
        tfRow(
          tr('التاريخ', 'Date'),
          _dateCtrl,
          readOnly: true,
          suffix: const Icon(Icons.edit_calendar, color: kBlue),
          onTap: () async {
            final d = await showDatePicker(
              context: context,
              initialDate: DateTime.tryParse(_dateCtrl.text) ?? DateTime.now(),
              firstDate: DateTime(2020),
              lastDate: DateTime(2100),
            );
            if (d != null) {
              setState(() => _dateCtrl.text = d.toString().split(' ').first);
            }
          },
        ),
        tfRow(tr('الوقت', 'Time'), _timeCtrl),
        tfRow(tr('رقم الورقة', 'Paper number'), _refCtrl),
        tfRow(tr('ملاحظات', 'Notes'), _noteCtrl, maxLines: 2),
        Container(
          color: const Color(0xFFFFF6DC),
          child: CheckboxListTile(
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(tr('طباعة الفاتورة أيضاً', 'Also print the invoice')),
            value: _printAfter,
            onChanged: (v) => setState(() => _printAfter = v ?? false),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.invoice == null
        ? '${invTypeLabel(_type)} #${widget.newNo}'
        : 'تعديل: ${invTypeLabel(_type)} #${widget.invoice!['no'] ?? ''}';
    return PopScope(
      canPop: _step == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _step = 0);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(title),
          centerTitle: true,
          actions: [
            PopupMenuButton<String>(
              tooltip: tr('نوع الفاتورة', 'Invoice type'),
              onSelected: (v) => setState(() {
                _type = v;
                if (widget.invoice == null) {
                  _taxOn = _type == 'SALE' || _type == 'SALE_RETURN';
                }
              }),
              itemBuilder: (_) => [
                PopupMenuItem(value: 'SALE', child: Text(tr('فاتورة مبيعات', 'Sales invoice'))),
                PopupMenuItem(value: 'PURCHASE', child: Text(tr('فاتورة مشتريات', 'Purchase invoice'))),
                PopupMenuItem(value: 'SALE_RETURN', child: Text(tr('مرتجع مبيعات', 'Sales return'))),
                PopupMenuItem(
                    value: 'PURCHASE_RETURN', child: Text(tr('مرتجع مشتريات', 'Purchase return'))),
              ],
            ),
          ],
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () {
              if (_step == 1) {
                setState(() => _step = 0);
              } else {
                Navigator.pop(context);
              }
            },
          ),
        ),
        body: _step == 0 ? _stepItems() : _stepDetails(),
        bottomNavigationBar: Material(
          color: kBlue,
          child: SafeArea(
            top: false,
            child: InkWell(
              onTap: _step == 0 ? _next : _save,
              child: SizedBox(
                height: 54,
                width: double.infinity,
                child: Center(
                  child: Text(_step == 0 ? tr('التالي', 'Next') : tr('حفظ وإنهاء', 'Save and finish'),
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.bold)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// بطاقة بند في الفاتورة: الوحدة / الكمية / السعر / المجموع بحقول قابلة للتعديل مباشرة
/// الكمية المخزّنة دائماً بالوحدة الأساسية، و mult = عدد الوحدات الأساسية في الوحدة المختارة.
class _LineCard extends StatefulWidget {
  final int index;
  final Map<String, dynamic> line;
  final String name;
  final String unit;
  final String unit2;
  final double factor;
  final VoidCallback onChanged;
  final VoidCallback onDelete;

  const _LineCard({
    super.key,
    required this.index,
    required this.line,
    required this.name,
    required this.unit,
    this.unit2 = '',
    this.factor = 0,
    required this.onChanged,
    required this.onDelete,
  });

  @override
  State<_LineCard> createState() => _LineCardState();
}

class _LineCardState extends State<_LineCard> {
  late final TextEditingController _q;
  late final TextEditingController _p;
  final FocusNode _fq = FocusNode();
  final FocusNode _fp = FocusNode();

  void _selAll(TextEditingController c, FocusNode f) {
    if (f.hasFocus) {
      c.selection = TextSelection(baseOffset: 0, extentOffset: c.text.length);
    }
  }

  double get _m {
    final m = _n(widget.line['mult']);
    return m <= 0 ? 1.0 : m;
  }

  @override
  void initState() {
    super.initState();
    _q = TextEditingController(text: _fmt(_n(widget.line['qty']) / _m));
    _p = TextEditingController(text: _fmt(_n(widget.line['price']) * _m));
    _fq.addListener(() => _selAll(_q, _fq));
    _fp.addListener(() => _selAll(_p, _fp));
  }

  @override
  void dispose() {
    _q.dispose();
    _p.dispose();
    _fq.dispose();
    _fp.dispose();
    super.dispose();
  }

  Widget _cell(String label, Widget child) => Expanded(
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 2),
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(color: Colors.grey.shade400),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Column(children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 4),
              color: kBlue,
              child: Text(label,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 11,
                      color: Colors.white,
                      fontWeight: FontWeight.bold)),
            ),
            SizedBox(height: 38, child: Center(child: child)),
          ]),
        ),
      );

  void _push() {
    widget.line['qty'] = _parse(_q.text) * _m;
    widget.line['price'] = _parse(_p.text) / _m;
    widget.line['mult'] = _m;
    widget.onChanged();
  }

  Widget _field(TextEditingController c, FocusNode f) => TextField(
        controller: c,
        focusNode: f,
        onTap: () => c.selection =
            TextSelection(baseOffset: 0, extentOffset: c.text.length),
        textAlign: TextAlign.center,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        onChanged: (_) => _push(),
        decoration:
            const InputDecoration(border: InputBorder.none, isDense: true),
      );

  Widget _unitCell() {
    if (widget.unit2.isEmpty || widget.factor <= 0) return Text(widget.unit);
    return DropdownButtonHideUnderline(
      child: DropdownButton<double>(
        value: _m == widget.factor ? widget.factor : 1.0,
        isExpanded: true,
        alignment: AlignmentDirectional.center,
        style: const TextStyle(fontSize: 13, color: Colors.black),
        items: [
          DropdownMenuItem(value: 1.0, child: Text(widget.unit)),
          DropdownMenuItem(value: widget.factor, child: Text(widget.unit2)),
        ],
        onChanged: (v) {
          if (v == null) return;
          // السعر بالوحدة الأساسية ثابت، والمعروض يتبدل حسب الوحدة
          final basePrice = _n(widget.line['price']);
          widget.line['mult'] = v;
          widget.line['qty'] = _parse(_q.text) * v;
          _p.text = _fmt(basePrice * v);
          setState(() {});
          widget.onChanged();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = _n(widget.line['qty']) * _n(widget.line['price']);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: kBlue.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(children: [
        Row(children: [
          Expanded(
            child: Text('${widget.index}- ${widget.name}',
                style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: kBlueDark)),
          ),
          InkWell(
            onTap: widget.onDelete,
            child: const Padding(
              padding: EdgeInsets.all(4),
              child: Icon(Icons.delete, color: Colors.red, size: 22),
            ),
          ),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          _cell(tr('الوحدة', 'Unit'), _unitCell()),
          _cell(tr('الكمية', 'Quantity'), _field(_q, _fq)),
          _cell(tr('السعر', 'Price'), _field(_p, _fp)),
          _cell(
              tr('المجموع', 'Subtotal'),
              Text(_money(total),
                  style: const TextStyle(fontWeight: FontWeight.bold))),
        ]),
      ]),
    );
  }
}

// ═════════════════════════ التصدير (Excel / PDF / نسخ احتياطي) ═════════════════════════

/// تصدير Excel وPDF ونسخ احتياطي. يعمل على الويب وأندرويد.
/// الخط العربي مضمّن في arabic_font.dart.
class ExportService {
  /// شعار المحل (يُضاف أعلى الفواتير والإيصالات إن وُجد)
  static Uint8List? shopLogo;

  static List<pw.Widget> _logoWidget(double h) => shopLogo == null
      ? const <pw.Widget>[]
      : [
          pw.Center(
            child: pw.SizedBox(
              height: h,
              child: pw.Image(pw.MemoryImage(shopLogo!), fit: pw.BoxFit.contain),
            ),
          ),
          pw.SizedBox(height: 6),
        ];

  // ───────────────────────── PDF ─────────────────────────

  static pw.Font? _fReg;
  static pw.Font? _fBold;

  /// خط عربي مضمّن داخل التطبيق (لا يحتاج إنترنت).
  static Future<pw.ThemeData> _theme() async {
    _fReg ??= pw.Font.ttf(
        Uint8List.fromList(base64Decode(kArabicFontRegular)).buffer.asByteData());
    _fBold ??= pw.Font.ttf(
        Uint8List.fromList(base64Decode(kArabicFontBold)).buffer.asByteData());
    return pw.ThemeData.withFont(
      base: _fReg!,
      bold: _fBold!,
      italic: _fReg!,
      boldItalic: _fBold!,
    );
  }

  static bool get _rtl => appLangCode() != 'en';
  static pw.TextDirection get _dir =>
      _rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr;
  static String _t(String ar, String en) => _rtl ? ar : en;
  static final RegExp _arRe = RegExp(r'[\u0600-\u06FF]');

  /// اتجاه نص يدخله المستخدم (اسم صنف/متجر): عربي → RTL وإلا حسب لغة الفاتورة
  static pw.TextDirection _dirOf(String s) =>
      _arRe.hasMatch(s) ? pw.TextDirection.rtl : _dir;

  static pw.Widget _cell(String t, {bool head = false}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.all(5),
      child: pw.Text(
        t,
        textDirection: head ? _dir : _dirOf(t),
        style: pw.TextStyle(
          font: _fReg,
          fontBold: _fBold,
          fontWeight: head ? pw.FontWeight.bold : pw.FontWeight.normal,
        ),
      ),
    );
  }

  /// جدول: العربية تُرتّب الأعمدة من اليمين لليسار (نعكس القوائم لأن الجدول يرسم من اليسار).
  static pw.Widget _table(
    List<String> headers,
    List<List<String>> rows, {
    Map<int, double>? flex,
  }) {
    final n = headers.length;
    final widths = <int, pw.TableColumnWidth>{};
    for (var i = 0; i < n; i++) {
      widths[_rtl ? n - 1 - i : i] = pw.FlexColumnWidth(flex?[i] ?? 1);
    }
    List<String> ord(List<String> l) => _rtl ? l.reversed.toList() : l;
    return pw.Table(
      border: pw.TableBorder.all(color: PdfColors.grey600, width: 0.5),
      columnWidths: widths,
      children: [
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: PdfColors.grey300),
          children: ord(headers).map((h) => _cell(h, head: true)).toList(),
        ),
        ...rows.map(
          (r) => pw.TableRow(
            children: ord(r).map((c) => _cell(c)).toList(),
          ),
        ),
      ],
    );
  }

  static pw.Widget _line(String text, {bool bold = false, double size = 11}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Text(
        text,
        textAlign: _rtl ? pw.TextAlign.right : pw.TextAlign.left,
        textDirection: _dir,
        style: pw.TextStyle(
          font: _fReg,
          fontBold: _fBold,
          fontSize: size,
          fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
        ),
      ),
    );
  }

  static Future<Uint8List> receiptPdf({
    required String shopName,
    required bool isReceipt, // true: سند قبض، false: سند دفع
    required String no,
    required String date,
    required String party,
    required String amount,
    required String note,
    String balanceAfter = '',
  }) async {
    final doc = pw.Document();
    final theme = await _theme();
    final title = isReceipt
        ? _t('سند قبض', 'Receipt voucher')
        : _t(tr('سند دفع', 'Payment voucher'), 'Payment voucher');
    doc.addPage(
      pw.Page(
        pageTheme: pw.PageTheme(
          pageFormat: PdfPageFormat.a5,
          textDirection: _dir,
          theme: theme,
          margin: const pw.EdgeInsets.all(28),
        ),
        build: (ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            ..._logoWidget(60),
            _line(shopName, bold: true, size: 20),
            pw.SizedBox(height: 4),
            _line('$title ${_t(tr('رقم', 'No.'), 'No.')} $no', bold: true, size: 16),
            _line('${_t(tr('التاريخ', 'Date'), 'Date')}: $date'),
            pw.SizedBox(height: 10),
            _table(
              [_t(tr('البيان', 'Details'), 'Details'), _t(tr('القيمة', 'Value'), 'Value')],
              [
                [
                  isReceipt
                      ? _t('استلمنا من', 'Received from')
                      : _t('دفعنا إلى', 'Paid to'),
                  party
                ],
                [_t(tr('المبلغ', 'Amount'), 'Amount'), amount],
                [_t(tr('البيان', 'Details'), 'Note'), note],
                if (balanceAfter.isNotEmpty)
                  [_t('الرصيد بعد السند', 'Balance after voucher'), balanceAfter],
              ],
              flex: {0: 1.2, 1: 2.5},
            ),
            pw.SizedBox(height: 40),
            pw.Table(
              columnWidths: const {
                0: pw.FlexColumnWidth(1),
                1: pw.FlexColumnWidth(1)
              },
              children: [
                () {
                  final rec = pw.Text(
                      _t('توقيع المستلم', 'Recipient signature'),
                      textAlign: _rtl ? pw.TextAlign.right : pw.TextAlign.left,
                      textDirection: _dir);
                  final acc = pw.Text(
                      _t('توقيع المحاسب', 'Accountant signature'),
                      textAlign: _rtl ? pw.TextAlign.left : pw.TextAlign.right,
                      textDirection: _dir);
                  return pw.TableRow(children: _rtl ? [acc, rec] : [rec, acc]);
                }(),
              ],
            ),
          ],
        ),
      ),
    );
    return doc.save();
  }

  /// إيصال/فاتورة بتصميم مضغوط: ترويسة، جدول بحدود، مربع إجماليات، عنوان، QR.
  /// [format] = roll80 للإيصال الحراري، أو A5 مع [wide] لتوزيع الإجماليات والتواصل جنباً إلى جنب.
  /// الصف الذي يحوي عنصراً ثالثاً في [totals] يُعرض بخط عريض.
  static Future<Uint8List> thermalPdf({
    required String shopName,
    required String title,
    required String date,
    required String party,
    required List<List<String>> lines, // الاسم، الكمية، السعر، المجموع
    required List<List<String>> totals,
    String note = '',
    String footer = '',
    String no = '',
    String time = '',
    String cashier = '',
    String address = '',
    String phone = '',
    String copyLabel = '',
    double discount = 0,
    String qrData = '',
    PdfPageFormat? format,
    bool wide = false,
  }) async {
    final doc = pw.Document();
    final theme = await _theme();
    final rtl = _rtl;
    final fs = wide ? 1.15 : 1.0;
    final startA = rtl ? pw.TextAlign.right : pw.TextAlign.left;
    final endA = rtl ? pw.TextAlign.left : pw.TextAlign.right;
    pw.Widget t(String x,
            {bool bold = false,
            double size = 9,
            pw.TextAlign? a,
            bool dyn = false}) =>
        pw.Text(
          x,
          textAlign: a ?? startA,
          textDirection: dyn ? _dirOf(x) : _dir,
          style: pw.TextStyle(
            font: _fReg,
            fontBold: _fBold,
            fontSize: size * fs,
            fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
          ),
        );
    // صف من عنصرين: [start] عند بداية الاتجاه و[end] عند نهايته
    pw.Widget pair(pw.Widget start, pw.Widget end,
        {double fStart = 1, double fEnd = 1}) {
      final cells = rtl ? [end, start] : [start, end];
      final fl = rtl ? [fEnd, fStart] : [fStart, fEnd];
      return pw.Table(
        columnWidths: {
          0: pw.FlexColumnWidth(fl[0]),
          1: pw.FlexColumnWidth(fl[1]),
        },
        children: [pw.TableRow(children: cells)],
      );
    }

    pw.Widget info(String a, String b) => pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
          child: pair(t(a), t(b, a: endA)),
        );
    pw.Widget cell(String x,
            {bool bold = false, bool start = false, bool fill = false}) =>
        pw.Container(
          color: fill ? PdfColors.grey200 : null,
          padding: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 3),
          alignment: start
              ? (rtl ? pw.Alignment.centerRight : pw.Alignment.centerLeft)
              : pw.Alignment.center,
          child: t(x,
              bold: bold,
              size: 8.5,
              a: start ? startA : pw.TextAlign.center,
              dyn: start),
        );
    final border = pw.Border.all(width: 0.6);
    // الأعمدة بترتيب منطقي (من بداية الاتجاه): الرقم، الصنف، الكمية، السعر، الإجمالي
    const flexes = [1.1, 5.0, 1.4, 1.8, 2.2];
    final heads = [
      _t('م', '#'),
      _t('اسم الصنف', 'Item'),
      _t('كمية', 'Qty'),
      _t('سعر', 'Price'),
      _t(tr('الإجمالي', 'Total'), 'Total'),
    ];
    List<T> ord<T>(List<T> l) => rtl ? l.reversed.toList() : l;
    final table = pw.Table(
      border: pw.TableBorder.all(width: 0.6),
      columnWidths: {
        for (var i = 0; i < 5; i++)
          (rtl ? 4 - i : i): pw.FlexColumnWidth(flexes[i]),
      },
      children: [
        pw.TableRow(children: ord([
          for (var i = 0; i < 5; i++)
            cell(heads[i], bold: true, fill: true, start: false),
        ])),
        for (var i = 0; i < lines.length; i++)
          pw.TableRow(children: ord([
            cell('${i + 1}'),
            cell(lines[i][0], start: true),
            cell(lines[i][1]),
            cell(lines[i][2]),
            cell(lines[i][3]),
          ])),
      ],
    );
    pw.Widget totRow(String label, String value, {bool bold = false}) =>
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
          decoration: const pw.BoxDecoration(
              border: pw.Border(bottom: pw.BorderSide(width: 0.4))),
          child: pair(
            t(label, bold: bold, size: bold ? 11 : 9.5),
            t(value, bold: true, size: bold ? 11 : 9.5, a: endA),
          ),
        );
    final totalsBox = pw.Container(
      decoration: pw.BoxDecoration(border: border),
      child: pw.Column(children: [
        for (final r in totals) totRow(r[0], r[1], bold: r.length > 2),
      ]),
    );
    final contact = <pw.Widget>[
      if (address.isNotEmpty || phone.isNotEmpty)
        pw.Container(
          padding: const pw.EdgeInsets.all(4),
          decoration: pw.BoxDecoration(
            border: border,
            borderRadius: pw.BorderRadius.circular(8),
          ),
          child: pw.Column(children: [
            if (address.isNotEmpty)
              t(address, bold: true, a: pw.TextAlign.center, dyn: true),
            if (phone.isNotEmpty)
              t(phone, bold: true, a: pw.TextAlign.center),
          ]),
        ),
      if (qrData.isNotEmpty) ...[
        pw.SizedBox(height: 8),
        pw.Center(
          child: pw.BarcodeWidget(
            barcode: pw.Barcode.qrCode(),
            data: qrData,
            width: wide ? 80 : 70,
            height: wide ? 80 : 70,
          ),
        ),
      ],
    ];
    doc.addPage(
      pw.Page(
        pageTheme: pw.PageTheme(
          pageFormat: format ?? PdfPageFormat.roll80,
          textDirection: _dir,
          theme: theme,
          margin: pw.EdgeInsets.all(wide ? 18 : 8),
        ),
        build: (ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          mainAxisSize: pw.MainAxisSize.min,
          children: [
            ..._logoWidget(wide ? 50 : 55),
            t(shopName, bold: true, size: 20, a: pw.TextAlign.center, dyn: true),
            pw.SizedBox(height: 2),
            t(title, bold: true, size: 10, a: pw.TextAlign.center),
            pw.SizedBox(height: 4),
            info('${_t(tr('رقم', 'No.'), 'No.')}: $no',
                '${_t(tr('التاريخ', 'Date'), 'Date')}: $date'),
            if (time.isNotEmpty || copyLabel.isNotEmpty)
              info(copyLabel, time.isEmpty ? '' : '${_t(tr('الوقت', 'Time'), 'Time')}: $time'),
            if (cashier.isNotEmpty)
              info('${_t('كاشير', 'Cashier')}: $cashier', ''),
            pw.Container(
              margin: const pw.EdgeInsets.only(top: 3, bottom: 5),
              padding: const pw.EdgeInsets.all(3),
              decoration: pw.BoxDecoration(border: border),
              child: pair(
                t('${_t(tr('الاسم', 'Name'), 'Name')}: ', bold: true),
                t(party, a: startA, dyn: true),
                fStart: 1,
                fEnd: 6,
              ),
            ),
            table,
            pw.SizedBox(height: 6),
            if (wide)
              pair(
                pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(horizontal: 6),
                    child: pw.Column(children: contact)),
                pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(horizontal: 6),
                    child: totalsBox),
                fStart: 4,
                fEnd: 5,
              )
            else ...[
              totalsBox,
              pw.SizedBox(height: 6),
              ...contact,
            ],
            if (note.isNotEmpty) ...[pw.SizedBox(height: 4), t(note, dyn: true)],
            if (footer.isNotEmpty) ...[
              pw.SizedBox(height: 6),
              t(footer, a: pw.TextAlign.center, dyn: true),
            ],
            pw.SizedBox(height: wide ? 6 : 14),
          ],
        ),
      ),
    );
    return doc.save();
  }

  static Future<Uint8List> statementPdf({
    required String shopName,
    required String title,
    required String balance,
    required List<List<String>> rows, // التاريخ، البيان، الحركة، الرصيد
  }) async {
    final doc = pw.Document();
    final theme = await _theme();
    doc.addPage(
      pw.MultiPage(
        pageTheme: pw.PageTheme(
          pageFormat: PdfPageFormat.a4,
          textDirection: _dir,
          theme: theme,
          margin: const pw.EdgeInsets.all(32),
        ),
        build: (ctx) => [
          _line(shopName, bold: true, size: 20),
          _line('${_t('كشف حساب', 'Account statement')}: $title',
              bold: true, size: 15),
          _line('${_t('الرصيد الحالي', 'Current balance')}: $balance',
              bold: true),
          pw.SizedBox(height: 10),
          _table(
            [
              _t(tr('التاريخ', 'Date'), 'Date'),
              _t(tr('البيان', 'Details'), 'Details'),
              _t('الحركة', 'Movement'),
              _t(tr('الرصيد', 'Balance'), 'Balance')
            ],
            rows,
            flex: {0: 1.2, 1: 3.5, 2: 1.2, 3: 1.2},
          ),
        ],
      ),
    );
    return doc.save();
  }

  /// جدول عام لأي تقرير (ميزان مراجعة، قائمة دخل، أعمار ديون، تقارير).
  static Future<Uint8List> simplePdf({
    required String shopName,
    required String title,
    required String subtitle,
    required List<String> headers,
    required List<List<String>> rows,
  }) async {
    final doc = pw.Document();
    final theme = await _theme();
    doc.addPage(
      pw.MultiPage(
        pageTheme: pw.PageTheme(
          pageFormat: PdfPageFormat.a4,
          textDirection: _dir,
          theme: theme,
          margin: const pw.EdgeInsets.all(32),
        ),
        build: (ctx) => [
          _line(shopName, bold: true, size: 20),
          _line(title, bold: true, size: 15),
          if (subtitle.isNotEmpty) _line(subtitle),
          pw.SizedBox(height: 10),
          _table(headers, rows),
        ],
      ),
    );
    return doc.save();
  }

  /// معاينة وطباعة (ومن المعاينة يمكن الحفظ أو المشاركة).
  static Future<void> printPdf(Uint8List bytes, String name) async {
    await Printing.layoutPdf(onLayout: (format) async => bytes, name: name);
  }

  /// مشاركة (أندرويد) أو تنزيل (ويب).
  static Future<void> sharePdf(Uint8List bytes, String name,
      {String? subject, String? body}) async {
    await Printing.sharePdf(
        bytes: bytes, filename: name, subject: subject, body: body);
  }

  // ───────────────────────── Excel ─────────────────────────

  static xl.CellValue _toCell(dynamic v) {
    if (v is int) return xl.IntCellValue(v);
    if (v is num) return xl.DoubleCellValue(v.toDouble());
    return xl.TextCellValue(v?.toString() ?? '');
  }

  /// [sheets]: اسم الورقة ← صفوف (الصف الأول عناوين).
  static Future<void> saveExcel(
    String fileName,
    Map<String, List<List<dynamic>>> sheets,
  ) async {
    final ex = xl.Excel.createExcel();
    final defaultName = ex.getDefaultSheet();
    sheets.forEach((name, rows) {
      final sh = ex[name];
      for (final r in rows) {
        sh.appendRow(r.map(_toCell).toList());
      }
    });
    if (defaultName != null && !sheets.containsKey(defaultName)) {
      ex.delete(defaultName);
    }
    final bytes = ex.encode();
    if (bytes == null) throw Exception(tr('تعذر إنشاء ملف Excel', 'Could not create the Excel file'));
    await FileSaver.instance.saveFile(
      name: fileName,
      bytes: Uint8List.fromList(bytes),
      ext: 'xlsx',
      mimeType: MimeType.microsoftExcel,
    );
  }

  // ───────────────────────── نسخة احتياطية ─────────────────────────

  static Future<void> saveBackupFile(String fileName, String json) async {
    await FileSaver.instance.saveFile(
      name: fileName,
      bytes: Uint8List.fromList(utf8.encode(json)),
      ext: 'json',
      mimeType: MimeType.json,
    );
  }
}

// ═════════════════════════ القيود اليومية (قيد مزدوج) ═════════════════════════

class JournalPage extends StatefulWidget {
  final String shopName;
  final List<Map<String, dynamic>> accounts;
  final List<Map<String, dynamic>> journal;
  final void Function(String desc, List<Map<String, dynamic>> lines) onSave;

  const JournalPage({
    super.key,
    required this.shopName,
    required this.accounts,
    required this.journal,
    required this.onSave,
  });

  @override
  State<JournalPage> createState() => _JournalPageState();
}

class _JournalPageState extends State<JournalPage> {
  void _msg(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  void _newEntry() {
    final descCtrl = TextEditingController();
    final lines = <Map<String, dynamic>>[
      {
        'code': widget.accounts.first['code'].toString(),
        'side': 'مدين',
        'amountCtrl': TextEditingController(),
      },
      {
        'code': widget.accounts.first['code'].toString(),
        'side': 'دائن',
        'amountCtrl': TextEditingController(),
      },
    ];
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(tr('قيد يدوي', 'Manual entry')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                    controller: descCtrl,
                    decoration: InputDecoration(labelText: tr('البيان', 'Details'))),
                const SizedBox(height: 8),
                ...List.generate(lines.length, (i) {
                  final l = lines[i];
                  return Row(children: [
                    Expanded(
                      flex: 3,
                      child: DropdownButtonFormField<String>(
                        initialValue: l['code'].toString(),
                        isExpanded: true,
                        items: widget.accounts
                            .map((a) => DropdownMenuItem(
                                value: a['code'].toString(),
                                child: Text('${a['code']} - ${a['name']}',
                                    overflow: TextOverflow.ellipsis)))
                            .toList(),
                        onChanged: (v) => l['code'] = v,
                        decoration: InputDecoration(labelText: tr('الحساب', 'Account')),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      flex: 2,
                      child: DropdownButtonFormField<String>(
                        initialValue: l['side'].toString(),
                        items: [
                          DropdownMenuItem(value: 'مدين', child: Text(tr('مدين', 'Debit'))),
                          DropdownMenuItem(value: 'دائن', child: Text(tr('دائن', 'Credit'))),
                        ],
                        onChanged: (v) => setD(() => l['side'] = v),
                        decoration: InputDecoration(labelText: tr('الجانب', 'Side')),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: l['amountCtrl'] as TextEditingController,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: InputDecoration(labelText: tr('المبلغ', 'Amount')),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.remove_circle, color: Colors.red),
                      onPressed: lines.length > 2
                          ? () => setD(() => lines.removeAt(i))
                          : null,
                    ),
                  ]);
                }),
                TextButton.icon(
                  onPressed: () => setD(() => lines.add({
                        'code': widget.accounts.first['code'].toString(),
                        'side': 'مدين',
                        'amountCtrl': TextEditingController(),
                      })),
                  icon: const Icon(Icons.add),
                  label: Text(tr('إضافة سطر', 'Add line')),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('إلغاء', 'Cancel'))),
            ElevatedButton(
              onPressed: () {
                final out = <Map<String, dynamic>>[];
                for (final l in lines) {
                  final amt =
                      _parse((l['amountCtrl'] as TextEditingController).text);
                  if (amt <= 0) continue;
                  out.add({
                    'code': l['code'],
                    'debit': l['side'] == 'مدين' ? amt : 0.0,
                    'credit': l['side'] == 'دائن' ? amt : 0.0,
                  });
                }
                final d = out.fold(0.0, (s, l) => s + _n(l['debit']));
                final c = out.fold(0.0, (s, l) => s + _n(l['credit']));
                if (out.length < 2 || (d - c).abs() > 0.005) {
                  _msg(tr('القيد غير متوازن: مجموع المدين يجب أن يساوي الدائن', 'The entry is unbalanced: total debit must equal total credit'));
                  return;
                }
                widget.onSave(descCtrl.text.trim(), out);
                Navigator.pop(ctx);
                setState(() {});
              },
              child: Text(tr('ترحيل القيد', 'Post entry')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('القيود اليومية (قيد مزدوج)', 'Daily journal (double entry)')),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: tr('ميزان المراجعة', 'Trial balance'),
            icon: const Icon(Icons.balance),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => TrialBalancePage(
                  shopName: widget.shopName,
                  accounts: widget.accounts,
                  journal: widget.journal,
                ),
              ),
            ),
          ),
        ],
      ),
      body: widget.journal.isEmpty
          ? Center(child: Text(tr('لا توجد قيود بعد', 'No entries yet')))
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: widget.journal.length,
              itemBuilder: (c, i) {
                final e = widget.journal[i];
                final lines = (e['lines'] as List);
                return Card(
                  child: ExpansionTile(
                    leading: const Icon(Icons.book),
                    title: Text(e['desc'].toString()),
                    subtitle: Text('${e['date']} | ${lines.length} سطور'),
                    children: lines.map((l) {
                      final code = l['code'].toString();
                      final ai =
                          widget.accounts.indexWhere((a) => a['code'] == code);
                      final name =
                          ai == -1 ? code : widget.accounts[ai]['name'];
                      final d = _n(l['debit']);
                      final cr = _n(l['credit']);
                      return ListTile(
                        dense: true,
                        title: Text('$code - $name'),
                        trailing: Text(
                          d > 0
                              ? 'مدين ${d.toStringAsFixed(2)}'
                              : 'دائن ${cr.toStringAsFixed(2)}',
                          style: TextStyle(
                            color: d > 0
                                ? Colors.green.shade800
                                : Colors.red.shade800,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                );
              },
            ),
      floatingActionButton: FloatingActionButton(
        onPressed: _newEntry,
        child: const Icon(Icons.add),
      ),
    );
  }
}

// ═════════════════════════ ميزان المراجعة ═════════════════════════

class TrialBalancePage extends StatelessWidget {
  final String shopName;
  final List<Map<String, dynamic>> accounts;
  final List<Map<String, dynamic>> journal;

  const TrialBalancePage({
    super.key,
    required this.shopName,
    required this.accounts,
    required this.journal,
  });

  @override
  Widget build(BuildContext context) {
    final map = <String, List<double>>{};
    var td = 0.0, tc = 0.0;
    for (final e in journal) {
      for (final l in (e['lines'] as List)) {
        final c = l['code'].toString();
        map.putIfAbsent(c, () => [0, 0]);
        map[c]![0] += _n(l['debit']);
        map[c]![1] += _n(l['credit']);
      }
    }
    map.forEach((_, v) {
      td += v[0];
      tc += v[1];
    });
    final rows = map.entries.map((e) {
      final ai = accounts.indexWhere((a) => a['code'] == e.key);
      final name = ai == -1 ? e.key : '${e.key} - ${accounts[ai]['name']}';
      return [
        name,
        e.value[0].toStringAsFixed(2),
        e.value[1].toStringAsFixed(2),
        (e.value[0] - e.value[1]).toStringAsFixed(2),
      ];
    }).toList()
      ..sort((a, b) => a[0].compareTo(b[0]));
    final balanced = (td - tc).abs() < 0.005;

    return Scaffold(
      appBar: AppBar(
        title: Text(tr('ميزان المراجعة', 'Trial balance')),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.picture_as_pdf),
            onPressed: () async {
              final all = [
                ...rows,
                [tr('الإجمالي', 'Total'), td.toStringAsFixed(2), tc.toStringAsFixed(2), '']
              ];
              final bytes = await ExportService.simplePdf(
                shopName: shopName,
                title: tr('ميزان المراجعة', 'Trial balance'),
                subtitle: balanced ? tr('متوازن', 'Balanced') : tr('غير متوازن', 'Unbalanced'),
                headers: [tr('الحساب', 'Account'), tr('مدين', 'Debit'), tr('دائن', 'Credit'), tr('فرق', 'Difference')],
                rows: all,
              );
              await ExportService.sharePdf(bytes, 'trial-balance.pdf');
            },
          ),
        ],
      ),
      body: Column(children: [
        Card(
          margin: const EdgeInsets.all(16),
          color: balanced ? Colors.green.shade700 : Colors.red.shade700,
          child: ListTile(
            title: Text(tr('إجمالي المدين / إجمالي الدائن', 'Total debit / Total credit'),
                style: TextStyle(color: Colors.white70)),
            trailing: Text(
                '${td.toStringAsFixed(2)} / ${tc.toStringAsFixed(2)}',
                style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        ),
        Expanded(
          child: rows.isEmpty
              ? Center(child: Text(tr('لا توجد قيود لعرض الميزان', 'No entries to show the balance')))
              : SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Table(
                    border: TableBorder.all(color: Colors.grey.shade400),
                    columnWidths: const {
                      0: FlexColumnWidth(3),
                      3: FlexColumnWidth(1),
                    },
                    children: [
                      TableRow(children: [
                        Padding(
                            padding: EdgeInsets.all(6),
                            child: Text(tr('الحساب', 'Account'),
                                style: TextStyle(fontWeight: FontWeight.bold))),
                        Padding(
                            padding: EdgeInsets.all(6),
                            child: Text(tr('مدين', 'Debit'),
                                style: TextStyle(fontWeight: FontWeight.bold))),
                        Padding(
                            padding: EdgeInsets.all(6),
                            child: Text(tr('دائن', 'Credit'),
                                style: TextStyle(fontWeight: FontWeight.bold))),
                        Padding(
                            padding: EdgeInsets.all(6),
                            child: Text(tr('فرق', 'Difference'),
                                style: TextStyle(fontWeight: FontWeight.bold))),
                      ]),
                      ...rows.map((r) => TableRow(
                          children: r
                              .map((c) => Padding(
                                  padding: const EdgeInsets.all(6),
                                  child: Text(c)))
                              .toList())),
                    ],
                  ),
                ),
        ),
      ]),
    );
  }
}

// ═════════════════════════ قائمة الدخل ═════════════════════════

class IncomeStatementPage extends StatefulWidget {
  final String shopName;
  final List<Map<String, dynamic>> invoices;
  final List<Map<String, dynamic>> accounts;
  final List<Map<String, dynamic>> journal;

  const IncomeStatementPage({
    super.key,
    required this.shopName,
    required this.invoices,
    required this.accounts,
    required this.journal,
  });

  @override
  State<IncomeStatementPage> createState() => _IncomeStatementPageState();
}

class _IncomeStatementPageState extends State<IncomeStatementPage> {
  late final TextEditingController _fromCtrl;
  late final TextEditingController _toCtrl;
  String _kind = 'month';
  String _cFrom = _today();
  String _cTo = _today();

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _fromCtrl = TextEditingController(
        text: DateTime(now.year, now.month, 1).toString().split(' ').first);
    _toCtrl = TextEditingController(text: _today());
  }

  @override
  void dispose() {
    _fromCtrl.dispose();
    _toCtrl.dispose();
    super.dispose();
  }

  bool _inRange(String? d) =>
      d != null &&
      d.compareTo(_fromCtrl.text) >= 0 &&
      d.compareTo(_toCtrl.text) <= 0;

  Widget _line(String label, double v, {bool bold = false, Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: TextStyle(
                  fontWeight: bold ? FontWeight.bold : FontWeight.normal)),
          Text(v.toStringAsFixed(2),
              style: TextStyle(
                  fontWeight: bold ? FontWeight.bold : FontWeight.normal,
                  color: color)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // المبيعات والمرتجعات (بدون الضريبة) من الفواتير
    double sales = 0, salesRet = 0, pur = 0, purRet = 0;
    for (final inv in widget.invoices) {
      if (!_inRange(inv['date']?.toString())) continue;
      final net = _n(inv['total']) - _n(inv['tax']);
      switch (inv['type']) {
        case 'SALE':
          sales += net;
          break;
        case 'SALE_RETURN':
          salesRet += net;
          break;
        case 'PURCHASE':
          pur += net;
          break;
        case 'PURCHASE_RETURN':
          purRet += net;
          break;
      }
    }
    final netSales = sales - salesRet;

    // باقي البنود من دفتر القيود ضمن الفترة
    final typeOf = {
      for (final a in widget.accounts) a['code'].toString(): a['type'].toString()
    };
    final nameOf = {
      for (final a in widget.accounts) a['code'].toString(): a['name'].toString()
    };
    double revenueAll = 0, cogs = 0;
    final expenses = <String, double>{};
    final otherRevenue = <String, double>{};
    for (final e in widget.journal) {
      if (!_inRange(e['date']?.toString())) continue;
      for (final l in (e['lines'] as List)) {
        final c = l['code'].toString();
        final d = _n(l['debit']);
        final cr = _n(l['credit']);
        final t = typeOf[c] ?? '';
        if (t == 'إيرادات') {
          revenueAll += cr - d;
          if (c != kSales) otherRevenue[c] = (otherRevenue[c] ?? 0) + cr - d;
        } else if (t == 'مصروفات') {
          if (c == kCogs) {
            cogs += d - cr;
          } else {
            expenses[c] = (expenses[c] ?? 0) + d - cr;
          }
        }
      }
    }
    // فروقات المبيعات (مثلاً سندات على حساب المبيعات) تظهر كإيراد آخر
    final salesAccountNet = revenueAll -
        otherRevenue.values.fold(0.0, (a, b) => a + b);
    final salesDiff = salesAccountNet - netSales;
    final gross = netSales + salesDiff - cogs;
    final totalExp = expenses.values.fold(0.0, (a, b) => a + b);
    final totalOther = otherRevenue.values.fold(0.0, (a, b) => a + b);
    final net = gross + totalOther - totalExp;

    final rows = <List<String>>[
      [tr('المبيعات (بدون الضريبة)', 'Sales (excluding tax)'), sales.toStringAsFixed(2)],
      [tr('(-) مرتجعات المبيعات', '(-) Sales returns'), salesRet.toStringAsFixed(2)],
      [tr('صافي المبيعات', 'Net sales'), (netSales + salesDiff).toStringAsFixed(2)],
      [tr('(-) تكلفة البضاعة المباعة', '(-) Cost of goods sold'), cogs.toStringAsFixed(2)],
      [tr('مجمل الربح', 'Gross profit'), gross.toStringAsFixed(2)],
      for (final e in otherRevenue.entries)
        ['(+) ${nameOf[e.key] ?? e.key}', e.value.toStringAsFixed(2)],
      for (final e in expenses.entries)
        ['(-) ${nameOf[e.key] ?? e.key}', e.value.toStringAsFixed(2)],
      [tr('صافي الربح / الخسارة', 'Net profit / loss'), net.toStringAsFixed(2)],
    ];

    return Scaffold(
      appBar: AppBar(
        title: Text(tr('قائمة الدخل (الأرباح والخسائر)', 'Income statement (profit and loss)')),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.picture_as_pdf),
            onPressed: () async {
              final bytes = await ExportService.simplePdf(
                shopName: widget.shopName,
                title: tr('قائمة الدخل', 'Income statement'),
                subtitle: _kind == 'all'
                    ? tr('كل الفترات', 'All periods')
                    : '${_fromCtrl.text} ← ${_toCtrl.text}',
                headers: [tr('البيان', 'Details'), tr('القيمة', 'Value')],
                rows: rows,
              );
              await ExportService.sharePdf(bytes, 'income-statement.pdf');
            },
          ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
        PeriodBar(
          kind: _kind,
          from: _cFrom,
          to: _cTo,
          onChanged: (k, f, t) {
            final r = periodRange(k, f, t);
            setState(() {
              _kind = k;
              _cFrom = f;
              _cTo = t;
              _fromCtrl.text = r.$1;
              _toCtrl.text = r.$2;
            });
          },
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: _incomeTable(
            [
              (tr('المبيعات (بدون الضريبة)', 'Sales (excluding tax)'), sales, 0.0),
              if (salesDiff > 0.005) (tr('تسويات على حساب المبيعات', 'Adjustments on sales account'), salesDiff, 0.0),
              for (final e in otherRevenue.entries)
                (nameOf[e.key] ?? e.key, e.value, 0.0),
              (tr('مرتجعات المبيعات', 'Sales returns'), 0.0, salesRet),
              if (salesDiff < -0.005)
                (tr('تسويات على حساب المبيعات', 'Adjustments on sales account'), 0.0, -salesDiff),
              ('تكلفة البضاعة المباعة', 0.0, cogs),
              for (final e in expenses.entries)
                (nameOf[e.key] ?? e.key, 0.0, e.value),
            ],
            net,
            1 + (salesDiff > 0.005 ? 1 : 0) + otherRevenue.length,
          ),
        ),
        Card(
            margin: const EdgeInsets.symmetric(horizontal: 12),
            child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(children: [
                  Text(tr('مرجع: المشتريات خلال الفترة (بدون الضريبة)', 'Reference: purchases during the period (excluding tax)'),
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  _line(tr('المشتريات', 'Purchases'), pur),
                  _line(tr('(-) مرتجعات المشتريات', '(-) Purchase returns'), purRet),
                  _line(tr('صافي المشتريات', 'Net purchases'), pur - purRet, bold: true),
                ]))),
      ]),
    );
  }

  /// جدول: الحساب | إيرادات | خصوم
  Widget _incomeTable(
      List<(String, double, double)> rows, double net, int revCount) {
    final totRev = rows.fold(0.0, (a, r) => a + r.$2);
    final totDeb = rows.fold(0.0, (a, r) => a + r.$3);
    const line = BorderSide(color: Color(0xFFE3E6EC), width: 1.2);
    final red = Colors.red.shade800;
    Widget cell(String t,
        {int flex = 1,
        Color? bg,
        Color? color,
        double size = 16,
        Alignment al = Alignment.center}) {
      return Expanded(
        flex: flex,
        child: Container(
          alignment: al,
          padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 14),
          decoration: BoxDecoration(color: bg, border: const Border(bottom: line)),
          child: Text(t,
              style: TextStyle(color: color, fontSize: size)),
        ),
      );
    }

    String v(double x) => x.abs() < 0.005 ? '' : _money(x);
    const head = Color(0xFFE3F0FF);
    const total = Color(0xFFFFF1DC);
    final cs = Alignment.centerRight;
    return Column(children: [
      Row(children: [
        cell(tr('الحساب', 'Account'), flex: 2, bg: head, color: const Color(0xFF0D5FB8), al: cs),
        cell('إيرادات', bg: head, color: const Color(0xFF0D5FB8)),
        cell('خصوم', bg: head, color: const Color(0xFF0D5FB8)),
      ]),
      for (var i = 0; i < rows.length; i++)
        Container(
          color: Colors.white,
          child: Row(children: [
            cell(rows[i].$1,
                flex: 2, color: i < revCount ? kBlue : red, al: cs),
            cell(i < revCount ? _money(rows[i].$2) : '',
                color: kBlue, size: 15),
            cell(i < revCount ? '' : _money(rows[i].$3),
                color: red, size: 15),
          ]),
        ),
      Row(children: [
        cell(tr('المجموع', 'Subtotal'), flex: 2, bg: total, al: cs),
        cell(_money(totRev), bg: total, color: kBlue, size: 15),
        cell(_money(totDeb), bg: total, color: red, size: 15),
      ]),
      Container(
        color: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
        child: Row(children: [
          Text(tr('صافي الأرباح', 'Net profit'),
              style: TextStyle(
                  color: Colors.green.shade800,
                  fontSize: 18,
                  fontWeight: FontWeight.w500)),
          const Spacer(),
          Text(_money(net),
              style: TextStyle(
                  fontSize: 22,
                  color: net >= 0 ? Colors.green.shade800 : red)),
        ]),
      ),
    ]);
  }
}

// ═════════════════════════ تعديل الأسعار ═════════════════════════

class PriceEditPage extends StatefulWidget {
  final bool sell;
  final List<Map<String, dynamic>> items;

  const PriceEditPage({super.key, required this.sell, required this.items});

  @override
  State<PriceEditPage> createState() => _PriceEditPageState();
}

class _PriceEditPageState extends State<PriceEditPage> {
  final _q = TextEditingController();
  final Map<int, TextEditingController> _main = {};
  final Map<int, TextEditingController> _whole = {};

  @override
  void initState() {
    super.initState();
    for (final it in widget.items) {
      final id = (it['id'] as num).toInt();
      final v = widget.sell ? _n(it['price']) : _n(it['cost']);
      _main[id] = TextEditingController(text: v == 0 ? '' : _fmt(v));
      _whole[id] = TextEditingController(
          text: _n(it['wholesale']) == 0 ? '' : _fmt(_n(it['wholesale'])));
    }
  }

  @override
  void dispose() {
    _q.dispose();
    for (final c in _main.values) {
      c.dispose();
    }
    for (final c in _whole.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    for (final it in widget.items) {
      final id = (it['id'] as num).toInt();
      final v = _parse(_main[id]!.text);
      if (widget.sell) {
        it['price'] = v;
        it['wholesale'] = _parse(_whole[id]!.text);
      } else {
        it['cost'] = v;
      }
    }
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final t = _q.text.trim().toLowerCase();
    final list = widget.items
        .where((it) =>
            t.isEmpty ||
            it['name'].toString().toLowerCase().contains(t) ||
            (it['barcode'] ?? '').toString().toLowerCase().contains(t))
        .toList();
    return FormShell(
      title: widget.sell ? tr('تعديل أسعار البيع', 'Edit sale prices') : tr('تعديل أسعار الشراء', 'Edit purchase prices'),
      onSave: _save,
      children: [
        TextField(
          controller: _q,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: tr('ابحث عن مادة', 'Search for an item'),
            prefixIcon: Icon(Icons.search),
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        const SizedBox(height: 10),
        for (final it in list)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: const Color(0xFFFFFBEA),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: kBlue.withValues(alpha: 0.5)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(it['name'].toString(),
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 15)),
                const SizedBox(height: 6),
                Row(children: [
                  Expanded(
                    child: TextField(
                      controller: _main[(it['id'] as num).toInt()],
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      decoration: InputDecoration(
                        labelText: widget.sell ? tr('سعر المفرق', 'Retail price') : tr('سعر الشراء', 'Purchase price'),
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  if (widget.sell) const SizedBox(width: 8),
                  if (widget.sell)
                    Expanded(
                      child: TextField(
                        controller: _whole[(it['id'] as num).toInt()],
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: InputDecoration(
                          labelText: tr('سعر الجملة', 'Wholesale price'),
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                ]),
              ],
            ),
          ),
      ],
    );
  }
}

// ═════════════════════════ حركة مادة ═════════════════════════

class ItemMovementPage extends StatefulWidget {
  final List<Map<String, dynamic>> items;
  final List<Map<String, dynamic>> invoices;
  final List<Map<String, dynamic>> moves;
  final List<Map<String, dynamic>> accounts;
  final Map<int, double> stock;
  final Map<String, dynamic>? initial;

  const ItemMovementPage({
    super.key,
    this.initial,
    required this.items,
    required this.invoices,
    required this.moves,
    required this.accounts,
    required this.stock,
  });

  @override
  State<ItemMovementPage> createState() => _ItemMovementPageState();
}

class _ItemMovementPageState extends State<ItemMovementPage> {
  late Map<String, dynamic> _item;
  String _kind = 'all';
  String _from = _today();
  String _to = _today();

  @override
  void initState() {
    super.initState();
    _item = widget.initial ?? widget.items.first;
  }

  Future<void> _pick() async {
    final it = await pickFromList(
      context,
      title: tr('اختيار المادة', 'Select item'),
      list: widget.items,
      titleOf: (i) => i['name'].toString(),
      subtitleOf: (i) => (i['barcode'] ?? '').toString(),
    );
    if (it != null) setState(() => _item = it);
  }

  @override
  Widget build(BuildContext context) {
    final id = (_item['id'] as num).toInt();
    final nameOf = {
      for (final a in widget.accounts) a['code'].toString(): a['name'].toString()
    };
    final rows = <(String, String, String, double)>[];
    for (final inv in widget.invoices) {
      final d = inv['date'].toString();
      if (!periodHas(_kind, _from, _to, d)) continue;
      final t = inv['type'].toString();
      final sign = (t == 'PURCHASE' || t == 'SALE_RETURN') ? 1.0 : -1.0;
      for (final l in (inv['lines'] as List)) {
        if ((l['itemId'] as num).toInt() != id) continue;
        rows.add((
          d,
          nameOf[inv['accountCode'].toString()] ?? '',
          invTypeLabel(t),
          _n(l['qty']) * sign,
        ));
      }
    }
    for (final m in widget.moves) {
      if (m['type'] != 'COUNT') continue;
      final d = m['date'].toString();
      if (!periodHas(_kind, _from, _to, d)) continue;
      for (final l in (m['lines'] as List)) {
        if ((l['itemId'] as num).toInt() != id) continue;
        rows.add((d, tr('جرد', 'Count'), 'تسوية جرد', _n(l['diff'])));
      }
    }
    rows.sort((a, b) => a.$1.compareTo(b.$1));
    final inQ = rows.where((r) => r.$4 > 0).fold(0.0, (a, r) => a + r.$4);
    final outQ = rows.where((r) => r.$4 < 0).fold(0.0, (a, r) => a - r.$4);

    Widget head(String t, {int flex = 1}) => Expanded(
          flex: flex,
          child: Container(
            color: kBlue,
            padding: const EdgeInsets.symmetric(vertical: 8),
            alignment: Alignment.center,
            child: Text(t,
                style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        );
    Widget cell(String t, {int flex = 1, Color? color}) => Expanded(
          flex: flex,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
            child: Text(t,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: color)),
          ),
        );

    return Scaffold(
      appBar: AppBar(
        title: Text('حركة المادة / ${_item['name']}'),
        actions: [
          IconButton(icon: const Icon(Icons.search), onPressed: _pick),
        ],
      ),
      body: Column(children: [
        PeriodBar(
          kind: _kind,
          from: _from,
          to: _to,
          onChanged: (k, f, t) => setState(() {
            _kind = k;
            _from = f;
            _to = t;
          }),
        ),
        const SizedBox(height: 6),
        Row(children: [
          head(tr('التاريخ', 'Date'), flex: 2),
          head(tr('الحساب', 'Account'), flex: 3),
          head(tr('نوع الحركة', 'Movement type'), flex: 3),
          head(tr('الكمية', 'Quantity'), flex: 2),
        ]),
        Expanded(
          child: rows.isEmpty
              ? Center(child: Text(tr('لا توجد حركات في هذه الفترة', 'No movements in this period')))
              : ListView.separated(
                  itemCount: rows.length,
                  separatorBuilder: (_, __) =>
                      const Divider(height: 1, color: Color(0xFFDDDDDD)),
                  itemBuilder: (c, i) => Row(children: [
                    cell(rows[i].$1, flex: 2),
                    cell(rows[i].$2, flex: 3),
                    cell(rows[i].$3, flex: 3),
                    cell('${rows[i].$4 > 0 ? '+' : ''}${_fmt(rows[i].$4)}',
                        flex: 2,
                        color: rows[i].$4 >= 0
                            ? Colors.green.shade800
                            : Colors.red.shade800),
                  ]),
                ),
        ),
        Container(
          color: kBlue,
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: SafeArea(
            top: false,
            child: Row(children: [
              for (final e in [
                (tr('إجمالي الوارد', 'Total inbound'), '+${_fmt(inQ)}'),
                (tr('إجمالي الصادر', 'Total outbound'), '-${_fmt(outQ)}'),
                ('الرصيد الحالي', _fmt(widget.stock[id] ?? 0)),
              ])
                Expanded(
                  child: Column(children: [
                    Text(e.$2,
                        style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 16)),
                    Text(e.$1,
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 12)),
                  ]),
                ),
            ]),
          ),
        ),
      ]),
    );
  }
}

// ═════════════════════════ إجمالي حركة المواد ═════════════════════════

class ItemsTotalsPage extends StatefulWidget {
  final List<Map<String, dynamic>> items;
  final List<Map<String, dynamic>> invoices;
  final Map<int, double> stock;

  const ItemsTotalsPage({
    super.key,
    required this.items,
    required this.invoices,
    required this.stock,
  });

  @override
  State<ItemsTotalsPage> createState() => _ItemsTotalsPageState();
}

class _ItemsTotalsPageState extends State<ItemsTotalsPage> {
  String _kind = 'month';
  String _from = _today();
  String _to = _today();

  @override
  Widget build(BuildContext context) {
    final inQ = <int, double>{};
    final outQ = <int, double>{};
    for (final inv in widget.invoices) {
      if (!periodHas(_kind, _from, _to, inv['date'].toString())) continue;
      final t = inv['type'].toString();
      final isIn = t == 'PURCHASE' || t == 'SALE_RETURN';
      for (final l in (inv['lines'] as List)) {
        final id = (l['itemId'] as num).toInt();
        final q = _n(l['qty']);
        if (isIn) {
          inQ[id] = (inQ[id] ?? 0) + q;
        } else {
          outQ[id] = (outQ[id] ?? 0) + q;
        }
      }
    }
    Widget head(String t, {int flex = 1}) => Expanded(
          flex: flex,
          child: Container(
            color: kBlue,
            padding: const EdgeInsets.symmetric(vertical: 8),
            alignment: Alignment.center,
            child: Text(t,
                style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        );
    Widget cell(String t, {int flex = 1, Color? color, bool bold = false}) =>
        Expanded(
          flex: flex,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
            child: Text(t,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 13,
                    color: color,
                    fontWeight: bold ? FontWeight.bold : FontWeight.normal)),
          ),
        );
    return Scaffold(
      appBar: AppBar(title: Text(tr('إجمالي حركة المواد', 'Items movement totals'))),
      body: Column(children: [
        PeriodBar(
          kind: _kind,
          from: _from,
          to: _to,
          onChanged: (k, f, t) => setState(() {
            _kind = k;
            _from = f;
            _to = t;
          }),
        ),
        const SizedBox(height: 6),
        Row(children: [
          head(tr('المادة', 'Item'), flex: 4),
          head(tr('وارد', 'Inbound'), flex: 2),
          head(tr('صادر', 'Outbound'), flex: 2),
          head(tr('الرصيد', 'Balance'), flex: 2),
        ]),
        Expanded(
          child: ListView.separated(
            itemCount: widget.items.length,
            separatorBuilder: (_, __) =>
                const Divider(height: 1, color: Color(0xFFDDDDDD)),
            itemBuilder: (c, i) {
              final it = widget.items[i];
              final id = (it['id'] as num).toInt();
              return Row(children: [
                cell(it['name'].toString(), flex: 4, bold: true),
                cell(_fmt(inQ[id] ?? 0), flex: 2, color: Colors.green.shade800),
                cell(_fmt(outQ[id] ?? 0), flex: 2, color: Colors.red.shade800),
                cell(_fmt(widget.stock[id] ?? 0), flex: 2),
              ]);
            },
          ),
        ),
      ]),
    );
  }
}

// ═════════════════════════ اختيار الشركة / الحساب ═════════════════════════

class CompanyChooserPage extends StatefulWidget {
  final List<Map<String, dynamic>> companies;
  final String currentId;
  final bool canCancel;
  final Future<void> Function(String name) onAdd;
  final Future<void> Function(String id, String name) onRename;
  final Future<bool> Function(String id) onDelete;

  const CompanyChooserPage({
    super.key,
    required this.companies,
    required this.currentId,
    required this.canCancel,
    required this.onAdd,
    required this.onRename,
    required this.onDelete,
  });

  @override
  State<CompanyChooserPage> createState() => _CompanyChooserPageState();
}

class _CompanyChooserPageState extends State<CompanyChooserPage> {
  Future<String?> _askName(String title, String initial, String button) {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: double.infinity,
              color: kBlue,
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.bold)),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                controller: c,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: tr('اسم الحساب', 'Account name'),
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: kBlue,
                    padding: const EdgeInsets.symmetric(horizontal: 36)),
                onPressed: () => Navigator.pop(ctx, c.text.trim()),
                child: Text(button),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _options(Map<String, dynamic> co) {
    final id = co['id'].toString();
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.edit, color: kBlue),
            title: Text(tr('إعادة تسمية', 'Rename')),
            onTap: () async {
              Navigator.pop(ctx);
              final n = await _askName(tr('إعادة تسمية الحساب', 'Rename account'),
                  co['name'].toString(), tr('حفظ', 'Save'));
              if (n == null || n.isEmpty) return;
              await widget.onRename(id, n);
              if (mounted) setState(() {});
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete, color: Colors.red),
            title: Text(tr('حذف الحساب وكل بياناته', 'Delete account and all its data')),
            onTap: () async {
              Navigator.pop(ctx);
              final yes = await showDialog<bool>(
                context: context,
                builder: (c2) => AlertDialog(
                  title: Text(tr('حذف الحساب', 'Delete account')),
                  content: Text(
                      'سيتم حذف «${co['name']}» وكل فواتيره وأصنافه نهائياً. متأكد؟'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c2, false),
                        child: Text(tr('إلغاء', 'Cancel'))),
                    ElevatedButton(
                        onPressed: () => Navigator.pop(c2, true),
                        child: Text(tr('حذف', 'Delete'))),
                  ],
                ),
              );
              if (yes != true) return;
              await widget.onDelete(id);
              if (mounted) setState(() {});
            },
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: widget.canCancel,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr('الشركات والحسابات', 'Companies and accounts')),
          automaticallyImplyLeading: widget.canCancel,
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 90),
          children: [
            for (final co in widget.companies)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                      color: kBlue,
                      width: co['id'].toString() == widget.currentId ? 2 : 1),
                ),
                child: InkWell(
                  onTap: () => Navigator.pop(context, co['id'].toString()),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 12),
                    child: Row(children: [
                      Expanded(
                        child: Text(co['name'].toString(),
                            style: const TextStyle(
                                fontSize: 17, fontWeight: FontWeight.w600)),
                      ),
                      if (co['id'].toString() == widget.currentId)
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 6),
                          child: Icon(Icons.check_circle, color: Colors.green),
                        ),
                      IconButton(
                        icon: const Icon(Icons.settings, color: kBlue),
                        onPressed: () => _options(co),
                      ),
                    ]),
                  ),
                ),
              ),
          ],
        ),
        floatingActionButton: FloatingActionButton(
          onPressed: () async {
            final n = await _askName(tr('إضافة حساب جديد', 'Add new account'), '', tr('حفظ', 'Save'));
            if (n == null || n.isEmpty) return;
            await widget.onAdd(n);
            if (mounted) setState(() {});
          },
          child: const Icon(Icons.add),
        ),
      ),
    );
  }
}

// ═════════════════════════ ملخص الحركة ═════════════════════════

class MovementSummaryPage extends StatefulWidget {
  final String shopName;
  final List<Map<String, dynamic>> invoices;
  final List<Map<String, dynamic>> transactions;
  final List<Map<String, dynamic>> journal;
  final List<Map<String, dynamic>> accounts;
  final double stockValue;

  const MovementSummaryPage({
    super.key,
    required this.shopName,
    required this.invoices,
    required this.transactions,
    required this.journal,
    required this.accounts,
    required this.stockValue,
  });

  @override
  State<MovementSummaryPage> createState() => _MovementSummaryPageState();
}

class _MovementSummaryPageState extends State<MovementSummaryPage> {
  String _kind = 'all';
  String _from = _today();
  String _to = _today();

  Widget _cell(String label, double v, Color c) {
    return Expanded(
      child: Container(
        height: 128,
        alignment: Alignment.center,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(label, style: TextStyle(color: c, fontSize: 16)),
          const SizedBox(height: 12),
          Text(_money(v),
              style: TextStyle(
                  color: c, fontSize: 28, fontWeight: FontWeight.w500)),
        ]),
      ),
    );
  }

  Widget _vdiv() =>
      Container(width: 1.2, height: 128, color: const Color(0xFFE3E6EC));

  Widget _net(String label, double v) => Container(
        decoration: const BoxDecoration(
          color: Color(0xFFE8F5E9),
          border: Border(top: BorderSide(color: Color(0xFFE3E6EC), width: 1.2)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
        child: Row(children: [
          Text(label,
              style: TextStyle(
                  color: Colors.green.shade800,
                  fontSize: 18,
                  fontWeight: FontWeight.w500)),
          const Spacer(),
          Text(_money(v),
              style: TextStyle(color: Colors.green.shade800, fontSize: 20)),
        ]),
      );

  Widget _box(List<Widget> rows) => Container(
        margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: const Color(0xFFE3E6EC), width: 1.4),
        ),
        child: Column(children: rows),
      );

  @override
  Widget build(BuildContext context) {
    bool inP(dynamic d) => periodHas(_kind, _from, _to, d.toString());
    double sales = 0, salesRet = 0, pur = 0, purRet = 0;
    double receipts = 0, payments = 0;
    for (final inv in widget.invoices) {
      if (!inP(inv['date'])) continue;
      final total = _n(inv['total']);
      final paid = _n(inv['paid']);
      switch (inv['type']) {
        case 'SALE':
          sales += total;
          receipts += paid;
          break;
        case 'SALE_RETURN':
          salesRet += total;
          payments += paid;
          break;
        case 'PURCHASE':
          pur += total;
          payments += paid;
          break;
        case 'PURCHASE_RETURN':
          purRet += total;
          receipts += paid;
          break;
      }
    }
    for (final t in widget.transactions) {
      if (!inP(t['date'])) continue;
      final amt = _n(t['amount']);
      if (amt >= 0) {
        receipts += amt;
      } else {
        payments += -amt;
      }
    }
    final typeOf = {
      for (final a in widget.accounts) a['code'].toString(): a['type'].toString()
    };
    var expenses = 0.0;
    for (final e in widget.journal) {
      if (!inP(e['date'])) continue;
      for (final l in (e['lines'] as List)) {
        final c = l['code'].toString();
        if (typeOf[c] == 'مصروفات' && c != kCogs && c != kCashDiff) {
          expenses += _n(l['debit']) - _n(l['credit']);
        }
      }
    }
    final red = Colors.red.shade800;
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('ملخص الحركة', 'Movement summary')),
        actions: [
          IconButton(
            icon: const Icon(Icons.picture_as_pdf),
            onPressed: () async {
              final bytes = await ExportService.simplePdf(
                shopName: widget.shopName,
                title: tr('ملخص الحركة', 'Movement summary'),
                subtitle: _kind == 'all'
                    ? tr('كل الفترات', 'All periods')
                    : '${periodRange(_kind, _from, _to).$1} ← ${periodRange(_kind, _from, _to).$2}',
                headers: [tr('البيان', 'Details'), tr('القيمة', 'Value')],
                rows: [
                  ['المبيعات', _money(sales)],
                  [tr('مرتجع المبيعات', 'Sales return'), _money(salesRet)],
                  [tr('صافي المبيعات', 'Net sales'), _money(sales - salesRet)],
                  [tr('المشتريات', 'Purchases'), _money(pur)],
                  [tr('مرتجع المشتريات', 'Purchase return'), _money(purRet)],
                  [tr('صافي المشتريات', 'Net purchases'), _money(pur - purRet)],
                  [tr('المقبوضات', 'Receipts'), _money(receipts)],
                  [tr('المدفوعات', 'Payments'), _money(payments)],
                  [tr('صافي النقدية', 'Net cash'), _money(receipts - payments)],
                  [tr('قيمة البضاعة المتوفرة', 'Value of available goods'), _money(widget.stockValue)],
                  ['المصاريف', _money(expenses)],
                ],
              );
              await ExportService.sharePdf(bytes, 'movement-summary.pdf');
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          PeriodBar(
            kind: _kind,
            from: _from,
            to: _to,
            onChanged: (k, f, t) => setState(() {
              _kind = k;
              _from = f;
              _to = t;
            }),
          ),
          _box([
            Row(children: [
              _cell('المبيعات', sales, kBlue),
              _vdiv(),
              _cell(tr('مرتجع المبيعات', 'Sales return'), salesRet, red),
            ]),
            _net(tr('صافي المبيعات', 'Net sales'), sales - salesRet),
          ]),
          _box([
            Row(children: [
              _cell(tr('المشتريات', 'Purchases'), pur, kBlue),
              _vdiv(),
              _cell(tr('مرتجع المشتريات', 'Purchase return'), purRet, red),
            ]),
            _net(tr('صافي المشتريات', 'Net purchases'), pur - purRet),
          ]),
          _box([
            Row(children: [
              _cell(tr('المدفوعات', 'Payments'), payments, kBlue),
              _vdiv(),
              _cell(tr('المقبوضات', 'Receipts'), receipts, red),
            ]),
            _net(tr('صافي النقدية', 'Net cash'), receipts - payments),
          ]),
          _box([
            Row(children: [
              _cell(tr('قيمة البضاعة المتوفرة', 'Value of available goods'), widget.stockValue, kBlue),
              _vdiv(),
              _cell('المصاريف', expenses, red),
            ]),
          ]),
          Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
                tr('الأرقام شاملة الضريبة. قيمة البضاعة بالتكلفة الحالية ولا تتأثر بالفترة.', 'Figures include tax. Stock value is at current cost and is not affected by the period.'),
                style: TextStyle(fontSize: 12, color: Colors.grey)),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════ تقرير الديون ═════════════════════════

class DebtsReportPage extends StatefulWidget {
  final String shopName;
  final List<Map<String, dynamic>> accounts;
  final List<Map<String, dynamic>> journal;
  final void Function(Map<String, dynamic> acc) onOpenStatement;
  final void Function(Map<String, dynamic> acc) onRemind;
  final Future<void> Function(Map<String, dynamic> acc) onEdit;
  final Future<void> Function(Map<String, dynamic> acc) onDelete;
  final int initialTab;

  const DebtsReportPage({
    super.key,
    this.initialTab = 0,
    required this.shopName,
    required this.accounts,
    required this.journal,
    required this.onOpenStatement,
    required this.onRemind,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  State<DebtsReportPage> createState() => _DebtsReportPageState();
}

class _DebtRow {
  final Map<String, dynamic> acc;
  final double balance;
  final double today; // حركة اليوم (زيادة + / سداد -)
  final String lastDate;
  final String lastPay;
  _DebtRow(this.acc, this.balance, this.today, this.lastDate, this.lastPay);
}

class _DebtsReportPageState extends State<DebtsReportPage> {
  bool _onlyToday = false;

  List<_DebtRow> _rows(bool customers) {
    final today = _today();
    final out = <_DebtRow>[];
    for (final a in widget.accounts) {
      final code = a['code'].toString();
      final type = a['type'].toString();
      if (customers) {
        if (type != 'أصول' || code == kCash || code == kInventory) continue;
      } else {
        if (type != 'خصوم' || code == kTax) continue;
      }
      var todayDelta = 0.0;
      var last = '';
      var lastPay = '';
      for (final e in widget.journal) {
        for (final l in (e['lines'] as List)) {
          if (l['code'].toString() != code) continue;
          final d = _n(l['debit']);
          final c = _n(l['credit']);
          final delta = customers ? d - c : c - d; // + = زيادة دين
          final date = e['date']?.toString() ?? '';
          if (date == today) todayDelta += delta;
          if (date.compareTo(last) > 0) last = date;
          if (delta < 0 &&
              e['src'] != 'REVERSAL' &&
              date.compareTo(lastPay) > 0) {
            lastPay = date;
          }
        }
      }
      final bal = _n(a['balance']);
      if (bal.abs() < 0.005 && todayDelta.abs() < 0.005) continue;
      out.add(_DebtRow(a, bal, todayDelta, last, lastPay));
    }
    out.sort((x, y) => y.balance.compareTo(x.balance));
    return _onlyToday
        ? out.where((r) => r.today.abs() > 0.005).toList()
        : out;
  }

  String _f(double v) => v.toStringAsFixed(2);

  Widget _list(bool customers) {
    final rows = _rows(customers);
    final total = rows.fold(0.0, (t, r) => t + r.balance);
    final totalToday = rows.fold(0.0, (t, r) => t + r.today);
    final color = customers ? Colors.green.shade800 : Colors.red.shade800;
    if (rows.isEmpty) {
      return Center(
          child: Text(_onlyToday
              ? tr('لا توجد حركة ديون اليوم', 'No debt movement today')
              : (customers ? tr('لا توجد ديون على الزبائن', 'No customer debts') : tr('لا توجد ديون للموردين', 'No supplier debts'))));
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          color: color.withValues(alpha: 0.08),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(customers ? tr('إجمالي المستحق على الزبائن', 'Total owed by customers') : tr('إجمالي المستحق للموردين', 'Total owed to suppliers'),
                        style: const TextStyle(fontSize: 13)),
                    Text(_f(total),
                        style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                            color: color)),
                  ],
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(tr('حركة اليوم', 'Today movement'), style: TextStyle(fontSize: 13)),
                    Text('${totalToday >= 0 ? '+' : ''}${_f(totalToday)}',
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: totalToday > 0
                                ? Colors.red.shade700
                                : Colors.green.shade700)),
                  ],
                ),
              ],
            ),
          ),
        ),
        for (final r in rows)
          Card(
            child: ListTile(
              onTap: () => widget.onOpenStatement(r.acc),
              title: Text(r.acc['name'].toString(),
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text([
                if ((r.acc['phone'] ?? '').toString().isNotEmpty)
                  '${r.acc['phone']}',
                if (r.lastDate.isNotEmpty) 'آخر حركة: ${r.lastDate}',
                if (r.lastPay.isNotEmpty)
                  (customers ? tr('آخر تحصيل: ', 'Last collection: ') : tr('آخر سداد: ', 'Last payment: ')) + r.lastPay,
                if (r.today.abs() > 0.005)
                  'اليوم: ${r.today > 0 ? '+' : ''}${_f(r.today)}',
              ].join('\n')),
              isThreeLine: true,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_f(r.balance),
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: color)),
                  IconButton(
                    tooltip: tr('تذكير عبر واتساب', 'WhatsApp reminder'),
                    icon: const Icon(Icons.chat, color: Color(0xFF25D366)),
                    onPressed: () => widget.onRemind(r.acc),
                  ),
                  PopupMenuButton<String>(
                    onSelected: (v) async {
                      if (v == 'edit') {
                        await widget.onEdit(r.acc);
                      } else {
                        await widget.onDelete(r.acc);
                      }
                      if (mounted) setState(() {});
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'edit', child: Text(tr('تعديل', 'Edit'))),
                      PopupMenuItem(value: 'delete', child: Text(tr('حذف', 'Delete'))),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  List<List<String>> _exportRows(bool customers) => _rows(customers)
      .map((r) => [
            r.acc['name'].toString(),
            (r.acc['phone'] ?? '').toString(),
            _f(r.balance),
            _f(r.today),
            r.lastDate,
            r.lastPay,
          ])
      .toList();

  Future<void> _excel() async {
    final head = [tr('الاسم', 'Name'), tr('الهاتف', 'Phone'), tr('الرصيد', 'Balance'), tr('حركة اليوم', 'Today movement'), tr('آخر حركة', 'Last movement'), tr('آخر سداد', 'Last payment')];
    List<List<dynamic>> sheet(bool c) => [
          head,
          ..._rows(c).map((r) => [
                r.acc['name'].toString(),
                (r.acc['phone'] ?? '').toString(),
                r.balance,
                r.today,
                r.lastDate,
                r.lastPay,
              ]),
        ];
    await ExportService.saveExcel('HISBA_debts_${_today()}', {
      tr('ديون الزبائن', 'Customer debts'): sheet(true),
      tr('ديون الموردين', 'Supplier debts'): sheet(false),
    });
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      initialIndex: widget.initialTab,
      child: Builder(
        builder: (ctx) => Scaffold(
          appBar: AppBar(
            title: Text(tr('تقرير الديون', 'Debts report')),
            actions: [
              IconButton(
                tooltip: tr('حركة اليوم فقط', 'Today movement only'),
                icon: Icon(_onlyToday ? Icons.today : Icons.calendar_view_day),
                onPressed: () => setState(() => _onlyToday = !_onlyToday),
              ),
              IconButton(
                tooltip: 'PDF',
                icon: const Icon(Icons.picture_as_pdf),
                onPressed: () {
                  final customers = DefaultTabController.of(ctx).index == 0;
                  ExportService.simplePdf(
                    shopName: widget.shopName,
                    title: customers ? tr('تقرير ديون الزبائن', 'Customer debts report') : tr('تقرير ديون الموردين', 'Supplier debts report'),
                    subtitle: tr('بتاريخ ${_today()}', 'Dated ${_today()}'),
                    headers: [
                      tr('الاسم', 'Name'), tr('الهاتف', 'Phone'), tr('الرصيد', 'Balance'), tr('حركة اليوم', 'Today movement'), tr('آخر حركة', 'Last movement'), tr('آخر سداد', 'Last payment')
                    ],
                    rows: _exportRows(customers),
                  ).then((b) => ExportService.sharePdf(b, 'debts-${_today()}.pdf'));
                },
              ),
              IconButton(
                tooltip: 'Excel',
                icon: const Icon(Icons.table_chart),
                onPressed: _excel,
              ),
            ],
            bottom: TabBar(
              labelColor: Colors.white,
              unselectedLabelColor: Colors.white60,
              indicatorColor: Colors.white,
              tabs: [Tab(text: tr('الزبائن', 'Customers')), Tab(text: tr('الموردون', 'Suppliers'))],
            ),
          ),
          body: TabBarView(children: [_list(true), _list(false)]),
        ),
      ),
    );
  }
}

// ═════════════════════════ لوحة الأرباح البيانية ═════════════════════════

class _Bucket {
  final String key;
  final String label;
  double sales = 0;
  double profit = 0;
  _Bucket(this.key, this.label);
}

double _mx(double a, double b) => a > b ? a : b;

class ProfitChartPage extends StatefulWidget {
  final List<Map<String, dynamic>> invoices;
  const ProfitChartPage({super.key, required this.invoices});

  @override
  State<ProfitChartPage> createState() => _ProfitChartPageState();
}

class _ProfitChartPageState extends State<ProfitChartPage> {
  bool _monthly = false;
  int _sel = -1;

  void _accumulate(List<_Bucket> out, bool monthly) {
    for (final inv in widget.invoices) {
      final t = inv['type'];
      if (t != 'SALE' && t != 'SALE_RETURN') continue;
      final date = inv['date'].toString();
      final key = monthly && date.length >= 7 ? date.substring(0, 7) : date;
      for (final b in out) {
        if (b.key == key) {
          final sign = t == 'SALE' ? 1.0 : -1.0;
          b.sales += (_n(inv['total']) - _n(inv['tax'])) * sign;
          b.profit += _n(inv['profit']);
        }
      }
    }
  }

  List<_Bucket> _buckets() {
    final now = DateTime.now();
    final out = <_Bucket>[];
    if (!_monthly) {
      for (var i = 6; i >= 0; i--) {
        final d = DateTime(now.year, now.month, now.day - i);
        out.add(_Bucket(d.toString().split(' ').first, '${d.day}/${d.month}'));
      }
    } else {
      for (var i = 11; i >= 0; i--) {
        final d = DateTime(now.year, now.month - i, 1);
        out.add(_Bucket(
            '${d.year}-${d.month.toString().padLeft(2, '0')}', '${d.month}'));
      }
    }
    _accumulate(out, _monthly);
    return out;
  }

  Widget _bar(double v, double maxV, Color c) {
    final f = (v.abs() / maxV).clamp(0.0, 1.0);
    return Flexible(
      child: FractionallySizedBox(
        heightFactor: f < 0.01 ? 0.01 : f,
        child: Container(
          decoration: BoxDecoration(
            color: v < 0 ? Colors.red.shade400 : c,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
          ),
        ),
      ),
    );
  }

  Widget _legend(Color c, String t) => Row(children: [
        Container(width: 12, height: 12, color: c),
        const SizedBox(width: 4),
        Text(t, style: const TextStyle(fontSize: 12)),
        const SizedBox(width: 12),
      ]);

  @override
  Widget build(BuildContext context) {
    final bs = _buckets();
    var maxV = 1.0;
    for (final b in bs) {
      maxV = _mx(maxV, _mx(b.sales.abs(), b.profit.abs()));
    }
    final totalSales = bs.fold(0.0, (t, b) => t + b.sales);
    final totalProfit = bs.fold(0.0, (t, b) => t + b.profit);

    // مقارنة الشهر الحالي بالسابق
    final now = DateTime.now();
    final cur = _Bucket(
        '${now.year}-${now.month.toString().padLeft(2, '0')}', 'cur');
    final pd = DateTime(now.year, now.month - 1, 1);
    final prev = _Bucket(
        '${pd.year}-${pd.month.toString().padLeft(2, '0')}', 'prev');
    _accumulate([cur, prev], true);
    String pct(double a, double b) {
      if (b.abs() < 0.005) return a.abs() < 0.005 ? '—' : tr('جديد', 'New');
      final v = (a - b) / b.abs() * 100;
      return '${v >= 0 ? '+' : ''}${v.toStringAsFixed(1)}%';
    }

    Color pc(double a, double b) =>
        a >= b ? Colors.green.shade700 : Colors.red.shade700;

    final sel = (_sel >= 0 && _sel < bs.length) ? bs[_sel] : null;

    return Scaffold(
      appBar: AppBar(title: Text(tr('لوحة الأرباح', 'Profit chart'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SegmentedButton<bool>(
            segments: [
              ButtonSegment(value: false, label: Text(tr('آخر 7 أيام', 'Last 7 days'))),
              ButtonSegment(value: true, label: Text(tr('آخر 12 شهراً', 'Last 12 months'))),
            ],
            selected: {_monthly},
            onSelectionChanged: (v) => setState(() {
              _monthly = v.first;
              _sel = -1;
            }),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    _legend(const Color(0xFF3949AB), 'المبيعات'),
                    _legend(const Color(0xFF2E7D32), tr('مجمل الربح', 'Gross profit')),
                  ]),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 200,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < bs.length; i++)
                          Expanded(
                            child: GestureDetector(
                              onTap: () => setState(() => _sel = i),
                              child: Container(
                                margin:
                                    const EdgeInsets.symmetric(horizontal: 1),
                                color: _sel == i
                                    ? const Color(0xFFE8EAF6)
                                    : Colors.transparent,
                                child: Column(
                                  children: [
                                    Expanded(
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.end,
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          _bar(bs[i].sales, maxV,
                                              const Color(0xFF3949AB)),
                                          const SizedBox(width: 2),
                                          _bar(bs[i].profit, maxV,
                                              const Color(0xFF2E7D32)),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(bs[i].label,
                                        style: const TextStyle(fontSize: 10)),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (sel != null)
            Card(
              color: const Color(0xFFE8EAF6),
              child: ListTile(
                title: Text(sel.key),
                subtitle: Text(
                    'المبيعات: ${sel.sales.toStringAsFixed(2)}\nمجمل الربح: ${sel.profit.toStringAsFixed(2)}'
                    '${sel.sales.abs() > 0.005 ? '\nالهامش: ${(sel.profit / sel.sales * 100).toStringAsFixed(1)}%' : ''}'),
                isThreeLine: true,
              ),
            )
          else
            Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text(tr('اضغط على أي عمود لعرض تفاصيله', 'Tap any column to see its details'),
                  style: TextStyle(fontSize: 12, color: Colors.black54)),
            ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_monthly ? tr('إجمالي آخر 12 شهراً', 'Total last 12 months') : tr('إجمالي آخر 7 أيام', 'Total last 7 days'),
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  Text(tr('المبيعات: ${totalSales.toStringAsFixed(2)}', 'Sales: ${totalSales.toStringAsFixed(2)}')),
                  Text(tr('مجمل الربح: ${totalProfit.toStringAsFixed(2)}', 'Gross profit: ${totalProfit.toStringAsFixed(2)}')),
                ],
              ),
            ),
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr('الشهر الحالي مقابل السابق', 'Current month vs previous'),
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(tr('المبيعات', 'Sales')),
                      Text(
                          '${cur.sales.toStringAsFixed(2)}  (${pct(cur.sales, prev.sales)})',
                          style: TextStyle(
                              color: pc(cur.sales, prev.sales),
                              fontWeight: FontWeight.bold)),
                    ],
                  ),
                  Text(tr('الشهر السابق: ${prev.sales.toStringAsFixed(2)}', 'Previous month: ${prev.sales.toStringAsFixed(2)}'),
                      style: const TextStyle(fontSize: 12, color: Colors.black54)),
                  const Divider(),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(tr('مجمل الربح', 'Gross profit')),
                      Text(
                          '${cur.profit.toStringAsFixed(2)}  (${pct(cur.profit, prev.profit)})',
                          style: TextStyle(
                              color: pc(cur.profit, prev.profit),
                              fontWeight: FontWeight.bold)),
                    ],
                  ),
                  Text(tr('الشهر السابق: ${prev.profit.toStringAsFixed(2)}', 'Previous month: ${prev.profit.toStringAsFixed(2)}'),
                      style: const TextStyle(fontSize: 12, color: Colors.black54)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════ تقرير الربحية ═════════════════════════

class _ProfitRow {
  final String name;
  double qty = 0;
  double sales = 0;
  double cost = 0;
  _ProfitRow(this.name);
  double get profit => sales - cost;
  double get margin => sales.abs() < 0.005 ? 0 : profit / sales * 100;
}

class _GroupRow {
  final String name;
  int customers = 0;
  int suppliers = 0;
  int items = 0;
  double receivable = 0;
  double payable = 0;
  double stockValue = 0;
  double itemSales = 0;
  double itemProfit = 0;
  double custSales = 0;
  _GroupRow(this.name);
}

class GroupsReportPage extends StatefulWidget {
  final String shopName;
  final List<String> groups;
  final List<Map<String, dynamic>> accounts;
  final List<Map<String, dynamic>> items;
  final List<Map<String, dynamic>> invoices;
  final Map<int, double> stock;

  const GroupsReportPage({
    super.key,
    required this.shopName,
    required this.groups,
    required this.accounts,
    required this.items,
    required this.invoices,
    required this.stock,
  });

  @override
  State<GroupsReportPage> createState() => _GroupsReportPageState();
}

class _GroupsReportPageState extends State<GroupsReportPage> {
  late String _from;
  late String _to;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _from = DateTime(now.year, now.month, 1).toString().split(' ').first;
    _to = _today();
  }

  Future<void> _pick(bool from) async {
    final d = await showDatePicker(
      context: context,
      initialDate: DateTime.tryParse(from ? _from : _to) ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (d == null) return;
    setState(() {
      final s = d.toString().split(' ').first;
      if (from) {
        _from = s;
      } else {
        _to = s;
      }
    });
  }

  List<_GroupRow> _rows() {
    final m = <String, _GroupRow>{
      for (final g in widget.groups) g: _GroupRow(g),
      '': _GroupRow(tr('بدون مجموعة', 'No group')),
    };
    String gOf(Map<String, dynamic> x) {
      final g = (x['group'] ?? '').toString();
      return m.containsKey(g) ? g : '';
    }

    for (final a in widget.accounts) {
      final p = a['party'];
      if (p == null) continue;
      final r = m[gOf(a)]!;
      if (p == 'customer') {
        r.customers++;
        r.receivable += _n(a['balance']);
      } else {
        r.suppliers++;
        r.payable += _n(a['balance']);
      }
    }
    final itemGroup = <int, String>{};
    for (final it in widget.items) {
      final id = (it['id'] as num).toInt();
      final g = gOf(it);
      itemGroup[id] = g;
      final r = m[g]!;
      r.items++;
      r.stockValue += (widget.stock[id] ?? 0) * _n(it['cost']);
    }
    final accGroup = <String, String>{
      for (final a in widget.accounts) a['code'].toString(): gOf(a),
    };
    for (final inv in widget.invoices) {
      final t = inv['type'];
      if (t != 'SALE' && t != 'SALE_RETURN') continue;
      final d = inv['date'].toString();
      if (d.compareTo(_from) < 0 || d.compareTo(_to) > 0) continue;
      final sign = t == 'SALE' ? 1.0 : -1.0;
      final cg = accGroup[inv['accountCode']?.toString() ?? ''] ?? '';
      m[m.containsKey(cg) ? cg : '']!.custSales +=
          (_n(inv['total']) - _n(inv['tax'])) * sign;
      for (final l in (inv['lines'] as List)) {
        final id = (l['itemId'] as num).toInt();
        final r = m[itemGroup[id] ?? '']!;
        final q = _n(l['qty']) * sign;
        r.itemSales += q * _n(l['price']);
        r.itemProfit += q * (_n(l['price']) - _n(l['cost']));
      }
    }
    final out = <_GroupRow>[
      for (final g in widget.groups) m[g]!,
      m['']!,
    ];
    return out;
  }

  Widget _kv(String k, String v, {Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(child: Text(k)),
            Text(v,
                style: TextStyle(fontWeight: FontWeight.bold, color: color)),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final rows = _rows();
    return Scaffold(
      appBar: AppBar(title: Text(tr('تقرير المجموعات', 'Groups report'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _pick(true),
                  icon: const Icon(Icons.date_range),
                  label: Text(tr('من $_from', 'From $_from')),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _pick(false),
                  icon: const Icon(Icons.date_range),
                  label: Text(tr('إلى $_to', 'To $_to')),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
              tr('المبيعات والأرباح للفترة المحددة (صافي بعد المرتجعات وقبل الضريبة)، أما الأرصدة والمخزون فحالية.', 'Sales and profit for the selected period (net of returns, before tax); balances and stock are current.'),
              style: TextStyle(fontSize: 12, color: Colors.grey)),
          const SizedBox(height: 8),
          if (widget.groups.isEmpty)
            Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                    tr('لم تنشئ مجموعات بعد. من المزيد ← إدارة المجموعات أنشئ مجموعات ثم اربط بها الزبائن والأصناف.', 'You have not created groups yet. From More, manage groups, create groups then link customers and items to them.')),
              ),
            ),
          for (final r in rows)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(r.name,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold)),
                    const Divider(),
                    _kv(tr('عدد الزبائن', 'Number of customers'), '${r.customers}'),
                    _kv(tr('ذمم الزبائن (مدين)', 'Customer receivables (debit)'), _fmt(r.receivable),
                        color: Colors.red.shade700),
                    _kv(tr('مبيعات زبائن المجموعة', 'Group customers sales'), _fmt(r.custSales)),
                    const Divider(),
                    _kv(tr('عدد الموردين', 'Number of suppliers'), '${r.suppliers}'),
                    _kv(tr('المستحق للموردين', 'Owed to suppliers'), _fmt(r.payable),
                        color: Colors.orange.shade800),
                    const Divider(),
                    _kv(tr('عدد الأصناف', 'Number of items'), '${r.items}'),
                    _kv(tr('قيمة المخزون (بالتكلفة)', 'Stock value (at cost)'), _fmt(r.stockValue)),
                    _kv(tr('مبيعات أصناف المجموعة', 'Group items sales'), _fmt(r.itemSales)),
                    _kv(tr('ربح أصناف المجموعة', 'Group items profit'), _fmt(r.itemProfit),
                        color: r.itemProfit >= 0
                            ? Colors.green.shade700
                            : Colors.red.shade700),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class ProfitabilityPage extends StatefulWidget {
  final String shopName;
  final List<Map<String, dynamic>> invoices;
  final List<Map<String, dynamic>> items;
  final List<Map<String, dynamic>> accounts;

  const ProfitabilityPage({
    super.key,
    required this.shopName,
    required this.invoices,
    required this.items,
    required this.accounts,
  });

  @override
  State<ProfitabilityPage> createState() => _ProfitabilityPageState();
}

class _ProfitabilityPageState extends State<ProfitabilityPage> {
  late final TextEditingController _from;
  late final TextEditingController _to;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _from = TextEditingController(
        text: DateTime(now.year, now.month, 1).toString().split(' ').first);
    _to = TextEditingController(text: _today());
  }

  @override
  void dispose() {
    _from.dispose();
    _to.dispose();
    super.dispose();
  }

  bool _in(String d) => d.compareTo(_from.text) >= 0 && d.compareTo(_to.text) <= 0;

  List<_ProfitRow> _byItem() {
    final m = <int, _ProfitRow>{};
    for (final inv in widget.invoices) {
      final t = inv['type'];
      if (t != 'SALE' && t != 'SALE_RETURN') continue;
      if (!_in(inv['date'].toString())) continue;
      final sign = t == 'SALE' ? 1.0 : -1.0;
      for (final l in (inv['lines'] as List)) {
        final id = (l['itemId'] as num).toInt();
        final i = widget.items.indexWhere((x) => (x['id'] as num).toInt() == id);
        final name = i == -1 ? 'صنف محذوف' : widget.items[i]['name'].toString();
        final r = m.putIfAbsent(id, () => _ProfitRow(name));
        final q = _n(l['qty']) * sign;
        r.qty += q;
        r.sales += q * _n(l['price']);
        r.cost += q * _n(l['cost']);
      }
    }
    final out = m.values.toList()..sort((a, b) => b.profit.compareTo(a.profit));
    return out;
  }

  List<_ProfitRow> _byCustomer() {
    final m = <String, _ProfitRow>{};
    for (final inv in widget.invoices) {
      final t = inv['type'];
      if (t != 'SALE' && t != 'SALE_RETURN') continue;
      if (!_in(inv['date'].toString())) continue;
      final code = inv['accountCode']?.toString() ?? '';
      final i = widget.accounts.indexWhere((a) => a['code'].toString() == code);
      final name = i == -1 ? code : widget.accounts[i]['name'].toString();
      final r = m.putIfAbsent(code, () => _ProfitRow(name));
      final sign = t == 'SALE' ? 1.0 : -1.0;
      final net = (_n(inv['total']) - _n(inv['tax'])) * sign;
      r.sales += net;
      r.cost += net - _n(inv['profit']);
    }
    final out = m.values.toList()..sort((a, b) => b.profit.compareTo(a.profit));
    return out;
  }

  String _f(double v) => v.toStringAsFixed(2);

  Widget _list(List<_ProfitRow> rows, bool items) {
    if (rows.isEmpty) return Center(child: Text(tr('لا توجد مبيعات في هذه الفترة', 'No sales in this period')));
    final ts = rows.fold(0.0, (t, r) => t + r.sales);
    final tp = rows.fold(0.0, (t, r) => t + r.profit);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          color: Colors.green.shade50,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(tr('المبيعات: ${_f(ts)}', 'Sales: ${_f(ts)}')),
                Text(tr('الربح: ${_f(tp)}', 'Profit: ${_f(tp)}'),
                    style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: tp >= 0
                            ? Colors.green.shade800
                            : Colors.red.shade800)),
              ],
            ),
          ),
        ),
        for (final r in rows)
          Card(
            child: ListTile(
              title: Text(r.name,
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text(
                  '${items ? 'الكمية: ${_fmt(r.qty)}  |  ' : ''}مبيعات: ${_f(r.sales)}  |  تكلفة: ${_f(r.cost)}'),
              trailing: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(_f(r.profit),
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: r.profit >= 0
                              ? Colors.green.shade800
                              : Colors.red.shade800)),
                  Text('${r.margin.toStringAsFixed(1)}%',
                      style: const TextStyle(fontSize: 12)),
                ],
              ),
            ),
          ),
        if (items)
          Padding(
            padding: EdgeInsets.all(8),
            child: Text(tr('ربح الأصناف قبل الخصم على مستوى الفاتورة.', 'Item profit before invoice-level discount.'),
                style: TextStyle(fontSize: 11, color: Colors.black54)),
          ),
      ],
    );
  }

  List<List<String>> _exp(List<_ProfitRow> r, bool items) => r
      .map((x) => [
            x.name,
            if (items) _fmt(x.qty),
            _f(x.sales),
            _f(x.cost),
            _f(x.profit),
            '${x.margin.toStringAsFixed(1)}%',
          ])
      .toList();

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Builder(
        builder: (ctx) => Scaffold(
          appBar: AppBar(
            title: Text(tr('تقرير الربحية', 'Profitability report')),
            actions: [
              IconButton(
                tooltip: 'PDF',
                icon: const Icon(Icons.picture_as_pdf),
                onPressed: () {
                  final items = DefaultTabController.of(ctx).index == 0;
                  ExportService.simplePdf(
                    shopName: widget.shopName,
                    title: items ? tr('ربحية الأصناف', 'Item profitability') : tr('ربحية الزبائن', 'Customer profitability'),
                    subtitle: '${_from.text} ← ${_to.text}',
                    headers: [
                      items ? tr('الصنف', 'Item') : tr('الزبون', 'Customer'),
                      if (items) tr('الكمية', 'Quantity'),
                      'المبيعات',
                      tr('التكلفة', 'Cost'),
                      tr('الربح', 'Profit'),
                      tr('الهامش', 'Margin')
                    ],
                    rows: _exp(items ? _byItem() : _byCustomer(), items),
                  ).then((b) => ExportService.sharePdf(b, 'profitability.pdf'));
                },
              ),
              IconButton(
                tooltip: 'Excel',
                icon: const Icon(Icons.table_chart),
                onPressed: () {
                  List<List<dynamic>> sheet(List<_ProfitRow> r, bool items) => [
                        [
                          items ? tr('الصنف', 'Item') : tr('الزبون', 'Customer'),
                          if (items) tr('الكمية', 'Quantity'),
                          'المبيعات',
                          tr('التكلفة', 'Cost'),
                          tr('الربح', 'Profit'),
                          tr('الهامش %', 'Margin %')
                        ],
                        ...r.map((x) => [
                              x.name,
                              if (items) x.qty,
                              x.sales,
                              x.cost,
                              x.profit,
                              x.margin,
                            ]),
                      ];
                  ExportService.saveExcel('HISBA_profitability', {
                    tr('ربحية الأصناف', 'Item profitability'): sheet(_byItem(), true),
                    tr('ربحية الزبائن', 'Customer profitability'): sheet(_byCustomer(), false),
                  });
                },
              ),
            ],
            bottom: TabBar(
              labelColor: Colors.white,
              unselectedLabelColor: Colors.white60,
              indicatorColor: Colors.white,
              tabs: [Tab(text: tr('الأصناف', 'Items')), Tab(text: tr('الزبائن', 'Customers'))],
            ),
          ),
          body: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      controller: _from,
                      decoration: InputDecoration(
                          labelText: tr('من (YYYY-MM-DD)', 'From (YYYY-MM-DD)'), isDense: true),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _to,
                      decoration: InputDecoration(
                          labelText: tr('إلى (YYYY-MM-DD)', 'To (YYYY-MM-DD)'), isDense: true),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ]),
              ),
              Expanded(
                child: TabBarView(children: [
                  _list(_byItem(), true),
                  _list(_byCustomer(), false),
                ]),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ═════════════════════════ الميزانية العمومية ═════════════════════════

class BalanceSheetPage extends StatefulWidget {
  final String shopName;
  final List<Map<String, dynamic>> accounts;
  final List<Map<String, dynamic>> journal;

  const BalanceSheetPage({
    super.key,
    required this.shopName,
    required this.accounts,
    required this.journal,
  });

  @override
  State<BalanceSheetPage> createState() => _BalanceSheetPageState();
}

class _BalanceSheetPageState extends State<BalanceSheetPage> {
  late final TextEditingController _asOf = TextEditingController(text: _today());

  @override
  void dispose() {
    _asOf.dispose();
    super.dispose();
  }

  String _f(double v) => v.toStringAsFixed(2);

  Widget _row(String l, double v, {bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(l,
                style: TextStyle(
                    fontWeight: bold ? FontWeight.bold : FontWeight.normal)),
            Text(_f(v),
                style: TextStyle(
                    fontWeight: bold ? FontWeight.bold : FontWeight.normal)),
          ],
        ),
      );

  Widget _section(String title, List<List<dynamic>> rows, double total) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: const TextStyle(
                    fontSize: 16, fontWeight: FontWeight.bold)),
            const Divider(),
            for (final r in rows) _row(r[0] as String, r[1] as double),
            const Divider(),
            _row(tr('الإجمالي', 'Total'), total, bold: true),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bal = <String, double>{};
    final typeOf = {
      for (final a in widget.accounts) a['code'].toString(): a['type'].toString()
    };
    final nameOf = {
      for (final a in widget.accounts) a['code'].toString(): a['name'].toString()
    };
    for (final e in widget.journal) {
      if (e['date'].toString().compareTo(_asOf.text) > 0) continue;
      for (final l in (e['lines'] as List)) {
        final c = l['code'].toString();
        final t = typeOf[c] ?? '';
        final d = _n(l['debit']);
        final cr = _n(l['credit']);
        final debitNature = t == 'أصول' || t == 'مصروفات';
        bal[c] = (bal[c] ?? 0) + (debitNature ? d - cr : cr - d);
      }
    }
    final assets = <List<dynamic>>[];
    final liabs = <List<dynamic>>[];
    final equity = <List<dynamic>>[];
    var rev = 0.0, exp = 0.0;
    bal.forEach((c, v) {
      if (v.abs() < 0.005) return;
      final n = nameOf[c] ?? c;
      switch (typeOf[c]) {
        case 'أصول':
          assets.add([n, v]);
          break;
        case 'خصوم':
          liabs.add([n, v]);
          break;
        case 'إيرادات':
          rev += v;
          break;
        case 'مصروفات':
          exp += v;
          break;
        default:
          equity.add([n, v]);
      }
    });
    final profit = rev - exp;
    equity.add([tr('صافي الأرباح المتراكمة', 'Accumulated net profit'), profit]);
    final tA = assets.fold(0.0, (t, r) => t + (r[1] as double));
    final tL = liabs.fold(0.0, (t, r) => t + (r[1] as double));
    final tE = equity.fold(0.0, (t, r) => t + (r[1] as double));
    final diff = tA - tL - tE;
    final ok = diff.abs() < 0.01;

    List<List<String>> pdfRows() => [
          [tr('الأصول', 'Assets'), ''],
          ...assets.map((r) => [r[0] as String, _f(r[1] as double)]),
          [tr('إجمالي الأصول', 'Total assets'), _f(tA)],
          [tr('الخصوم', 'Liabilities'), ''],
          ...liabs.map((r) => [r[0] as String, _f(r[1] as double)]),
          [tr('إجمالي الخصوم', 'Total liabilities'), _f(tL)],
          [tr('حقوق الملكية', 'Owner equity'), ''],
          ...equity.map((r) => [r[0] as String, _f(r[1] as double)]),
          [tr('إجمالي حقوق الملكية', 'Total owner equity'), _f(tE)],
          [tr('الخصوم + حقوق الملكية', 'Liabilities + owner equity'), _f(tL + tE)],
        ];

    return Scaffold(
      appBar: AppBar(
        title: Text(tr('الميزانية العمومية', 'Balance sheet')),
        actions: [
          IconButton(
            tooltip: 'PDF',
            icon: const Icon(Icons.picture_as_pdf),
            onPressed: () => ExportService.simplePdf(
              shopName: widget.shopName,
              title: tr('الميزانية العمومية', 'Balance sheet'),
              subtitle: tr('كما في ${_asOf.text}', 'As of ${_asOf.text}'),
              headers: [tr('البند', 'Item'), tr('القيمة', 'Value')],
              rows: pdfRows(),
            ).then((b) => ExportService.sharePdf(b, 'balance-sheet.pdf')),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _asOf,
            decoration: InputDecoration(
                labelText: tr('كما في تاريخ (YYYY-MM-DD)', 'As of date (YYYY-MM-DD)'), isDense: true),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          _section(tr('الأصول', 'Assets'), assets, tA),
          _section(tr('الخصوم', 'Liabilities'), liabs, tL),
          _section(tr('حقوق الملكية', 'Owner equity'), equity, tE),
          Card(
            color: ok ? Colors.green.shade50 : Colors.red.shade50,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _row(tr('الأصول', 'Assets'), tA, bold: true),
                  _row(tr('الخصوم + حقوق الملكية', 'Liabilities + owner equity'), tL + tE, bold: true),
                  const SizedBox(height: 4),
                  Text(ok
                      ? tr('الميزانية متوازنة ✓', 'The balance sheet is balanced ✓')
                      : 'فرق ${_f(diff)} — جرّب «إعادة بناء القيود والأرصدة»'),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════ إغلاق اليوم ═════════════════════════

class DailyClosePage extends StatefulWidget {
  final double opening;
  final double cashIn;
  final double cashOut;
  final double expected;
  final List<Map<String, dynamic>> closings;
  final Future<bool> Function(double counted, String note) onClose;

  const DailyClosePage({
    super.key,
    required this.opening,
    required this.cashIn,
    required this.cashOut,
    required this.expected,
    required this.closings,
    required this.onClose,
  });

  @override
  State<DailyClosePage> createState() => _DailyClosePageState();
}

class _DailyClosePageState extends State<DailyClosePage> {
  final _counted = TextEditingController();
  final _note = TextEditingController();

  @override
  void dispose() {
    _counted.dispose();
    _note.dispose();
    super.dispose();
  }

  String _f(double v) => v.toStringAsFixed(2);

  Widget _row(String l, double v, {bool bold = false, Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(l,
                style: TextStyle(
                    fontWeight: bold ? FontWeight.bold : FontWeight.normal)),
            Text(_f(v),
                style: TextStyle(
                    fontWeight: bold ? FontWeight.bold : FontWeight.normal,
                    color: color)),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final has = _counted.text.trim().isNotEmpty;
    final counted = _parse(_counted.text);
    final diff = counted - widget.expected;
    return Scaffold(
      appBar: AppBar(title: Text(tr('إغلاق اليوم', 'Close the day'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                children: [
                  _row(tr('رصيد أول اليوم', 'Opening balance of the day'), widget.opening),
                  _row(tr('(+) المقبوضات النقدية', '(+) Cash receipts'), widget.cashIn),
                  _row(tr('(-) المدفوعات النقدية', '(-) Cash payments'), widget.cashOut),
                  const Divider(),
                  _row(tr('الرصيد المتوقع في الصندوق', 'Expected cash balance'), widget.expected, bold: true),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _counted,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: tr('النقد الفعلي الموجود في الصندوق', 'Actual cash in the cash box'),
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          if (has)
            Card(
              color: diff.abs() < 0.005
                  ? Colors.green.shade50
                  : diff < 0
                      ? Colors.red.shade50
                      : Colors.orange.shade50,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(
                  diff.abs() < 0.005
                      ? tr('الصندوق مطابق ✓', 'Cash matches ✓')
                      : diff < 0
                          ? 'عجز ${_f(-diff)} — سيُسجَّل كمصروف (عجز الصندوق)'
                          : 'زيادة ${_f(diff)} — ستُسجَّل في حساب عجز وزيادة الصندوق',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ),
          TextField(
            controller: _note,
            decoration: InputDecoration(labelText: tr('ملاحظة (اختياري)', 'Note (optional)')),
          ),
          const SizedBox(height: 12),
          ElevatedButton.icon(
            onPressed: !has
                ? null
                : () async {
                    final ok = await widget.onClose(counted, _note.text.trim());
                    if (ok && context.mounted) Navigator.pop(context);
                  },
            icon: const Icon(Icons.lock_clock),
            label: Text(tr('إغلاق اليوم وتسجيل الفرق', 'Close the day and record the difference')),
          ),
          const SizedBox(height: 20),
          if (widget.closings.isNotEmpty)
            Text(tr('سجل الإغلاقات', 'Closing log'),
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          for (final c in widget.closings.take(30))
            Card(
              child: ListTile(
                dense: true,
                title: Text('${c['date']}  •  ${c['user'] ?? ''}'),
                subtitle: Text(
                    'المتوقع ${_f(_n(c['expected']))}  |  الفعلي ${_f(_n(c['counted']))}'
                    '${(c['note'] ?? '').toString().isNotEmpty ? '\n${c['note']}' : ''}'),
                trailing: Text(
                  _n(c['diff']).abs() < 0.005
                      ? tr('مطابق', 'Matches')
                      : (_n(c['diff']) > 0 ? '+' : '') + _f(_n(c['diff'])),
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: _n(c['diff']).abs() < 0.005
                          ? Colors.green.shade700
                          : _n(c['diff']) < 0
                              ? Colors.red.shade700
                              : Colors.orange.shade800),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ═════════════════════════ أعمار ديون الزبائن ═════════════════════════

class AgingPage extends StatelessWidget {
  final String shopName;
  final List<Map<String, dynamic>> accounts;
  final List<Map<String, dynamic>> invoices;

  const AgingPage({
    super.key,
    required this.shopName,
    required this.accounts,
    required this.invoices,
  });

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final rows = <List<String>>[];
    final g = [0.0, 0.0, 0.0, 0.0];

    for (final a in accounts) {
      if (a['type'] != 'أصول' || a['code'] == kCash || a['code'] == kInventory) {
        continue;
      }
      final code = a['code'].toString();
      final b = [0.0, 0.0, 0.0, 0.0];
      final open = <List<dynamic>>[]; // [التاريخ، المتبقي]
      double sumRest = 0;
      for (final inv in invoices) {
        if (inv['accountCode']?.toString() != code) continue;
        final t = inv['type'].toString();
        if (t != 'SALE' && t != 'SALE_RETURN') continue;
        final rest = _n(inv['total']) - invPaid(inv);
        if (rest.abs() < 0.005) continue;
        if (t == 'SALE') {
          open.add([DateTime.tryParse(inv['date']?.toString() ?? '') ?? today, rest]);
          sumRest += rest;
        } else {
          sumRest -= rest;
        }
      }
      // رصيد الحساب الفعلي: ما زاد عن الفواتير المفتوحة يعني تحصيلات تُخصم من الأقدم
      double payments = sumRest - _n(a['balance']);
      open.sort((x, y) => (x[0] as DateTime).compareTo(y[0] as DateTime));
      for (final o in open) {
        if (payments <= 0.005) break;
        final cut = payments < (o[1] as double) ? payments : (o[1] as double);
        o[1] = (o[1] as double) - cut;
        payments -= cut;
      }
      final double extra = -payments > 0.005 ? -payments : 0.0; // ذمم بلا فواتير (قيود/سندات)
      for (final o in open) {
        final rest = o[1] as double;
        if (rest < 0.005) continue;
        final days = today.difference(o[0] as DateTime).inDays;
        final idx = days <= 30 ? 0 : days <= 60 ? 1 : days <= 90 ? 2 : 3;
        b[idx] += rest;
      }
      b[0] += extra;
      final total = b.fold(0.0, (s, v) => s + v);
      if (total.abs() < 0.005) continue;
      for (var i = 0; i < 4; i++) g[i] += b[i];
      rows.add([
        '${a['code']} - ${a['name']}',
        ...b.map((v) => v.abs() < 0.005 ? '-' : v.toStringAsFixed(2)),
        total.toStringAsFixed(2),
      ]);
    }
    final gt = g.fold(0.0, (s, v) => s + v);

    return Scaffold(
      appBar: AppBar(
        title: Text(tr('أعمار ديون الزبائن', 'Customer debt aging')),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.picture_as_pdf),
            onPressed: () async {
              final all = [
                ...rows,
                [
                  tr('الإجمالي', 'Total'),
                  ...g.map((v) => v.toStringAsFixed(2)),
                  gt.toStringAsFixed(2),
                ]
              ];
              final bytes = await ExportService.simplePdf(
                shopName: shopName,
                title: tr('أعمار ديون الزبائن', 'Customer debt aging'),
                subtitle: tr('الإجمالي: ${gt.toStringAsFixed(2)}', 'Total: ${gt.toStringAsFixed(2)}'),
                headers: [
                  tr('الزبون', 'Customer'),
                  '0-30',
                  '31-60',
                  '61-90',
                  '+90',
                  tr('الإجمالي', 'Total')
                ],
                rows: all,
              );
              await ExportService.sharePdf(bytes, 'aging.pdf');
            },
          ),
        ],
      ),
      body: rows.isEmpty
          ? Center(child: Text(tr('لا توجد ديون مستحقة على الزبائن', 'No outstanding customer debts')))
          : ListView(padding: const EdgeInsets.all(16), children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  border: TableBorder.all(color: Colors.grey.shade400),
                  columns: [
                    DataColumn(label: Text(tr('الزبون', 'Customer'))),
                    DataColumn(label: Text('0-30')),
                    DataColumn(label: Text('31-60')),
                    DataColumn(label: Text('61-90')),
                    DataColumn(label: Text('+90')),
                    DataColumn(label: Text(tr('الإجمالي', 'Total'))),
                  ],
                  rows: [
                    ...rows.map((r) => DataRow(
                        cells: r.map((c) => DataCell(Text(c))).toList())),
                    DataRow(cells: [
                      DataCell(Text(tr('الإجمالي', 'Total'),
                          style: TextStyle(fontWeight: FontWeight.bold))),
                      ...g.map((v) => DataCell(Text(v.toStringAsFixed(2)))),
                      DataCell(Text(gt.toStringAsFixed(2),
                          style: const TextStyle(fontWeight: FontWeight.bold))),
                    ]),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(tr('تُحتسب الفئات حسب عمر الفاتورة بالأيام من تاريخها.', 'Buckets are calculated by invoice age in days from its date.'),
                  style: TextStyle(fontSize: 12, color: Colors.grey)),
            ]),
    );
  }
}

// ═════════════════════════ المستخدمون والصلاحيات ═════════════════════════

class UsersPage extends StatefulWidget {
  final List<Map<String, dynamic>> users;
  final Map<String, dynamic>? currentUser;
  final void Function(List<Map<String, dynamic>>) onChanged;

  const UsersPage({
    super.key,
    required this.users,
    required this.currentUser,
    required this.onChanged,
  });

  @override
  State<UsersPage> createState() => _UsersPageState();
}

class _UsersPageState extends State<UsersPage> {
  void _add() {
    final uCtrl = TextEditingController();
    final pCtrl = TextEditingController();
    String role = 'كاشير';
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('مستخدم جديد', 'New user')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: uCtrl,
              decoration: InputDecoration(labelText: tr('اسم المستخدم', 'Username'))),
          TextField(
              controller: pCtrl,
              decoration: InputDecoration(labelText: tr('كلمة المرور', 'Password'))),
          DropdownButtonFormField<String>(
            initialValue: role,
            items: const ['مدير', 'محاسب', 'كاشير']
                .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                .toList(),
            onChanged: (v) => role = v!,
            decoration: InputDecoration(labelText: tr('الدور / الصلاحية', 'Role / permission')),
          ),
          const SizedBox(height: 8),
          Text(
            tr('مدير: كل شيء | محاسب: بدون حذف/تصفير/مستخدمين/إقفال | كاشير: فواتير وسندات وعرض فقط', 'Admin: everything | Accountant: no delete/reset/users/closing | Cashier: invoices, vouchers and viewing only'),
            style: TextStyle(fontSize: 11, color: Colors.grey),
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('إلغاء', 'Cancel'))),
          ElevatedButton(
            onPressed: () {
              final u = uCtrl.text.trim();
              if (u.isEmpty || pCtrl.text.isEmpty) return;
              if (widget.users.any((x) => x['username'] == u)) {
                ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(tr('اسم المستخدم موجود', 'Username already exists'))));
                return;
              }
              widget.onChanged([
                ...widget.users,
                {'username': u, 'pass': pCtrl.text, 'role': role}
              ]);
              Navigator.pop(ctx);
              setState(() {});
            },
            child: Text(tr('إضافة', 'Add')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar:
          AppBar(title: Text(tr('المستخدمون والصلاحيات', 'Users and permissions')), centerTitle: true),
      body: ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: widget.users.length,
        itemBuilder: (c, i) {
          final u = widget.users[i];
          final isMe = u['username'] == widget.currentUser?['username'];
          final isLastAdmin = u['role'] == 'مدير' &&
              widget.users.where((x) => x['role'] == 'مدير').length == 1;
          return Card(
            child: ListTile(
              leading: const Icon(Icons.person),
              title: Text('${u['username']}${isMe ? tr(' (أنت)', ' (you)') : ''}'),
              subtitle: Text('الدور: ${u['role']}'),
              trailing: (isMe || isLastAdmin)
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.delete, color: Colors.red),
                      onPressed: () {
                        widget.onChanged(widget.users
                            .where((x) => x['username'] != u['username'])
                            .toList());
                        setState(() {});
                      },
                    ),
            ),
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _add,
        child: const Icon(Icons.person_add),
      ),
    );
  }
}

// ═════════════════════════ إقفال الفترات ═════════════════════════

class PeriodClosePage extends StatefulWidget {
  final String closedDate;
  final void Function(String date) onClose;

  const PeriodClosePage({
    super.key,
    required this.closedDate,
    required this.onClose,
  });

  @override
  State<PeriodClosePage> createState() => _PeriodClosePageState();
}

class _PeriodClosePageState extends State<PeriodClosePage> {
  late String _selected;

  @override
  void initState() {
    super.initState();
    _selected = widget.closedDate.isEmpty ? _today() : widget.closedDate;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('إقفال الفترات', 'Close periods')), centerTitle: true),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Card(
          color: Colors.orange.shade50,
          child: ListTile(
            leading: const Icon(Icons.lock_clock, color: Colors.orange),
            title: Text(widget.closedDate.isEmpty
                ? tr('لا توجد فترات مقفلة حالياً', 'No closed periods currently')
                : 'آخر فترة مقفلة: ${widget.closedDate}'),
            subtitle:
                Text(tr('تُمنع الفواتير والسندات بتاريخ الإقفال أو قبله', 'Invoices and vouchers dated on or before the closing date are blocked')),
          ),
        ),
        const SizedBox(height: 12),
        ListTile(
          leading: const Icon(Icons.date_range),
          title: Text(tr('إقفال حتى تاريخ: $_selected', 'Close until date: $_selected')),
          trailing: const Icon(Icons.edit_calendar),
          onTap: () async {
            final d = await showDatePicker(
              context: context,
              initialDate: DateTime.tryParse(_selected) ?? DateTime.now(),
              firstDate: DateTime(2020),
              lastDate: DateTime(2100),
            );
            if (d != null) {
              setState(() => _selected = d.toString().split(' ').first);
            }
          },
        ),
        const SizedBox(height: 12),
        ElevatedButton.icon(
          onPressed: () => widget.onClose(_selected),
          icon: const Icon(Icons.lock),
          label: Text(tr('اعتماد الإقفال', 'Confirm closing')),
        ),
      ]),
    );
  }
}

// ═════════════════════════ تقارير مفصلة ═════════════════════════

class ReportsPage extends StatefulWidget {
  final String shopName;
  final List<Map<String, dynamic>> accounts;
  final List<Map<String, dynamic>> items;
  final List<Map<String, dynamic>> invoices;

  const ReportsPage({
    super.key,
    required this.shopName,
    required this.accounts,
    required this.items,
    required this.invoices,
  });

  @override
  State<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends State<ReportsPage> {
  late final TextEditingController _fromCtrl;
  late final TextEditingController _toCtrl;
  String _account = '';
  int _item = 0;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _fromCtrl = TextEditingController(
        text: DateTime(now.year, now.month, 1).toString().split(' ').first);
    _toCtrl = TextEditingController(text: _today());
  }

  String _accName(String code) {
    final i = widget.accounts.indexWhere((a) => a['code'] == code);
    return i == -1 ? code : widget.accounts[i]['name'].toString();
  }

  String _itemName(int id) {
    final i = widget.items.indexWhere((x) => (x['id'] as num).toInt() == id);
    return i == -1 ? 'صنف محذوف' : widget.items[i]['name'].toString();
  }

  List<Map<String, dynamic>> get _filtered {
    return widget.invoices.where((inv) {
      final d = inv['date']?.toString() ?? '';
      if (d.compareTo(_fromCtrl.text) < 0 || d.compareTo(_toCtrl.text) > 0)
        return false;
      if (_account.isNotEmpty && inv['accountCode']?.toString() != _account)
        return false;
      if (_item != 0 &&
          !(inv['lines'] as List)
              .any((l) => (l['itemId'] as num).toInt() == _item)) {
        return false;
      }
      return true;
    }).toList();
  }

  Widget _chip(String label, double v) => Card(
        child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(children: [
              Text(label, style: const TextStyle(fontSize: 12)),
              Text(v.toStringAsFixed(2),
                  style: const TextStyle(fontWeight: FontWeight.bold)),
            ])),
      );

  @override
  Widget build(BuildContext context) {
    final list = _filtered;
    final byType = <String, double>{};
    var profit = 0.0;
    final perItem = <int, List<double>>{};
    for (final inv in list) {
      final t = inv['type'].toString();
      byType[t] = (byType[t] ?? 0) + _n(inv['total']);
      profit += _n(inv['profit']);
      if (t == 'PURCHASE' || t == 'PURCHASE_RETURN') continue; // أصناف المبيعات فقط
      final sign = t == 'SALE_RETURN' ? -1.0 : 1.0;
      for (final l in (inv['lines'] as List)) {
        final iid = (l['itemId'] as num).toInt();
        perItem.putIfAbsent(iid, () => [0, 0, 0]); // كمية، مبلغ، ربح
        perItem[iid]![0] += sign * _n(l['qty']);
        perItem[iid]![1] += sign * _n(l['qty']) * _n(l['price']);
        perItem[iid]![2] +=
            sign * _n(l['qty']) * (_n(l['price']) - _n(l['cost'] ?? 0));
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(tr('تقارير مفصلة', 'Detailed reports')),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.picture_as_pdf),
            onPressed: () async {
              final rows = <List<String>>[
                [tr('النوع', 'Type'), tr('الإجمالي', 'Total')],
                ...byType.entries.map(
                    (e) => [invTypeLabel(e.key), e.value.toStringAsFixed(2)]),
                [tr('صافي الربح', 'Net profit'), profit.toStringAsFixed(2)],
              ];
              final bytes = await ExportService.simplePdf(
                shopName: widget.shopName,
                title: tr('تقرير ${_fromCtrl.text} → ${_toCtrl.text}', 'Report ${_fromCtrl.text} → ${_toCtrl.text}'),
                subtitle: tr('عدد الفواتير: ${list.length}', 'Invoices: ${list.length}'),
                headers: [tr('النوع', 'Type'), tr('الإجمالي', 'Total')],
                rows: rows,
              );
              await ExportService.sharePdf(bytes, 'report.pdf');
            },
          ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Row(children: [
          Expanded(
              child: TextField(
                  controller: _fromCtrl,
                  decoration:
                      InputDecoration(labelText: tr('من', 'From'), isDense: true),
                  onChanged: (_) => setState(() {}))),
          const SizedBox(width: 8),
          Expanded(
              child: TextField(
                  controller: _toCtrl,
                  decoration:
                      InputDecoration(labelText: tr('إلى', 'To'), isDense: true),
                  onChanged: (_) => setState(() {}))),
        ]),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          initialValue: _account,
          isExpanded: true,
          items: [
            DropdownMenuItem(
                value: '', child: Text(tr('كل الزبائن/الموردين', 'All customers/suppliers'))),
            ...widget.accounts.map((a) => DropdownMenuItem(
                value: a['code'].toString(),
                child: Text('${a['code']} - ${a['name']}'))),
          ],
          onChanged: (v) => setState(() => _account = v!),
          decoration: InputDecoration(
              labelText: tr('الزبون / المورد', 'Customer / supplier'), isDense: true),
        ),
        DropdownButtonFormField<int>(
          initialValue: _item,
          isExpanded: true,
          items: [
            DropdownMenuItem(value: 0, child: Text(tr('كل الأصناف', 'All items'))),
            ...widget.items.map((it) => DropdownMenuItem(
                value: (it['id'] as num).toInt(),
                child: Text(it['name'].toString()))),
          ],
          onChanged: (v) => setState(() => _item = v!),
          decoration: InputDecoration(labelText: tr('الصنف', 'Item'), isDense: true),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 4, children: [
          _chip(tr('عدد الفواتير', 'Number of invoices'), list.length.toDouble()),
          ...byType.entries.map((e) => _chip(invTypeLabel(e.key), e.value)),
          _chip(tr('صافي الربح', 'Net profit'), profit),
        ]),
        const SizedBox(height: 12),
        Text(tr('ملخص حسب الصنف', 'Summary by item'),
            style: TextStyle(fontWeight: FontWeight.bold)),
        ...perItem.entries.map((e) => Card(
              child: ListTile(
                dense: true,
                title: Text(_itemName(e.key)),
                subtitle: Text(
                    tr('كمية: ${_fmt(e.value[0])} | مبلغ: ${e.value[1].toStringAsFixed(2)}', 'Qty: ${_fmt(e.value[0])} | Amount: ${e.value[1].toStringAsFixed(2)}')),
                trailing: Text(tr('ربح: ${e.value[2].toStringAsFixed(2)}', 'Profit: ${e.value[2].toStringAsFixed(2)}'),
                    style: TextStyle(
                        color: e.value[2] >= 0
                            ? Colors.green.shade800
                            : Colors.red.shade800)),
              ),
            )),
        const SizedBox(height: 12),
        Text(tr('الفواتير', 'Invoices'), style: TextStyle(fontWeight: FontWeight.bold)),
        ...list.map((inv) => Card(
              child: ListTile(
                dense: true,
                title: Text(
                    '${invTypeLabel(inv['type'].toString())} #${inv['no'] ?? ''} - ${_accName(inv['accountCode']?.toString() ?? '')}'),
                subtitle:
                    Text('${inv['date']} | مدفوع: ${_fmt(_n(inv['paid']))}'),
                trailing: Text(_n(inv['total']).toStringAsFixed(2)),
              ),
            )),
      ]),
    );
  }
}
