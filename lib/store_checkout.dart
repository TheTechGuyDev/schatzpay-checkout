import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'config.dart';

// ---------------------------------------------------------------------
// Web store checkout: SchatzWallet account + PIN -> code in SchatzApp ->
// paid -> receipt (kept in this browser too).
// ---------------------------------------------------------------------

const _brand = Color(0xFF5B21D6);
const _ink = Color(0xFF16112B);
const _soft = Color(0xFF6B6680);
const _line = Color(0xFFE3DEF0);
const _tint = Color(0xFFF1ECFC);
const _green = Color(0xFF16A34A);

String storeMoney(num v, String currency) {
  const symbols = {'NGN': '₦', 'EUR': '€', 'USD': '\$', 'GBP': '£', 'CAD': 'C\$'};
  final cur = currency.toUpperCase();
  final parts = v.toStringAsFixed(2).split('.');
  final whole =
      parts[0].replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  final sym = symbols[cur];
  return sym != null ? '$sym$whole.${parts[1]}' : '$cur $whole.${parts[1]}';
}

Future<Map<String, dynamic>> _post(String path, Map body) async {
  try {
    final r = await http
        .post(Uri.parse('$apiBase$path'),
            headers: {
              'apikey': supabaseAnonKey,
              'Authorization': 'Bearer $supabaseAnonKey',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(body))
        .timeout(const Duration(seconds: 40));
    final d = jsonDecode(r.body);
    if (d is Map<String, dynamic>) return d;
  } catch (_) {}
  return {'success': false, 'message': 'Check your internet connection and try again.'};
}

/// Opens checkout for a cart. Returns when the customer leaves it.
Future<void> openStoreCheckout(BuildContext context,
    {required String slug,
    required String business,
    required List<Map<String, dynamic>> items,
    required num total,
    required String currency}) {
  return Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => StoreCheckoutPage(
        slug: slug, business: business, items: items, total: total, currency: currency),
  ));
}

enum _Step { choose, account, code, done }

class StoreCheckoutPage extends StatefulWidget {
  const StoreCheckoutPage({
    super.key,
    required this.slug,
    required this.business,
    required this.items,
    required this.total,
    required this.currency,
  });
  final String slug;
  final String business;
  final List<Map<String, dynamic>> items; // {product_id, qty}
  final num total;
  final String currency;

  @override
  State<StoreCheckoutPage> createState() => _StoreCheckoutPageState();
}

class _StoreCheckoutPageState extends State<StoreCheckoutPage> {
  _Step _step = _Step.choose;
  String? _orderCode;
  String? _approvalId;
  String? _payer;
  String? _error;
  bool _busy = false;
  bool _showPin = false;
  Map<String, dynamic>? _receipt;
  int _resendIn = 0;
  Timer? _timer;

  final _account = TextEditingController();
  final _pin = TextEditingController();
  final _otp = TextEditingController();
  final _otpFocus = FocusNode();

  bool get _accountOk =>
      RegExp(r'^SFZ[0-9A-Z]{4,11}$').hasMatch(_account.text.trim().toUpperCase());

