import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;

import 'config.dart';
import 'store.dart';

// ---------------------------------------------------------------------
// SchatzPay checkout (checkout.schatzpay.com/?p=<code>)
// ---------------------------------------------------------------------

const _deep = Color(0xFF3F14B8);
const _brand = Color(0xFF5B21D6);
const _ink = Color(0xFF16112B);
const _soft = Color(0xFF6B6680);
const _line = Color(0xFFE3DEF0);
const _green = Color(0xFF16A34A);
const _tint = Color(0xFFF1ECFC);

void main() => runApp(const CheckoutApp());

/// checkout.schatzpay.com/store/<slug>  public store
/// checkout.schatzpay.com/call/<code>   call link, continues in SchatzApp
/// anything else                        payment checkout (?p=<code>)
Widget _home() {
  final seg = Uri.base.pathSegments.where((e) => e.isNotEmpty).toList();
  if (seg.length >= 2 && seg[0] == 'store') return StorePage(slug: seg[1].toLowerCase());
  if (seg.length >= 2 && seg[0] == 'call') return CallLinkPage(code: seg[1].toUpperCase());
  return const CheckoutPage();
}

class CheckoutApp extends StatelessWidget {
  const CheckoutApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'SchatzPay - Pay Securely',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: _brand, primary: _brand),
          useMaterial3: true,
          scaffoldBackgroundColor: const Color(0xFF4A1FC4),
          textSelectionTheme: const TextSelectionThemeData(cursorColor: _brand),
        ),
        home: _home(),
      );
}

// ---------------------------------------------------------------------
// API
// ---------------------------------------------------------------------
class Api {
  static Map<String, String> get _h => {
        'apikey': supabaseAnonKey,
        'Authorization': 'Bearer $supabaseAnonKey',
        'Content-Type': 'application/json',
      };

  static Future<Map<String, dynamic>> get(String path) async {
    try {
      final r = await http.get(Uri.parse('$apiBase$path'), headers: _h)
          .timeout(const Duration(seconds: 25));
      return _decode(r);
    } catch (_) {
      return {'success': false, 'message': 'Check your internet connection and try again.'};
    }
  }

  static Future<Map<String, dynamic>> post(String path, Map body) async {
    try {
      final r = await http
          .post(Uri.parse('$apiBase$path'), headers: _h, body: jsonEncode(body))
          .timeout(const Duration(seconds: 40));
      return _decode(r);
    } catch (_) {
      return {'success': false, 'message': 'Check your internet connection and try again.'};
    }
  }

  static Map<String, dynamic> _decode(http.Response r) {
    try {
      final d = jsonDecode(r.body);
      if (d is Map<String, dynamic>) return d;
    } catch (_) {}
    return {'success': false, 'message': 'Something went wrong. Please try again.'};
  }
}

String naira(num v) => money(v, 'NGN');

/// Amount in the currency the merchant set (₦, €, \$, £ ...).
String money(num v, String currency) {
  const symbols = {
    'NGN': '₦', 'EUR': '€', 'USD': '\$', 'GBP': '£', 'GHS': 'GH₵', 'KES': 'KSh ',
    'ZAR': 'R ', 'CAD': 'CA\$', 'AUD': 'A\$', 'JPY': '¥', 'CNY': 'CN¥', 'INR': '₹',
  };
  final cur = currency.toUpperCase();
  final s = v.toStringAsFixed(2);
  final parts = s.split('.');
  final whole = parts[0].replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  final sym = symbols[cur];
  return sym != null ? '$sym$whole.${parts[1]}' : '$cur $whole.${parts[1]}';
}

// ---------------------------------------------------------------------
// Page
// ---------------------------------------------------------------------
enum Step { loading, notFound, choose, webAccount, webCode, appAccount, appWaiting, done }

class CheckoutPage extends StatefulWidget {
  const CheckoutPage({super.key});

  @override
  State<CheckoutPage> createState() => _CheckoutPageState();
}

class _CheckoutPageState extends State<CheckoutPage> {
  final String _code = Uri.base.queryParameters['p'] ?? '';
  Step _step = Step.loading;
  Map<String, dynamic>? _pay;
  String? _error;
  bool _busy = false;

