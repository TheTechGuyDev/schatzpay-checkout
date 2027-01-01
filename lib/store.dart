import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;

import 'config.dart';
import 'store_checkout.dart';

// ---------------------------------------------------------------------
// Public store: checkout.schatzpay.com/store/<slug>
// Anyone can browse. Paying continues in SchatzApp with the cart.
// ---------------------------------------------------------------------

const _purple = Color(0xFF6D28D9);
const _deep = Color(0xFF2A0B5E);
const _ink = Color(0xFF16112B);
const _soft = Color(0xFF6B6680);
const _bg = Color(0xFFF6F3FC);

String _money(num v, String currency) {
  const symbols = {'NGN': '₦', 'EUR': '€', 'USD': '\$', 'GBP': '£', 'CAD': 'C\$'};
  final cur = currency.toUpperCase();
  final parts = v.toStringAsFixed(2).split('.');
  final whole =
      parts[0].replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  final sym = symbols[cur];
  return sym != null ? '$sym$whole.${parts[1]}' : '$cur $whole.${parts[1]}';
}

Widget _img(String url, {BoxFit fit = BoxFit.cover}) => url.startsWith('http')
    ? Image.network(url,
        fit: fit,
        webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
        errorBuilder: (_, __, ___) => _noImg())
    : _noImg();

Widget _noImg() => Container(
      color: const Color(0xFFEFEBF2),
      alignment: Alignment.center,
      child: const Icon(Icons.shopping_bag_outlined, color: _purple, size: 32),
    );

class StorePage extends StatefulWidget {
  const StorePage({super.key, required this.slug});
  final String slug;

  @override
  State<StorePage> createState() => _StorePageState();
}

class _StorePageState extends State<StorePage> {
  Map<String, dynamic>? _s;
  bool _loading = true;
  String _cat = 'All';
  final Map<String, int> _cart = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await http
          .post(Uri.parse('$supabaseUrl/rest/v1/rpc/store_public'),
              headers: {
                'apikey': supabaseAnonKey,
                'Authorization': 'Bearer $supabaseAnonKey',
                'Content-Type': 'application/json',
              },
              body: jsonEncode({'p_slug': widget.slug}))
          .timeout(const Duration(seconds: 25));
      final d = jsonDecode(r.body);
      if (d is Map) {
        _s = Map<String, dynamic>.from(d);
        web.document.title = '${_s!['business_name'] ?? 'Store'} | SchatzApp';
      }
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  List<Map<String, dynamic>> get _products => [
        for (final p in (_s?['products'] as List?) ?? const [])
          Map<String, dynamic>.from(p as Map)
      ];

  List<String> _photos(Map p) =>
      [for (final x in (p['photos'] as List?) ?? const []) '$x'];

  int get _count => _cart.values.fold(0, (a, b) => a + b);

  num get _total {
    num t = 0;
    for (final p in _products) {
      t += ((p['price'] as num?) ?? 0) * (_cart['${p['id']}'] ?? 0);
    }
    return t;
  }

  String get _currency =>
      _products.isNotEmpty ? '${_products.first['currency']}' : 'NGN';

  void _pay() {
    if (_count == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Add something to your cart first')));
      return;
    }
    openStoreCheckout(
      context,
      slug: widget.slug,
      business: '${_s?['business_name'] ?? 'Store'}',
      items: [
        for (final e in _cart.entries)
          if (e.value > 0) {'product_id': e.key, 'qty': e.value}
      ],
      total: _total,
      currency: _currency,
    );
  }