  @override
  void initState() {
    super.initState();
    for (final c in [_account, _pin, _otp]) {
      c.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<bool> _ensureOrder() async {
    if (_orderCode != null) return true;
    final r = await _post('/store/${widget.slug}/order', {'items': widget.items});
    if (r['success'] == true && r['code'] != null) {
      _orderCode = '${r['code']}';
      return true;
    }
    setState(() => _error = '${r['message'] ?? 'Could not start checkout'}');
    return false;
  }

  Future<void> _start() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    if (!await _ensureOrder()) {
      setState(() => _busy = false);
      return;
    }
    final r = await _post('/store/order/$_orderCode/web/start', {
      'account': _account.text.trim().toUpperCase(),
      'pin': _pin.text.trim(),
    });
    if (!mounted) return;
    if (r['success'] == true && r['paid'] == true) {
      _finish(Map<String, dynamic>.from(r['receipt'] as Map));
      return;
    }
    if (r['success'] == true) {
      setState(() {
        _approvalId = '${r['approval_id']}';
        _payer = '${r['name'] ?? ''}';
        _step = _Step.code;
        _busy = false;
        _otp.clear();
      });
      _countdown();
      Future.delayed(const Duration(milliseconds: 200), () => _otpFocus.requestFocus());
    } else {
      setState(() {
        _busy = false;
        _error = '${r['message'] ?? 'Something went wrong'}';
      });
    }
  }

  void _countdown() {
    _timer?.cancel();
    setState(() => _resendIn = 45);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => _resendIn = _resendIn > 0 ? _resendIn - 1 : 0);
      if (_resendIn == 0) t.cancel();
    });
  }

  Future<void> _confirm() async {
    if (_busy || _otp.text.length != 6) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await _post('/store/order/$_orderCode/web/confirm',
        {'approval_id': _approvalId, 'code': _otp.text});
    if (!mounted) return;
    if (r['success'] == true && r['receipt'] is Map) {
      _finish(Map<String, dynamic>.from(r['receipt'] as Map));
    } else {
      setState(() {
        _busy = false;
        _error = '${r['message'] ?? 'Something went wrong'}';
      });
    }
  }

  void _finish(Map<String, dynamic> receipt) {
    // Backup in this browser, in case the page is closed by mistake.
    try {
      final store = web.window.localStorage;
      final old = store.getItem('schatz_receipts');
      final list = <dynamic>[];
      if (old != null) list.addAll(jsonDecode(old) as List);
      list.removeWhere((x) => x is Map && x['reference'] == receipt['reference']);
      list.insert(0, receipt);
      store.setItem('schatz_receipts', jsonEncode(list.take(20).toList()));
    } catch (_) {}
    setState(() {
      _receipt = receipt;
      _step = _Step.done;
      _busy = false;
    });
  }

  // ------------------------------- UI -------------------------------
  Widget _merchantRow() => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: _tint, borderRadius: BorderRadius.circular(18)),
        child: Row(children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
            child: const Icon(Icons.storefront_rounded, color: _brand),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Row(children: [
              Flexible(
                child: Text(widget.business,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _ink, fontWeight: FontWeight.w700, fontSize: 16)),
              ),
              const SizedBox(width: 4),
              const Icon(Icons.verified_rounded, color: Color(0xFF3B82F6), size: 18),
            ]),
          ),
          Text(storeMoney(widget.total, widget.currency),
              style: const TextStyle(color: _brand, fontWeight: FontWeight.w800, fontSize: 18)),
        ]),
      );

  Widget _field(TextEditingController c, String hint, IconData icon,
      {bool obscure = false, Widget? suffix, List<TextInputFormatter>? fmt, TextInputType? type}) {
    return TextField(
      controller: c,
      obscureText: obscure,
      keyboardType: type,
      inputFormatters: fmt,
      textCapitalization: TextCapitalization.characters,
      style: const TextStyle(color: _ink, fontSize: 17, fontWeight: FontWeight.w600),
      decoration: InputDecoration(
        prefixIcon: Icon(icon, color: _brand),
        suffixIcon: suffix,
        hintText: hint,
        hintStyle: const TextStyle(color: Color(0xFFB0AABF)),
        contentPadding: const EdgeInsets.symmetric(vertical: 18),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: _line, width: 1.5)),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: _brand, width: 2)),
      ),
    );
  }

  Widget _primary(String label, VoidCallback? onTap, {IconData? icon}) => SizedBox(
        width: double.infinity,
        height: 56,
        child: ElevatedButton(
          onPressed: _busy ? null : onTap,
          style: ElevatedButton.styleFrom(
            backgroundColor: _brand,
            foregroundColor: Colors.white,
            disabledBackgroundColor: _brand.withValues(alpha: 0.45),
            disabledForegroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          ),
          child: _busy
              ? const SizedBox(
                  width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
              : Row(mainAxisSize: MainAxisSize.min, children: [
                  if (icon != null) ...[Icon(icon), const SizedBox(width: 8)],
                  Text(label, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                ]),
        ),
      );

  Widget _choose() => Column(mainAxisSize: MainAxisSize.min, children: [
        _merchantRow(),
        const SizedBox(height: 22),
        const Text('How would you like to pay?',
            style: TextStyle(color: _ink, fontSize: 20, fontWeight: FontWeight.w800)),
        const SizedBox(height: 18),
        _primary('Continue on SchatzApp', () {
          final cart = widget.items.map((e) => '${e['product_id']}:${e['qty']}').join(',');
          web.window.location.href =
              '$appWebUrl?store=${Uri.encodeComponent(widget.slug)}&cart=${Uri.encodeComponent(cart)}';
        }, icon: Icons.phone_iphone_rounded),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          height: 56,
          child: OutlinedButton.icon(
            onPressed: () => setState(() => _step = _Step.account),
            icon: const Icon(Icons.language_rounded),
            label: const Text('Continue on web', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            style: OutlinedButton.styleFrom(
              foregroundColor: _brand,
              side: const BorderSide(color: _brand, width: 2),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            ),
          ),
        ),
      ]);

  Widget _accountStep() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        _back(() => setState(() => _step = _Step.choose)),
        _merchantRow(),
        const SizedBox(height: 20),
        const Text('Enter Your SchatzWallet Account',
            textAlign: TextAlign.center, style: TextStyle(color: _ink, fontSize: 22, fontWeight: FontWeight.w800)),
        const SizedBox(height: 16),
        _field(_account, 'SFZ0000000000', Icons.person_rounded,
            fmt: [FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]')), LengthLimitingTextInputFormatter(14)]),
        const SizedBox(height: 16),
        const Text('Enter Your SchatzWallet PIN', style: TextStyle(color: _ink, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        _field(_pin, '••••••', Icons.lock_rounded,
            obscure: !_showPin,
            type: TextInputType.number,
            fmt: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
            suffix: IconButton(
              icon: Icon(_showPin ? Icons.visibility_rounded : Icons.visibility_off_rounded, color: _soft),
              onPressed: () => setState(() => _showPin = !_showPin),
            )),
        const SizedBox(height: 20),
        _primary('Continue', _accountOk && _pin.text.length >= 4 ? _start : null, icon: Icons.arrow_forward_rounded),
      ]);

  Widget _codeStep() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        _back(() => setState(() => _step = _Step.account)),
        _merchantRow(),
        const SizedBox(height: 20),
        const Icon(Icons.phone_iphone_rounded, color: _brand, size: 40),
        const SizedBox(height: 8),
        Text('Enter the code shown in SchatzApp${(_payer ?? '').isNotEmpty ? ', $_payer' : ''}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: _ink, fontSize: 19, fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        const Text('Open SchatzApp on your phone. A 6-digit code is waiting there.',
            textAlign: TextAlign.center, style: TextStyle(color: _soft)),
        const SizedBox(height: 18),
        TextField(
          controller: _otp,
          focusNode: _otpFocus,
          textAlign: TextAlign.center,
          keyboardType: TextInputType.number,
          autofillHints: const [AutofillHints.oneTimeCode],
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
          onChanged: (v) {
            if (v.length == 6) _confirm();
          },
          style: const TextStyle(fontSize: 30, letterSpacing: 14, fontWeight: FontWeight.w800, color: _ink),
          decoration: InputDecoration(
            hintText: '······',
            enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: _line, width: 1.5)),
            focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: _brand, width: 2)),
          ),
        ),
        const SizedBox(height: 16),
        _primary('Pay ${storeMoney(widget.total, widget.currency)}', _otp.text.length == 6 ? _confirm : null),
        const SizedBox(height: 8),
        TextButton(
          onPressed: _resendIn > 0 || _busy ? null : _start,
          child: Text(_resendIn > 0 ? 'Resend code in ${_resendIn}s' : 'Resend code'),
        ),
      ]);

  Widget _back(VoidCallback onTap) => Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: _busy ? null : onTap,
          icon: const Icon(Icons.arrow_back_rounded, color: _soft),
          label: const Text('Back', style: TextStyle(color: _soft, fontSize: 16)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (_step == _Step.done && _receipt != null) return ReceiptView(receipt: _receipt!);
    return Scaffold(
      backgroundColor: const Color(0xFF4A1FC4),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(children: [
                const SizedBox(height: 6),
                const Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(Icons.bolt_rounded, color: Colors.white, size: 30),
                  SizedBox(width: 6),
                  Text('SchatzPay', style: TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800)),
                ]),
                const Text('Pay Securely. Effortlessly.', style: TextStyle(color: Colors.white70, fontSize: 15)),
                const SizedBox(height: 22),
                Container(
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(28)),
                  child: Column(children: [
                    switch (_step) {
                      _Step.choose => _choose(),
                      _Step.account => _accountStep(),
                      _Step.code => _codeStep(),
                      _Step.done => const SizedBox.shrink(),
                    },
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFDC2626))),
                    ],
                    const SizedBox(height: 14),
                    const Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(Icons.verified_user_rounded, color: _green, size: 18),
                      SizedBox(width: 6),
                      Text('Your information is secure and encrypted', style: TextStyle(color: _soft, fontSize: 13)),
                    ]),
                  ]),
                ),
                const SizedBox(height: 16),
                const Text('Powered by SchatzPay', style: TextStyle(color: Colors.white70)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------
// Receipt
// ---------------------------------------------------------------------
class ReceiptView extends StatelessWidget {
  const ReceiptView({super.key, required this.receipt});
  final Map<String, dynamic> receipt;

  String get _cur => '${receipt['currency'] ?? 'NGN'}';

  DateTime? get _paidAt => DateTime.tryParse('${receipt['paid_at'] ?? ''}')?.toLocal();

  String _date(DateTime d) {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${m[d.month - 1]} ${d.year}';
  }

  String _time(DateTime d) {
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
  }

  String _text() {
    final at = _paidAt;
    final b = StringBuffer()
      ..writeln('PAYMENT RECEIPT · SchatzPay')
      ..writeln('Business: ${receipt['business_name']}')
      ..writeln('Order ref: ${receipt['reference']}');
    if (at != null) b.writeln('Date: ${_date(at)}, ${_time(at)}');
    for (final it in (receipt['items'] as List?) ?? const []) {
      final m = it as Map;
      b.writeln('${m['qty']} × ${m['name']}  ${storeMoney(((m['price'] as num?) ?? 0) * ((m['qty'] as num?) ?? 1), _cur)}');
    }
    b
      ..writeln('Total paid: ${storeMoney((receipt['total'] as num?) ?? 0, _cur)}')
      ..write('Paid with SchatzWallet');
    return b.toString();
  }

  Future<void> _share(BuildContext context) async {
    final text = _text();
    try {
      await web.window.navigator.share(web.ShareData(title: 'Receipt ${receipt['reference']}', text: text)).toDart;
      return;
    } catch (_) {}
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Receipt copied. Paste it where you want to share it.')));
    }
  }

  Widget _kv(String k, String v, {bool bold = false, Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(k, style: const TextStyle(color: _soft, fontSize: 13.5)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(v,
                textAlign: TextAlign.right,
                style: TextStyle(
                    color: color ?? _ink, fontSize: 13.5, fontWeight: bold ? FontWeight.w800 : FontWeight.w600)),
          ),
        ]),
      );

  Widget _section(String title, List<Widget> children) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFFFAF8FE),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _line),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title.toUpperCase(),
              style: const TextStyle(color: _brand, fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: 1)),
          const SizedBox(height: 6),
          ...children,
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final at = _paidAt;
    final items = (receipt['items'] as List?) ?? const [];
    final count = items.fold<int>(0, (a, x) => a + (((x as Map)['qty'] as num?)?.toInt() ?? 1));
    return Scaffold(
      backgroundColor: const Color(0xFF4A1FC4),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(18),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(children: [
                Container(
                  padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(26)),
                  child: Column(children: [
                    Row(children: [
                      const Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('PAYMENT RECEIPT',
                              style: TextStyle(color: _ink, fontWeight: FontWeight.w900, fontSize: 17, letterSpacing: .5)),
                          Text('SchatzPay · Catalogue order', style: TextStyle(color: _soft, fontSize: 12.5)),
                        ]),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                            color: _green.withValues(alpha: .12), borderRadius: BorderRadius.circular(20)),
                        child: const Text('PAID',
                            style: TextStyle(color: _green, fontWeight: FontWeight.w800, fontSize: 12)),
                      ),
                    ]),
                    const SizedBox(height: 16),
                    const Icon(Icons.check_circle_rounded, color: _green, size: 46),
                    const SizedBox(height: 6),
                    Text(storeMoney((receipt['total'] as num?) ?? 0, _cur),
                        style: const TextStyle(color: _ink, fontSize: 32, fontWeight: FontWeight.w900)),
                    Text('$count item${count == 1 ? '' : 's'} · Paid with SchatzWallet',
                        style: const TextStyle(color: _soft, fontSize: 13)),
                    _section('Business', [
                      Text('${receipt['business_name'] ?? ''}',
                          style: const TextStyle(color: _ink, fontWeight: FontWeight.w800, fontSize: 15)),
                      if ('${receipt['business_address'] ?? ''}'.isNotEmpty)
                        Text('${receipt['business_address']}', style: const TextStyle(color: _soft, fontSize: 13)),
                      if ('${receipt['business_email'] ?? ''}'.isNotEmpty)
                        Text('${receipt['business_email']}', style: const TextStyle(color: _soft, fontSize: 13)),
                    ]),
                    _section('Customer', [
                      _kv('Name', '${receipt['customer_name'] ?? ''}'),
                      _kv('SchatzWallet', '${receipt['customer_account'] ?? ''}'),
                    ]),
                    _section('Items', [
                      for (final it in items)
                        _kv('${(it as Map)['qty']} × ${it['name']}',
                            storeMoney(((it['price'] as num?) ?? 0) * ((it['qty'] as num?) ?? 1), _cur)),
                      const Divider(color: _line),
                      _kv('Total paid', storeMoney((receipt['total'] as num?) ?? 0, _cur), bold: true, color: _brand),
                    ]),
                    _section('Payment', [
                      _kv('Order ref', '${receipt['reference'] ?? ''}'),
                      if (at != null) _kv('Date', _date(at)),
                      if (at != null) _kv('Time', _time(at)),
                      _kv('Method', 'SchatzWallet'),
                      _kv('Status', 'Verified', color: _green),
                    ]),
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFF7E6),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0xFFF5C26B)),
                      ),
                      child: const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Icon(Icons.warning_amber_rounded, color: Color(0xFFB45309)),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                              'Share or download this receipt before you leave this page, so you don\'t lose your order receipt. '
                              'A copy is also kept in this browser, but it can be cleared.',
                              style: TextStyle(color: Color(0xFF92400E), fontSize: 13, height: 1.35)),
                        ),
                      ]),
                    ),
                    const SizedBox(height: 14),
                    Row(children: [
                      Expanded(
                        child: SizedBox(
                          height: 50,
                          child: ElevatedButton.icon(
                            onPressed: () => _share(context),
                            icon: const Icon(Icons.ios_share_rounded),
                            label: const Text('Share receipt'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _brand,
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SizedBox(
                          height: 50,
                          child: OutlinedButton.icon(
                            // The browser's print dialog has "Save as PDF".
                            onPressed: () => web.window.print(),
                            icon: const Icon(Icons.download_rounded),
                            label: const Text('Download'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: _brand,
                              side: const BorderSide(color: _brand, width: 1.5),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                            ),
                          ),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 10),
                    const Text('Thank you for your purchase! Electronically generated receipt.',
                        textAlign: TextAlign.center, style: TextStyle(color: _soft, fontSize: 12)),
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
