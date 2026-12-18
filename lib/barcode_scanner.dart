import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// شاشة مسح الباركود بكاميرا الهاتف.
/// - [single] = true: تُغلق الشاشة وتعيد أول باركود (لحقل الصنف).
/// - [single] = false: تبقى مفتوحة؛ كل باركود يُمرَّر إلى [onCode]
///   الذي يعيد رسالة قصيرة تُعرض للمستخدم (للفاتورة).
class BarcodeScannerPage extends StatefulWidget {
  final String title;
  final bool single;
  final String Function(String code)? onCode;

  const BarcodeScannerPage({
    super.key,
    this.title = 'مسح الباركود',
    this.single = false,
    this.onCode,
  });

  @override
  State<BarcodeScannerPage> createState() => _BarcodeScannerPageState();
}

class _BarcodeScannerPageState extends State<BarcodeScannerPage> {
  final MobileScannerController _controller = MobileScannerController();
  String _last = '';
  DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);
  String _message = 'وجّه الكاميرا نحو الباركود';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (capture.barcodes.isEmpty) return;
    final code = capture.barcodes.first.rawValue;
    if (code == null || code.isEmpty) return;
    final now = DateTime.now();
    // تجاهل التكرار السريع لنفس الباركود
    if (code == _last && now.difference(_lastAt).inMilliseconds < 1500) return;
    _last = code;
    _lastAt = now;
    if (widget.single) {
      Navigator.pop(context, code);
      return;
    }
    final msg = widget.onCode?.call(code) ?? code;
    setState(() => _message = msg);
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.title),
          actions: [
            IconButton(
              tooltip: 'الفلاش',
              icon: const Icon(Icons.flashlight_on),
              onPressed: () => _controller.toggleTorch(),
            ),
          ],
        ),
        body: Stack(
          children: [
            MobileScanner(controller: _controller, onDetect: _onDetect),
            Align(
              alignment: Alignment.bottomCenter,
              child: Container(
                width: double.infinity,
                color: Colors.black87,
                padding: const EdgeInsets.all(16),
                child: Text(
                  _message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