  void _openPhotos(Map p) {
    final photos = _photos(p);
    if (photos.isEmpty) return;
    var i = 0;
    final pc = PageController();
    void go(int x) =>
        pc.animateToPage(x, duration: const Duration(milliseconds: 280), curve: Curves.easeOut);
    showDialog(
      context: context,
      barrierColor: Colors.black,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => Stack(children: [
          // Slides with a finger, a mouse drag or the arrows.
          ScrollConfiguration(
            behavior: ScrollConfiguration.of(c).copyWith(dragDevices: {
              PointerDeviceKind.touch,
              PointerDeviceKind.mouse,
              PointerDeviceKind.trackpad,
              PointerDeviceKind.stylus,
            }),
            child: PageView.builder(
              controller: pc,
              itemCount: photos.length,
              onPageChanged: (x) => set(() => i = x),
              itemBuilder: (_, x) => Center(child: _img(photos[x], fit: BoxFit.contain)),
            ),
          ),
          Positioned(
            top: 16,
            right: 16,
            child: IconButton(
              icon: const Icon(Icons.close, color: Colors.white, size: 28),
              onPressed: () => Navigator.pop(c),
            ),
          ),
          if (photos.length > 1 && i > 0)
            Positioned(
              left: 12,
              top: 0,
              bottom: 0,
              child: Center(
                child: IconButton.filled(
                  style: IconButton.styleFrom(backgroundColor: Colors.white24),
                  icon: const Icon(Icons.chevron_left_rounded, color: Colors.white, size: 32),
                  onPressed: () => go(i - 1),
                ),
              ),
            ),
          if (photos.length > 1 && i < photos.length - 1)
            Positioned(
              right: 12,
              top: 0,
              bottom: 0,
              child: Center(
                child: IconButton.filled(
                  style: IconButton.styleFrom(backgroundColor: Colors.white24),
                  icon: const Icon(Icons.chevron_right_rounded, color: Colors.white, size: 32),
                  onPressed: () => go(i + 1),
                ),
              ),
            ),
          if (photos.length > 1)
            Positioned(
              bottom: 28,
              left: 0,
              right: 0,
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                for (var x = 0; x < photos.length; x++)
                  GestureDetector(
                    onTap: () => go(x),
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      width: x == i ? 18 : 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: x == i ? Colors.white : Colors.white38,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
              ]),
            ),
        ]),
      ),
    );
  }

  // Product description, ratings and reviews.
  void _openDetails(Map p) {
    showDialog(
      context: context,
      builder: (c) => ProductDetailsDialog(product: Map<String, dynamic>.from(p)),
    );
  }

  // Past purchases saved in this browser.
  void _openHistory() {
    showDialog(context: context, builder: (c) => PurchaseHistoryDialog(currentSlug: widget.slug));
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
          backgroundColor: _bg,
          body: Center(child: CircularProgressIndicator(color: _purple)));
    }
    final s = _s;
    if (s == null) {
      return const Scaffold(
        backgroundColor: _bg,
        body: Center(
          child: Padding(
            padding: EdgeInsets.all(30),
            child: Text('This store is not available.',
                style: TextStyle(color: _ink, fontSize: 17)),
          ),
        ),
      );
    }
    final rating = Map<String, dynamic>.from((s['rating'] as Map?) ?? const {});
    final avg = ((rating['average'] as num?) ?? 0).toDouble();
    final count = ((rating['count'] as num?) ?? 0).toInt();
    final cats = <String>{
      for (final p in _products)
        if ('${p['category'] ?? ''}'.trim().isNotEmpty) '${p['category']}'.trim()
    };
    final shown = _cat == 'All'
        ? _products
        : _products.where((p) => '${p['category']}'.trim() == _cat).toList();
    final cover = '${s['cover_url'] ?? ''}';
    final avatar = '${s['avatar_url'] ?? ''}';
    return Scaffold(
      backgroundColor: _bg,
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(children: [
            Container(
              decoration: BoxDecoration(
                gradient: const LinearGradient(colors: [_deep, Color(0xFF5B1FC1)]),
                image: cover.startsWith('http')
                    ? DecorationImage(
                        image: NetworkImage(cover, webHtmlElementStrategy: WebHtmlElementStrategy.fallback),
                        fit: BoxFit.cover,
                        colorFilter: const ColorFilter.mode(Color(0x99000000), BlendMode.darken))
                    : null,
              ),
              padding: const EdgeInsets.fromLTRB(18, 24, 18, 18),
              child: SafeArea(
                bottom: false,
                child: Column(children: [
                  Row(children: [
                    const SizedBox(width: 44),
                    const Expanded(
                      child: Text('Catalog',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800)),
                    ),
                    IconButton(
                      tooltip: 'My purchases',
                      onPressed: _openHistory,
                      icon: const Icon(Icons.receipt_long_rounded, color: Colors.white),
                    ),
                  ]),
                  const SizedBox(height: 16),
                  Row(children: [
                    Container(
                      width: 64,
                      height: 64,
                      clipBehavior: Clip.antiAlias,
                      decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                      child: avatar.startsWith('http')
                          ? _img(avatar)
                          : const Icon(Icons.storefront_rounded, color: _purple, size: 32),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Flexible(
                            child: Text('${s['business_name'] ?? 'Store'}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 19,
                                    fontWeight: FontWeight.w800)),
                          ),
                          const SizedBox(width: 6),
                          const Icon(Icons.verified_rounded, color: Color(0xFFA78BFA), size: 18),
                        ]),
                        if ('${s['about'] ?? ''}'.trim().isNotEmpty)
                          Text('${s['about']}'.trim().split('\n').first,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white70, fontSize: 13.5)),
                        const SizedBox(height: 4),
                        Row(children: [
                          for (var i = 1; i <= 5; i++)
                            Icon(
                                avg >= i
                                    ? Icons.star_rounded
                                    : (avg >= i - 0.5
                                        ? Icons.star_half_rounded
                                        : Icons.star_outline_rounded),
                                color: const Color(0xFFFBBF24),
                                size: 18),
                          const SizedBox(width: 6),
                          Text(count == 0 ? 'No reviews yet' : '${avg.toStringAsFixed(1)} ($count reviews)',
                              style: const TextStyle(color: Colors.white, fontSize: 12.5)),
                        ]),
                      ]),
                    ),
                  ]),
                ]),
              ),
            ),
            SizedBox(
              height: 60,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
                children: [
                  for (final c in ['All', ...cats])
                    GestureDetector(
                      onTap: () => setState(() => _cat = c),
                      child: Container(
                        margin: const EdgeInsets.only(right: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        decoration: BoxDecoration(
                          color: _cat == c ? _purple : Colors.white,
                          borderRadius: BorderRadius.circular(22),
                        ),
                        child: Text(c,
                            style: TextStyle(
                                color: _cat == c ? Colors.white : _ink,
                                fontWeight: FontWeight.w600)),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: shown.isEmpty
                  ? const Center(child: Text('No products yet', style: TextStyle(color: _soft)))
                  : LayoutBuilder(
                      builder: (_, box) => GridView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 160),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: box.maxWidth > 560 ? 4 : 3,
                          mainAxisSpacing: 10,
                          crossAxisSpacing: 10,
                          childAspectRatio: 0.55,
                        ),
                        itemCount: shown.length,
                        itemBuilder: (_, i) {
                          final p = shown[i];
                          final photos = _photos(p);
                          return Container(
                            clipBehavior: Clip.antiAlias,
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                              Expanded(
                                child: GestureDetector(
                                  onTap: () => _openPhotos(p),
                                  child: _img(photos.isEmpty ? '' : photos.first),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(8),
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text('${p['name']}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          color: _ink, fontWeight: FontWeight.w600, fontSize: 13)),
                                  Text(_money((p['price'] as num?) ?? 0, '${p['currency']}'),
                                      style: const TextStyle(
                                          color: _purple, fontWeight: FontWeight.w800, fontSize: 13.5)),
                                  const SizedBox(height: 6),
                                  SizedBox(
                                    width: double.infinity,
                                    height: 32,
                                    child: ElevatedButton(
                                      onPressed: () => setState(() {
                                        final id = '${p['id']}';
                                        _cart[id] = ((_cart[id] ?? 0) + 1).clamp(1, 99);
                                      }),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: const Color(0xFF3B0F8C),
                                        foregroundColor: Colors.white,
                                        padding: EdgeInsets.zero,
                                        shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(16)),
                                      ),
                                      child: const FittedBox(
                                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                                          Icon(Icons.shopping_cart_outlined, size: 15),
                                          SizedBox(width: 4),
                                          Text('Add to Cart', style: TextStyle(fontSize: 12)),
                                        ]),
                                      ),
                                    ),
                                  ),
                                  if ('${p['description'] ?? ''}'.trim().isNotEmpty)
                                    GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () => _openDetails(p),
                                      child: const Padding(
                                        padding: EdgeInsets.only(top: 6),
                                        child: Center(
                                          child: Text('View description',
                                              style: TextStyle(
                                                  color: _purple,
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                  decoration: TextDecoration.underline)),
                                        ),
                                      ),
                                    ),
                                ]),
                              ),
                            ]),
                          );
                        },
                      ),
                    ),
            ),
          ]),
        ),
      ),
      bottomSheet: Container(
        color: _bg,
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (_count > 0)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(children: [
                    const Icon(Icons.shopping_cart_outlined, color: _purple),
                    const SizedBox(width: 12),
                    Text('$_count item${_count == 1 ? '' : 's'}',
                        style: const TextStyle(color: _ink, fontWeight: FontWeight.w600)),
                    const Spacer(),
                    Text(_money(_total, _currency),
                        style: const TextStyle(
                            color: _ink, fontWeight: FontWeight.w800, fontSize: 16)),
                    IconButton(
                      tooltip: 'Clear cart',
                      icon: const Icon(Icons.delete_outline, color: _soft),
                      onPressed: () => setState(_cart.clear),
                    ),
                  ]),
                ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                height: 54,
                child: ElevatedButton.icon(
                  onPressed: _pay,
                  icon: const Icon(Icons.credit_card_rounded),
                  label: const Text('Pay with Schatz',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _purple,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------
// Call link: checkout.schatzpay.com/call/<code> continues in SchatzApp.
// ---------------------------------------------------------------------
class CallLinkPage extends StatefulWidget {
  const CallLinkPage({super.key, required this.code});
  final String code;

  @override
  State<CallLinkPage> createState() => _CallLinkPageState();
}

class _CallLinkPageState extends State<CallLinkPage> {
  String get _target => '$appWebUrl?call=${Uri.encodeComponent(widget.code)}';

  @override
  void initState() {
    super.initState();
    if (RegExp(r'^[A-Z0-9]{12}$').hasMatch(widget.code)) {
      Future.delayed(const Duration(milliseconds: 600), () {
        web.window.location.href = _target;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ok = RegExp(r'^[A-Z0-9]{12}$').hasMatch(widget.code);
    return Scaffold(
      backgroundColor: const Color(0xFF4A1FC4),
      body: Center(
        child: Container(
          margin: const EdgeInsets.all(24),
          padding: const EdgeInsets.all(26),
          constraints: const BoxConstraints(maxWidth: 420),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(28),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.call_rounded, color: _purple, size: 44),
            const SizedBox(height: 12),
            Text(ok ? 'Joining the SchatzApp call…' : 'This call link is not valid.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: _ink, fontSize: 19, fontWeight: FontWeight.w800)),
            if (ok) ...[
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton(
                  onPressed: () => web.window.location.href = _target,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _purple,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
                  ),
                  child: const Text('Open SchatzApp'),
                ),
              ),
            ],
          ]),
        ),
      ),
    );
  }
}


// ---------------------------------------------------------------------
// "View description": full description, ratings and reviews of an item.
// Reviews are written in SchatzApp by people who bought the item.
// ---------------------------------------------------------------------
class ProductDetailsDialog extends StatefulWidget {
  const ProductDetailsDialog({super.key, required this.product});
  final Map<String, dynamic> product;

  @override
  State<ProductDetailsDialog> createState() => _ProductDetailsDialogState();
}

class _ProductDetailsDialogState extends State<ProductDetailsDialog> {
  Map<String, dynamic>? _info;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await http
          .post(Uri.parse('$supabaseUrl/rest/v1/rpc/catalogue_product_info'),
              headers: {
                'apikey': supabaseAnonKey,
                'Authorization': 'Bearer $supabaseAnonKey',
                'Content-Type': 'application/json',
              },
              body: jsonEncode({'p_product': '${widget.product['id']}'}))
          .timeout(const Duration(seconds: 20));
      final d = jsonDecode(r.body);
      if (d is Map) _info = Map<String, dynamic>.from(d);
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  Widget _stars(num v, double size) => Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 1; i <= 5; i++)
          Icon(v >= i - 0.25 ? Icons.star_rounded : Icons.star_outline_rounded,
              color: const Color(0xFFFBBF24), size: size),
      ]);

  @override
  Widget build(BuildContext context) {
    final p = widget.product;
    final rating = (_info?['rating'] as Map?) ?? const {};
    final avg = (rating['average'] as num?) ?? 0;
    final count = (rating['count'] as num?)?.toInt() ?? 0;
    final reviews = [
      for (final r in (_info?['reviews'] as List?) ?? const []) Map<String, dynamic>.from(r as Map)
    ];
    final photos = [for (final x in (p['photos'] as List?) ?? const []) '$x'];
    return Dialog(
      backgroundColor: Colors.white,
      insetPadding: const EdgeInsets.all(18),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 640),
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(20, 18, 20, 20), children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(width: 72, height: 72, child: _img(photos.isEmpty ? '' : photos.first)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${p['name'] ?? ''}',
                    style: const TextStyle(color: _ink, fontSize: 17, fontWeight: FontWeight.w800)),
                Text(_money((p['price'] as num?) ?? 0, '${p['currency']}'),
                    style: const TextStyle(color: _purple, fontSize: 15, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Row(children: [
                  _stars(avg, 16),
                  const SizedBox(width: 6),
                  Text(count == 0 ? 'No reviews yet' : '$avg ($count)',
                      style: const TextStyle(color: _soft, fontSize: 12.5)),
                ]),
              ]),
            ),
            IconButton(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded, color: _soft),
            ),
          ]),
          const SizedBox(height: 16),
          const Text('DESCRIPTION',
              style: TextStyle(color: _soft, fontSize: 11, letterSpacing: 0.8, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text('${p['description'] ?? ''}'.trim(),
              style: const TextStyle(color: _ink, fontSize: 14.5, height: 1.45)),
          const SizedBox(height: 20),
          Row(children: [
            const Expanded(
              child: Text('REVIEWS',
                  style: TextStyle(color: _soft, fontSize: 11, letterSpacing: 0.8, fontWeight: FontWeight.w700)),
            ),
            // Pencil: reviews are written in SchatzApp (buyers are signed in there).
            IconButton(
              tooltip: 'Write a review',
              visualDensity: VisualDensity.compact,
              onPressed: () => ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text(
                      'Bought this item? Open it in SchatzApp to write your review (within 2 months of buying).'))),
              icon: const Icon(Icons.edit_outlined, size: 20, color: _purple),
            ),
          ]),
          const SizedBox(height: 8),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(14),
              child: Center(child: CircularProgressIndicator(color: _purple)),
            )
          else if (reviews.isEmpty)
            const Text('No reviews for this item yet.', style: TextStyle(color: _soft, fontSize: 13.5))
          else
            for (final r in reviews)
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: _bg, borderRadius: BorderRadius.circular(12)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(
                      child: Text('${r['name'] ?? 'Customer'}',
                          style: const TextStyle(color: _ink, fontWeight: FontWeight.w700, fontSize: 13.5)),
                    ),
                    _stars((r['stars'] as num?) ?? 0, 14),
                  ]),
                  if ('${r['body'] ?? ''}'.trim().isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text('${r['body']}', style: const TextStyle(color: _ink, fontSize: 13.5, height: 1.35)),
                  ],
                  if ('${r['reply'] ?? ''}'.trim().isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(top: 8),
                      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                      decoration: BoxDecoration(
                        color: _purple.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: const Border(left: BorderSide(color: _purple, width: 3)),
                      ),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('Reply from ${_info?['business'] ?? 'the seller'}',
                            style: const TextStyle(color: _purple, fontSize: 12, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text('${r['reply']}', style: const TextStyle(color: _ink, fontSize: 13, height: 1.35)),
                      ]),
                    ),
                ]),
              ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------