  final _account = TextEditingController();
  final _pin = TextEditingController();
  final _otp = TextEditingController();
  final _otpFocus = FocusNode();
  bool _showPin = false;
  String? _approvalId;
  String? _payerName;
  int _resendIn = 0;
  Timer? _resendTimer;
  Timer? _poll;
  int _redirectIn = 0;
  Timer? _redirectTimer;

  Map<String, dynamic> get _merchant =>
      Map<String, dynamic>.from((_pay?['merchant'] as Map?) ?? const {});

  bool get _accountOk =>
      RegExp(r'^SFZ[0-9A-Z]{4,11}$').hasMatch(_account.text.trim().toUpperCase());

  @override
  void initState() {
    super.initState();
    for (final c in [_account, _pin, _otp]) {
      c.addListener(() => setState(() {}));
    }
    _load();
  }

  @override
  void dispose() {
    _resendTimer?.cancel();
    _poll?.cancel();
    _redirectTimer?.cancel();
    super.dispose();
  }

  // Preview the pages without a real payment: ?p=demo (code 123456).
  bool get _demo => _code == 'demo';

  Map<String, dynamic> get _demoPayment => {
        'code': 'demo',
        'reference': 'SPY-DEMO1001',
        'amount': 12500,
        'description': 'Domain',
        'status': 'pending',
        'merchant': {'name': 'Hostinger INC', 'verified': true, 'logo_url': null},
        'redirect_url': null,
        'cancel_url': null,
      };

  Future<Map<String, dynamic>> _call(String path, [Map? body]) async {
    if (!_demo) return body == null ? Api.get(path) : Api.post(path, body);
    await Future.delayed(const Duration(milliseconds: 700));
    if (path.endsWith('/web/start')) {
      return body!['pin'] == '000000'
          ? {'success': false, 'message': 'Wrong PIN. 4 tries left.'}
          : {'success': true, 'approval_id': 'demo', 'name': 'Temidayo H.'};
    }
    if (path.endsWith('/web/confirm')) {
      if (body!['code'] != '123456') return {'success': false, 'message': 'Wrong code. 4 tries left.'};
      _pay = {..._demoPayment, 'status': 'success'};
      return {'success': true};
    }
    if (path.endsWith('/app/request')) return {'success': true, 'name': 'Temidayo H.'};
    if (path.endsWith('/status')) {
      _pay = {..._demoPayment, 'status': 'success'};
      return {'success': true, 'status': 'success'};
    }
    return {'success': true, 'payment': _pay ?? _demoPayment};
  }

  Future<void> _load() async {
    if (_demo) {
      final r = await _call('/checkout/demo');
      if (!mounted) return;
      setState(() {
        _pay = Map<String, dynamic>.from(r['payment'] as Map);
        _step = Step.choose;
      });
      return;
    }
    if (!RegExp(r'^sp_[0-9a-f]{24}$').hasMatch(_code)) {
      setState(() => _step = Step.notFound);
      return;
    }
    final r = await _call('/checkout/$_code');
    if (!mounted) return;
    if (r['success'] != true) {
      setState(() {
        _step = Step.notFound;
        _error = '${r['message'] ?? ''}';
      });
      return;
    }
    setState(() {
      _pay = Map<String, dynamic>.from(r['payment'] as Map);
      _step = _pay!['status'] == 'pending' ? Step.choose : Step.done;
    });
    if (_step == Step.done) _startRedirect();
  }

  void _fail(Map r) => setState(() {
        _error = '${r['message'] ?? 'Something went wrong. Please try again.'}';
        _busy = false;
      });

  // ---------- web: account + PIN, then code ----------
  Future<void> _webStart({bool resend = false}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await _call('/checkout/$_code/web/start', {
      'account': _account.text.trim().toUpperCase(),
      'pin': _pin.text.trim(),
    });
    if (!mounted) return;
    if (r['success'] != true) return _fail(r);
    setState(() {
      _approvalId = '${r['approval_id']}';
      _payerName = '${r['name'] ?? ''}';
      _busy = false;
      _otp.clear();
      _step = Step.webCode;
    });
    _startResendTimer();
    Future.delayed(const Duration(milliseconds: 200), () => _otpFocus.requestFocus());
    if (resend && mounted) _toast('A new code has been sent to your SchatzApp');
  }