// My purchases: receipts saved in this browser after paying.
// ---------------------------------------------------------------------
class PurchaseHistoryDialog extends StatelessWidget {
  const PurchaseHistoryDialog({super.key, required this.currentSlug});

  /// The store on screen now.
  final String currentSlug;

  List<Map<String, dynamic>> _saved() {
    try {
      final raw = web.window.localStorage.getItem('schatz_receipts');
      if (raw == null || raw.isEmpty) return const [];
      return [for (final r in jsonDecode(raw) as List) Map<String, dynamic>.from(r as Map)];
    } catch (_) {
      return const [];
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _saved();
    return Dialog(
      backgroundColor: Colors.white,
      insetPadding: const EdgeInsets.all(18),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 620),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 8, 4),
            child: Row(children: [
              const Expanded(
                child: Text('My purchases',
                    style: TextStyle(color: _ink, fontSize: 18, fontWeight: FontWeight.w800)),
              ),
              IconButton(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded, color: _soft),
              ),
            ]),
          ),
          if (list.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 10, 24, 28),
              child: Text('No purchases on this browser yet. Receipts show here after you pay.',
                  textAlign: TextAlign.center, style: TextStyle(color: _soft)),
            )
          else
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
                itemCount: list.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, i) {
                  final r = list[i];
                  final at = DateTime.tryParse('${r['paid_at'] ?? ''}')?.toLocal();
                  return InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (c) => ReceiptView(
                        receipt: r,
                        // Back to the store this receipt came from.
                        onBack: () {
                          final slug = '${r['store_slug'] ?? ''}';
                          if (slug.isEmpty || slug == currentSlug) {
                            Navigator.of(c).popUntil((route) => route.isFirst);
                          } else {
                            web.window.location.href = '/store/${Uri.encodeComponent(slug)}';
                          }
                        },
                      ),
                    )),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: _bg, borderRadius: BorderRadius.circular(14)),
                      child: Row(children: [
                        const Icon(Icons.receipt_long_rounded, color: _purple),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('${r['business_name'] ?? 'Store'}',
                                style: const TextStyle(color: _ink, fontWeight: FontWeight.w700)),
                            Text(
                                [
                                  '${r['reference'] ?? ''}',
                                  if (at != null) '${at.day}/${at.month}/${at.year}',
                                ].where((x) => x.isNotEmpty).join(' · '),
                                style: const TextStyle(color: _soft, fontSize: 12)),
                          ]),
                        ),
                        Text(_money((r['total'] as num?) ?? 0, '${r['currency'] ?? 'NGN'}'),
                            style: const TextStyle(color: _purple, fontWeight: FontWeight.w800)),
                      ]),
                    ),
                  );
                },
              ),
            ),
        ]),
      ),
    );
  }
}