  void _startResendTimer() {
    _resendTimer?.cancel();
    setState(() => _resendIn = 45);
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => _resendIn = _resendIn > 0 ? _resendIn - 1 : 0);
      if (_resendIn == 0) t.cancel();
    });
  }

  Future<void> _webConfirm() async {
    if (_otp.text.length != 6) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await _call('/checkout/$_code/web/confirm', {
      'approval_id': _approvalId,
      'code': _otp.text,
    });
    if (!mounted) return;
    if (r['success'] != true) {
      _otp.clear();
      return _fail(r);
    }
    await _reloadAndFinish();
  }

  // ---------- app: account, then approve in SchatzApp ----------
  Future<void> _appRequest() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await _call('/checkout/$_code/app/request', {
      'account': _account.text.trim().toUpperCase(),
    });
    if (!mounted) return;
    if (r['success'] != true) return _fail(r);
    setState(() {
      _payerName = '${r['name'] ?? ''}';
      _busy = false;
      _step = Step.appWaiting;
    });
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) async {
      final s = await _call('/checkout/$_code/status');
      if (!mounted) return;
      final st = '${s['status'] ?? ''}';
      if (st.isNotEmpty && st != 'pending') {
        _poll?.cancel();
        await _reloadAndFinish();
      }
    });
  }

  Future<void> _reloadAndFinish() async {
    final r = await _call('/checkout/$_code');
    if (!mounted) return;
    setState(() {
      if (r['success'] == true) _pay = Map<String, dynamic>.from(r['payment'] as Map);
      _busy = false;
      _step = Step.done;
    });
    _startRedirect();
  }

  void _startRedirect() {
    final url = _pay?['redirect_url'];
    if (_pay?['status'] != 'success' || url == null) return;
    setState(() => _redirectIn = 6);
    _redirectTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => _redirectIn--);
      if (_redirectIn <= 0) {
        t.cancel();
        _go('$url');
      }
    });
  }

  void _go(String url) => web.window.location.assign(url);

  void _toast(String t) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(t), backgroundColor: _brand));

  void _back(Step to) {
    _poll?.cancel();
    setState(() {
      _error = null;
      _busy = false;
      _step = to;
    });
  }

  // -------------------------------------------------------------------
  // UI
  // -------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 700;
    return Scaffold(
      body: Stack(children: [
        Positioned.fill(
          child: Image.asset('assets/skyline.jpg', fit: BoxFit.cover, alignment: Alignment.bottomCenter),
        ),
        SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(horizontal: wide ? 24 : 16, vertical: wide ? 32 : 18),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  _brandHeader(),
                  const SizedBox(height: 20),
                  _card(),
                  const SizedBox(height: 18),
                  _footer(),
                ]),
              ),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _brandHeader() => Column(children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          Image.asset('assets/logo.png', width: 42, height: 42),
          const SizedBox(width: 10),
          const Text('SchatzPay',
              style: TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800)),
        ]),
        const SizedBox(height: 4),
        Text('Pay Securely. Effortlessly.',
            style: TextStyle(color: Colors.white.withValues(alpha: 0.85), fontSize: 15)),
      ]);

  Widget _footer() => Column(children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          Text('Powered by ', style: TextStyle(color: Colors.white.withValues(alpha: 0.85), fontSize: 13)),
          Image.asset('assets/logo.png', width: 18, height: 18),
          const SizedBox(width: 4),
          const Text('SchatzPay',
              style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w800)),
        ]),
        const SizedBox(height: 4),
        Text('A Product of Schatz Groups',
            style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 12)),
      ]);

  Widget _card() => Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(24, 26, 24, 24),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(26),
          boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 30, offset: Offset(0, 12))],
        ),
        child: AnimatedSize(
          duration: const Duration(milliseconds: 220),
          child: switch (_step) {
            Step.loading => const Padding(
                padding: EdgeInsets.all(40),
                child: Center(child: CircularProgressIndicator(color: _brand)),
              ),
            Step.notFound => _notFound(),
            Step.choose => _choose(),
            Step.webAccount => _webAccountView(),
            Step.webCode => _webCodeView(),
            Step.appAccount => _appAccountView(),
            Step.appWaiting => _appWaitingView(),
            Step.done => _doneView(),
          },
        ),
      );

  // ---------- pieces ----------
  Widget _summary() {
    final m = _merchant;
    final logo = '${m['logo_url'] ?? ''}';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: _tint, borderRadius: BorderRadius.circular(18)),
      child: Row(children: [
        Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
          clipBehavior: Clip.antiAlias,
          child: logo.startsWith('http')
              ? Image.network(logo, fit: BoxFit.cover, webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
                  errorBuilder: (_, _, _) => const Icon(Icons.storefront_rounded, color: _brand))
              : const Icon(Icons.storefront_rounded, color: _brand, size: 26),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                child: Text('${m['name'] ?? 'Merchant'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _ink, fontSize: 15.5, fontWeight: FontWeight.w800)),
              ),
              if (m['verified'] == true)
                const Padding(
                  padding: EdgeInsets.only(left: 4),
                  child: Icon(Icons.verified_rounded, color: Color(0xFF1D9BF0), size: 18),
                ),
            ]),
            if ('${_pay?['description'] ?? ''}'.isNotEmpty)
              Text('${_pay!['description']}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _soft, fontSize: 13)),
          ]),
        ),
        const SizedBox(width: 8),
        Text(money((_pay?['amount'] as num?) ?? 0, '${_pay?['currency'] ?? 'NGN'}'),
            style: const TextStyle(color: _deep, fontSize: 17, fontWeight: FontWeight.w900)),
      ]),
    );
  }

  Widget _title(String t, {String? sub}) => Column(children: [
        Text(t,
            textAlign: TextAlign.center,
            style: const TextStyle(color: _ink, fontSize: 21, fontWeight: FontWeight.w800, height: 1.25)),
        if (sub != null) ...[
          const SizedBox(height: 8),
          Text(sub, textAlign: TextAlign.center, style: const TextStyle(color: _soft, fontSize: 14, height: 1.4)),
        ],
      ]);

  Widget _button(String label, VoidCallback? onTap, {bool outline = false, IconData? icon}) {
    final enabled = onTap != null && !_busy;
    return SizedBox(
      width: double.infinity,
      height: 54,
      child: outline
          ? OutlinedButton(
              onPressed: enabled ? onTap : null,
              style: OutlinedButton.styleFrom(
                foregroundColor: _brand,
                side: const BorderSide(color: _brand, width: 1.6),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                if (icon != null) ...[Icon(icon, size: 22), const SizedBox(width: 10)],
                Text(label, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700)),
              ]),
            )
          : FilledButton(
              onPressed: enabled ? onTap : null,
              style: FilledButton.styleFrom(
                backgroundColor: _brand,
                disabledBackgroundColor: _brand.withValues(alpha: 0.45),
                foregroundColor: Colors.white,
                disabledForegroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
              child: _busy && onTap != null
                  ? const SizedBox(width: 24, height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2.6, color: Colors.white))
                  : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      if (icon != null) ...[Icon(icon, size: 22), const SizedBox(width: 10)],
                      Text(label, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700)),
                      if (icon == null) ...[const SizedBox(width: 10), const Icon(Icons.arrow_forward_rounded)],
                    ]),
            ),
    );
  }

  Widget _errorBox() => _error == null || _error!.isEmpty
      ? const SizedBox.shrink()
      : Container(
          width: double.infinity,
          margin: const EdgeInsets.only(top: 14),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: const Color(0xFFFDECEC),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(children: [
            const Icon(Icons.error_outline_rounded, color: Color(0xFFD32F2F), size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text(_error!, style: const TextStyle(color: Color(0xFFB71C1C), fontSize: 13.5))),
          ]),
        );

  Widget _secureNote(String t) => Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          const Icon(Icons.verified_user_rounded, color: _green, size: 22),
          const SizedBox(width: 8),
          Flexible(child: Text(t, style: const TextStyle(color: _ink, fontSize: 13))),
        ]),
      );

  InputDecoration _field({required Widget icon, Widget? suffix, String? hint}) => InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(color: Color(0xFFA9A4BC)),
        prefixIcon: Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: icon),
        prefixIconConstraints: const BoxConstraints(minWidth: 48),
        suffixIcon: suffix,
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.symmetric(vertical: 18),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: _line, width: 1.4)),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: _brand, width: 1.8)),
      );

  Widget _accountField({VoidCallback? onSubmit}) => TextField(
        controller: _account,
        autofocus: true,
        textCapitalization: TextCapitalization.characters,
        inputFormatters: [
          FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]')),
          LengthLimitingTextInputFormatter(14), // SFZ + 11 characters
          TextInputFormatter.withFunction((o, n) => n.copyWith(text: n.text.toUpperCase())),
        ],
        style: const TextStyle(color: _ink, fontSize: 17, fontWeight: FontWeight.w600, letterSpacing: 0.5),
        onSubmitted: (_) => onSubmit?.call(),
        decoration: _field(
          hint: 'SFZ0000000000',
          icon: const Icon(Icons.person_rounded, color: _brand, size: 26),
          suffix: _accountOk
              ? const Padding(
                  padding: EdgeInsets.only(right: 10),
                  child: Icon(Icons.check_circle_rounded, color: _green, size: 26))
              : null,
        ),
      );

  Widget _backLink(Step to) => Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: _busy ? null : () => _back(to),
          icon: const Icon(Icons.arrow_back_rounded, size: 18),
          label: const Text('Back'),
          style: TextButton.styleFrom(foregroundColor: _soft, padding: EdgeInsets.zero),
        ),
      );

  // ---------- steps ----------
  Widget _notFound() => Column(children: [
        const Icon(Icons.link_off_rounded, color: _brand, size: 52),
        const SizedBox(height: 14),
        _title('Payment link not found',
            sub: (_error?.isNotEmpty ?? false) && _error != 'Payment not found'
                ? _error
                : 'This link is not valid. Go back to the merchant and try again.'),
      ]);

  Widget _choose() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _summary(),
        const SizedBox(height: 22),
        _title('How would you like to pay?'),
        const SizedBox(height: 20),
        _button('Continue on SchatzApp', () => _back(Step.appAccount), icon: Icons.smartphone_rounded),
        const SizedBox(height: 12),
        _button('Continue on web', () => _back(Step.webAccount), outline: true, icon: Icons.language_rounded),
        _secureNote('Your information is secure and encrypted'),
        if (_pay?['cancel_url'] != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: TextButton(
              onPressed: () => _go('${_pay!['cancel_url']}'),
              style: TextButton.styleFrom(foregroundColor: _soft),
              child: const Text('Cancel and return to merchant'),
            ),
          ),
      ]);

  Widget _webAccountView() {
    final ready = _accountOk && RegExp(r'^\d{4,6}$').hasMatch(_pin.text);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _backLink(Step.choose),
      _summary(),
      const SizedBox(height: 20),
      _title('Enter Your\nSchatzWallet Account'),
      const SizedBox(height: 18),
      _accountField(),
      const SizedBox(height: 18),
      const Text('Enter Your SchatzWallet PIN',
          style: TextStyle(color: _ink, fontSize: 15, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      TextField(
        controller: _pin,
        obscureText: !_showPin,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
        style: const TextStyle(color: _ink, fontSize: 18, letterSpacing: 4),
        onSubmitted: (_) => ready ? _webStart() : null,
        decoration: _field(
          hint: '••••••',
          icon: const Icon(Icons.lock_rounded, color: _brand, size: 24),
          suffix: IconButton(
            icon: Icon(_showPin ? Icons.visibility_rounded : Icons.visibility_off_rounded, color: _soft),
            onPressed: () => setState(() => _showPin = !_showPin),
          ),
        ),
      ),
      _errorBox(),
      const SizedBox(height: 20),
      _button('Continue', ready ? _webStart : null),
      _secureNote('Your information is secure and encrypted'),
    ]);
  }

  Widget _webCodeView() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _backLink(Step.webAccount),
        Center(
          child: Container(
            width: 72,
            height: 72,
            decoration: const BoxDecoration(color: _tint, shape: BoxShape.circle),
            child: const Icon(Icons.shield_rounded, color: _brand, size: 38),
          ),
        ),
        const SizedBox(height: 16),
        _title('Enter Code from SchatzApp\nto Proceed Transfer',
            sub: 'A verification code has been sent to ${_payerName?.isNotEmpty == true ? '$_payerName\'s' : 'your'} SchatzApp account.'),
        const SizedBox(height: 22),
        _OtpBoxes(controller: _otp, focus: _otpFocus, onDone: _webConfirm),
        const SizedBox(height: 14),
        Center(
          child: TextButton.icon(
            onPressed: _resendIn > 0 || _busy ? null : () => _webStart(resend: true),
            icon: const Icon(Icons.refresh_rounded, size: 20),
            label: Text(_resendIn > 0
                ? 'Resend Code (00:${_resendIn.toString().padLeft(2, '0')})'
                : 'Resend Code'),
            style: TextButton.styleFrom(foregroundColor: _brand),
          ),
        ),
        _errorBox(),
        const SizedBox(height: 14),
        _button('Verify Code', _otp.text.length == 6 ? _webConfirm : null),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: _tint, borderRadius: BorderRadius.circular(14)),
          child: const Row(children: [
            Icon(Icons.info_outline_rounded, color: _brand),
            SizedBox(width: 10),
            Expanded(
              child: Text('Check your SchatzApp notifications for the secure code.',
                  style: TextStyle(color: _ink, fontSize: 13.5)),
            ),
          ]),
        ),
      ]);

  Widget _appAccountView() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _backLink(Step.choose),
        _summary(),
        const SizedBox(height: 20),
        _title('Enter Your\nSchatzWallet Account',
            sub: 'We\'ll send this payment to your SchatzApp. Approve it there with your wallet PIN.'),
        const SizedBox(height: 18),
        _accountField(onSubmit: () => _accountOk ? _appRequest() : null),
        _errorBox(),
        const SizedBox(height: 20),
        _button('Send to SchatzApp', _accountOk ? _appRequest : null),
        _secureNote('You will confirm the payment in your app'),
      ]);

  Widget _appWaitingView() => Column(children: [
        const SizedBox(height: 6),
        const SizedBox(width: 64, height: 64,
            child: CircularProgressIndicator(strokeWidth: 5, color: _brand)),
        const SizedBox(height: 22),
        _title('Open SchatzApp to approve',
            sub: 'A payment card for ${money((_pay?['amount'] as num?) ?? 0, '${_pay?['currency'] ?? 'NGN'}')} to '
                '${_merchant['name'] ?? 'the merchant'} is waiting in '
                '${_payerName?.isNotEmpty == true ? '$_payerName\'s' : 'your'} SchatzApp. '
                'Enter your wallet PIN and tap Confirm Payment.'),
        const SizedBox(height: 22),
        _summary(),
        const SizedBox(height: 14),
        TextButton(
          onPressed: () => _back(Step.appAccount),
          style: TextButton.styleFrom(foregroundColor: _soft),
          child: const Text('Didn\'t get it? Send again'),
        ),
        TextButton(
          onPressed: () => _back(Step.webAccount),
          style: TextButton.styleFrom(foregroundColor: _brand),
          child: const Text('Pay on web instead'),
        ),
      ]);

  Widget _doneView() {
    final st = '${_pay?['status'] ?? ''}';
    final amount = (_pay?['amount'] as num?) ?? 0;
    if (st == 'success' || st == 'refunded' || st == 'partially_refunded') {
      final refunded = st != 'success';
      return Column(children: [
        Text(refunded ? 'Refunded' : 'Successful',
            style: TextStyle(color: refunded ? _brand : _green, fontSize: 20, fontWeight: FontWeight.w800)),
        const SizedBox(height: 12),
        Stack(clipBehavior: Clip.none, children: [
          Image.asset('assets/logo.png', width: 66, height: 66),
          const Positioned(
            right: -8,
            bottom: -8,
            child: CircleAvatar(
              radius: 14,
              backgroundColor: Colors.white,
              child: Icon(Icons.check_circle_rounded, color: _green, size: 28),
            ),
          ),
        ]),
        const SizedBox(height: 18),
        Text('${_merchant['name'] ?? 'Merchant'}',
            style: const TextStyle(color: _ink, fontSize: 16, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text(money(amount, '${_pay?['currency'] ?? 'NGN'}'), style: const TextStyle(color: _ink, fontSize: 32, fontWeight: FontWeight.w900)),
        const SizedBox(height: 18),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: _tint, borderRadius: BorderRadius.circular(14)),
          child: Column(children: [
            _row('Amount', money(amount, '${_pay?['currency'] ?? 'NGN'}')),
            const SizedBox(height: 10),
            _row('Amount Paid', money(amount, '${_pay?['currency'] ?? 'NGN'}')),
            const SizedBox(height: 10),
            _row('Reference', '${_pay?['reference'] ?? ''}'),
            if ((_pay?['order_reference'] ?? '').toString().isNotEmpty) ...[
              const SizedBox(height: 10),
              _row('Order reference', '${_pay?['order_reference']}'),
            ],
          ]),
        ),
        const SizedBox(height: 20),
        if (_pay?['redirect_url'] != null) ...[
          _button('Return to Merchant', () => _go('${_pay!['redirect_url']}')),
          if (_redirectIn > 0)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text('Returning to the merchant in $_redirectIn s…',
                  style: const TextStyle(color: _soft, fontSize: 13)),
            ),
        ] else
          const Text('You can close this page now.', style: TextStyle(color: _soft)),
      ]);
    }
    final (icon, title, sub) = switch (st) {
      'expired' => (Icons.timer_off_rounded, 'This payment link has expired',
          'Go back to the merchant and start the payment again.'),
      'failed' => (Icons.cancel_rounded, 'Payment failed', 'No money was taken. Please try again.'),
      _ => (Icons.info_rounded, 'This payment is $st', 'Go back to the merchant for help.'),
    };
    return Column(children: [
      Icon(icon, color: const Color(0xFFD32F2F), size: 56),
      const SizedBox(height: 14),
      _title(title, sub: sub),
      if (_pay?['cancel_url'] != null) ...[
        const SizedBox(height: 20),
        _button('Return to Merchant', () => _go('${_pay!['cancel_url']}')),
      ],
    ]);
  }

  // Labels in one column, values all starting on the same line.
  Widget _row(String k, String v) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: 130,
          child: Text(k, style: const TextStyle(color: _soft, fontSize: 14)),
        ),
        Expanded(
          child: Text(v,
              textAlign: TextAlign.left,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _ink, fontSize: 14, fontWeight: FontWeight.w700)),
        ),
      ]);
}

// ---------------------------------------------------------------------
// 6-box code input (one hidden field, so paste works)
// ---------------------------------------------------------------------
class _OtpBoxes extends StatelessWidget {
  const _OtpBoxes({required this.controller, required this.focus, required this.onDone});
  final TextEditingController controller;
  final FocusNode focus;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final text = controller.text;
    return GestureDetector(
      onTap: () => focus.requestFocus(),
      child: Stack(children: [
        Opacity(
          opacity: 0,
          child: SizedBox(
            height: 58,
            child: TextField(
              controller: controller,
              focusNode: focus,
              keyboardType: TextInputType.number,
              autofillHints: const [AutofillHints.oneTimeCode],
              inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
              onChanged: (v) {
                if (v.length == 6) onDone();
              },
            ),
          ),
        ),
        IgnorePointer(
          child: Row(
            children: List.generate(6, (i) {
              final filled = i < text.length;
              final active = i == text.length && focus.hasFocus;
              return Expanded(
                child: Container(
                  height: 58,
                  margin: EdgeInsets.only(right: i < 5 ? 8 : 0),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: active || filled ? _brand : _line, width: active ? 2 : 1.4),
                  ),
                  child: Text(filled ? text[i] : (active ? '|' : ''),
                      style: TextStyle(
                          color: filled ? _ink : _brand,
                          fontSize: 24,
                          fontWeight: filled ? FontWeight.w800 : FontWeight.w300)),
                ),
              );
            }),
          ),
        ),
      ]),
    );
  }
}
