import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../network/store_gateway.dart';
import '../network/store_release.dart';
import '../network/store_scanning.dart';
import '../network/store_scale_platform.dart';

enum StoreArea { sales, catalog, accounting, reports }

const _methods = {
  'cash': 'نقد',
  'card': 'بطاقة على جهاز البنك',
  'transfer': 'تحويل خارجي',
};
const _kinds = {
  'sale': 'بيع',
  'refund': 'مردود',
  'purchase': 'شراء',
  'expense': 'مصروف',
  'journal': 'قيد',
  'opening': 'رصيد افتتاحي',
  'reversal': 'قيد عكسي',
};
const _accounts = {
  '1100': 'نقد الصندوق',
  '1110': 'تسوية البطاقات',
  '1120': 'تسوية التحويلات',
  '1300': 'ضريبة مشتريات',
  '2100': 'ذمم الموردين',
  '2200': 'ضريبة المبيعات',
  '3100': 'الرصيد الافتتاحي',
  '4100': 'المبيعات',
  '5100': 'تكلفة المبيعات',
  '6100': 'مصاريف عامة',
  '6110': 'إيجار',
  '6120': 'مرافق',
  '6130': 'نقل',
};
const _settlements = {'cash': 'نقد', 'transfer': 'تحويل', 'payable': 'آجل'};

String _errorText(Object error) => switch (error) {
  StoreApiError(:final code) => switch (code) {
    'API_UNAVAILABLE' || 'STORE_UNAVAILABLE' =>
      'تعذّر الوصول إلى الخدمة. راجع العملية المعلقة قبل إعادة التحصيل.',
    'PRICE_CHANGED' => 'تغيّر السعر. حدّث القائمة وراجع السلة.',
    'INSUFFICIENT_STOCK' => 'الرصيد المتاح غير كافٍ.',
    'PAYMENTS_DO_NOT_COVER_TOTAL' =>
      'مجموع وسائل الدفع يجب أن يساوي إجمالي الفاتورة.',
    'PAYMENT_REFERENCE_ALREADY_USED' => 'هذا المرجع مسجّل في التسويات من قبل.',
    'EXTERNAL_CONFIRMATION_REQUIRED' => 'أكد التحصيل الخارجي بعد مراجعته.',
    'BUSINESS_DAY_NOT_ENDED' =>
      'لا يمكن اعتماد إغلاق اليوم قبل الساعة 01:00 بتوقيت عمّان.',
    'BUSINESS_DAY_HAS_OPEN_SHIFTS' =>
      'أغلق جميع الورديات المفتوحة حتى هذا اليوم أولًا.',
    'BUSINESS_DAY_SEALED' =>
      'اليوم مقفل نهائيًا. سجّل المعالجة بسند مستقل في يوم مفتوح.',
    'SHIFT_PREVIOUS_BUSINESS_DAY' =>
      'الوردية تخص يومًا سابقًا. اطلب إغلاقها قبل البيع.',
    'MANUAL_ITEM_CODE_PREFIX_REQUIRED' => 'استخدم رمز صنف جديدًا يبدأ بـ JW-.',
    'FAMILY_NOT_FOUND' => 'رمز العائلة غير موجود في الكتالوج.',
    'DUPLICATE_RECORD' => 'الرمز أو الباركود مستخدم بالفعل.',
    'SHIFT_HAS_PENDING_CHECKOUTS' =>
      'أكمل الفواتير المثبتة أو ألغِها قبل إغلاق الوردية.',
    'INDEPENDENT_APPROVER_REQUIRED' => 'يلزم اعتماد من مستخدم آخر.',
    'UNBALANCED_JOURNAL' => 'يجب أن يتساوى المدين والدائن.',
    'BARCODE_NOT_UNIQUE' || 'SCALE_CODE_NOT_UNIQUE' => 'لم يتم التحقق من الرمز أو إعداد الميزان. استخدم البحث وأكد الصنف والكمية.',
    'INVALID_DECIMAL' => 'اكتب رقمًا صحيحًا أو عددًا عشريًا حتى ثلاث خانات.',
    'UNAUTHENTICATED' ||
    'DEVICE_SESSION_EXPIRED' => 'انتهت الجلسة. سجّل الدخول مجددًا.',
    'PENDING_PAYMENT_MUST_BE_RESOLVED' =>
      'توجد عملية تحصيل معلقة. استأنفها أولًا.',
    'ITEM_PRICE_OR_TAX_UNVERIFIED' => 'ينقص الصنف سعر أو إعداد ضريبة موثّق.',
    'PERMISSION_DENIED' ||
    'BRANCH_MEMBERSHIP_DENIED' => 'تحتاج إلى صلاحية لهذه العملية في الفرع.',
    _ => 'تعذّرت العملية ($code).',
  },
  _ => 'تعذّرت العملية. راجع البيانات والاتصال.',
};

Future<String> _refreshMessages(
  StoreGateway api,
  Future<void> Function() sync, {
  required bool Function() mayOpenUpdate,
  required bool Function() stillMounted,
}) async {
  final outcome = await refreshStore(
    sync: sync,
    check: () => checkStoreRelease(api.origin),
  );
  final result = outcome.release;
  final data = outcome.dataError == null
      ? 'تم تحديث البيانات.'
      : 'البيانات: ${_errorText(outcome.dataError!)}';
  switch (result.state) {
    case StoreReleaseState.current:
      return '$data الإصدار الحالي محدث.';
    case StoreReleaseState.staged:
      return '$data التحديث الموقّع جاهز لفتح التطبيق مرة أخرى بعد حفظ عملك.';
    case StoreReleaseState.available:
      if (!stillMounted() || !mayOpenUpdate() || outcome.dataError != null) {
        return '$data إصدار جديد متاح. أعد التحديث بعد إنهاء العملية الجارية.';
      }
      var opened = false;
      try {
        if (await api.pendingPayment() != null) {
          return '$data إصدار جديد متاح. أكمل التحصيل المعلّق أولًا.';
        }
        if (stillMounted()) {
          opened = await openStoreUpdate(api.origin, result.version!);
        }
      } catch (_) {
        // Do not hide a successful data refresh if update handoff fails.
      }
      return opened
          ? '$data فُتح تحديث الإصدار؛ أكمل التثبيت إذا طلب النظام.'
          : '$data الإصدار الجديد متاح، لكن تعذّر فتحه.';
    case StoreReleaseState.unavailable:
      return '$data تعذّر تأكيد إصدار البرنامج.';
  }
}

class StoreWorkspace extends StatefulWidget {
  final StoreGateway gateway;
  final StoreArea area;
  const StoreWorkspace({super.key, required this.gateway, required this.area});

  @override
  State<StoreWorkspace> createState() => _StoreWorkspaceState();
}

class _StoreWorkspaceState extends State<StoreWorkspace> {
  StoreGateway get api => widget.gateway;
  List<StoreRecord> branches = [];
  StoreRecord? login;
  Timer? pollTimer;
  String? error;
  bool busy = false;
  bool dayMode = false;

  @override
  void initState() {
    super.initState();
    if (api.isSignedIn) unawaited(loadBranches());
  }

  Future<void> loadBranches() async {
    try {
      final rows = await api.branches();
      if (!mounted) return;
      setState(() {
        branches = rows;
        if (!rows.any((row) => row['branch_id'] == api.branch)) {
          api.branch = rows.firstOrNull?['branch_id'] as String?;
        }
      });
    } catch (problem) {
      if (mounted) setState(() => error = _errorText(problem));
    }
  }

  Future<void> start() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
      login = null;
    });
    try {
      final result = await api.begin();
      if (!mounted) return;
      setState(() => login = result);
      schedule(result['interval'] as int);
    } catch (problem) {
      if (mounted) setState(() => error = _errorText(problem));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void schedule(int seconds) {
    pollTimer?.cancel();
    pollTimer = Timer(Duration(seconds: seconds), () async {
      final current = login;
      if (current == null) return;
      try {
        final result = await api.poll(current['handle'] as String);
        if (!mounted) return;
        if (api.isSignedIn) {
          setState(() {
            login = null;
            error = null;
          });
          await loadBranches();
        } else {
          schedule(result['interval'] as int);
        }
      } catch (problem) {
        if (!mounted) return;
        setState(() => error = _errorText(problem));
        if (problem is StoreApiError && [403, 410].contains(problem.status)) {
          setState(() => login = null);
        } else {
          schedule(current['interval'] as int);
        }
      }
    });
  }

  @override
  void dispose() {
    pollTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: dayMode
        ? ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF147F67),
            ),
          )
        : Theme.of(context),
    child: Builder(builder: _buildSurface),
  );

  Widget _buildSurface(BuildContext context) {
    final waiting = login;
    if (!api.isSignedIn) {
      return ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('دخول جوافة', style: Theme.of(context).textTheme.headlineSmall),
          if (waiting != null) ...[
            const SizedBox(height: 14),
            const Text('افتح صفحة تسجيل الدخول وأدخل هذا الرمز إذا طُلب منك.'),
            SelectableText(
              waiting['userCode'] as String,
              textDirection: TextDirection.ltr,
            ),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: () async {
                final uri = Uri.parse(waiting['verificationUrl'] as String);
                if (!await launchUrl(
                      uri,
                      mode: LaunchMode.externalApplication,
                    ) &&
                    mounted) {
                  setState(() => error = 'تعذّر فتح صفحة الدخول.');
                }
              },
              child: const Text('فتح صفحة الدخول'),
            ),
            const Text('بانتظار تأكيد تسجيل الدخول…'),
          ] else
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton(
                onPressed: busy ? null : start,
                child: const Text('تسجيل الدخول'),
              ),
            ),
          if (error != null) Text(error!, semanticsLabel: error),
        ],
      );
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (branches.isNotEmpty)
                DropdownButton<String>(
                  value: api.branch,
                  hint: const Text('الفرع'),
                  items: branches
                      .map(
                        (branch) => DropdownMenuItem(
                          value: branch['branch_id'] as String,
                          child: Text(branch['name'] as String),
                        ),
                      )
                      .toList(),
                  onChanged: (value) => setState(() => api.branch = value),
                ),
              OutlinedButton.icon(
                onPressed: () => setState(() => dayMode = !dayMode),
                icon: Icon(dayMode ? Icons.dark_mode : Icons.light_mode),
                label: Text(dayMode ? 'الوضع الليلي' : 'الوضع النهاري'),
              ),
              TextButton(
                onPressed: () => setState(() {
                  api.logout();
                  branches = [];
                  login = null;
                }),
                child: const Text('خروج'),
              ),
            ],
          ),
        ),
        if (error != null) Text(error!),
        if (api.branch == null)
          const Expanded(
            child: Center(child: Text('اختر فرعًا من الفروع المرتبطة بحسابك.')),
          )
        else
          Expanded(
            child: switch (widget.area) {
              StoreArea.sales || StoreArea.catalog => _StoreSales(
                key: ValueKey('${api.branch}/${widget.area.name}'),
                api: api,
                catalogOnly: widget.area == StoreArea.catalog,
                onSessionChange: () => setState(() {}),
              ),
              StoreArea.accounting || StoreArea.reports => _StoreFinance(
                key: ValueKey('${api.branch}/${widget.area.name}'),
                api: api,
                reportsOnly: widget.area == StoreArea.reports,
                onSessionChange: () => setState(() {}),
              ),
            },
          ),
      ],
    );
  }
}

typedef _Field = (String key, String name, String initial);

Future<StoreRecord?> _form(
  BuildContext context,
  String title,
  List<_Field> fields, {
  Map<String, Map<String, String>> choices = const {},
  String? confirmLabel,
  String? guidance,
  bool addAnother = false,
}) => showDialog<StoreRecord>(
  context: context,
  builder: (_) => _StoreEntryDialog(
    title: title,
    fields: fields,
    choices: choices,
    confirmLabel: confirmLabel,
    guidance: guidance,
    addAnother: addAnother,
  ),
);

class _StoreEntryDialog extends StatefulWidget {
  final String title;
  final List<_Field> fields;
  final Map<String, Map<String, String>> choices;
  final String? confirmLabel;
  final String? guidance;
  final bool addAnother;
  const _StoreEntryDialog({
    required this.title,
    required this.fields,
    required this.choices,
    this.confirmLabel,
    this.guidance,
    required this.addAnother,
  });

  @override
  State<_StoreEntryDialog> createState() => _StoreEntryDialogState();
}

class _StoreEntryDialogState extends State<_StoreEntryDialog> {
  late final controllers = {
    for (final (key, _, initial) in widget.fields)
      key: TextEditingController(text: initial),
  };
  late final picked = {
    for (final (key, _, initial) in widget.fields)
      if (widget.choices.containsKey(key)) key: initial,
  };
  bool checked = false;
  StoreRecord values(bool another) => {
    for (final (key, _, _) in widget.fields)
      key: picked[key] ?? controllers[key]!.text.trim(),
    'checked': checked,
    'another': another,
  };

  @override
  void dispose() {
    for (final controller in controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 430,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.guidance != null) Text(widget.guidance!),
            for (final (key, name, _) in widget.fields)
              if (widget.choices[key] case final options?)
                DropdownButtonFormField<String>(
                  initialValue: options.containsKey(picked[key])
                      ? picked[key]
                      : null,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: name),
                  items: options.entries
                      .map(
                        (entry) => DropdownMenuItem(
                          value: entry.key,
                          child: Text(entry.value),
                        ),
                      )
                      .toList(),
                  onChanged: (value) =>
                      setState(() => picked[key] = value ?? ''),
                )
              else
                TextField(
                  controller: controllers[key],
                  decoration: InputDecoration(labelText: name),
                  autocorrect: false,
                  enableSuggestions: false,
                ),
            if (widget.confirmLabel != null)
              CheckboxListTile(
                value: checked,
                contentPadding: EdgeInsets.zero,
                title: Text(widget.confirmLabel!),
                onChanged: (value) => setState(() => checked = value ?? false),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('إغلاق'),
      ),
      if (widget.addAnother)
        TextButton(
          onPressed: () => Navigator.pop(context, values(true)),
          child: const Text('حفظ السطر وإضافة آخر'),
        ),
      FilledButton(
        onPressed: widget.confirmLabel != null && !checked
            ? null
            : () => Navigator.pop(context, values(false)),
        child: const Text('متابعة'),
      ),
    ],
  );
}

class _StoreSales extends StatefulWidget {
  final StoreGateway api;
  final bool catalogOnly;
  final VoidCallback onSessionChange;
  const _StoreSales({
    super.key,
    required this.api,
    required this.catalogOnly,
    required this.onSessionChange,
  });

  @override
  State<_StoreSales> createState() => _StoreSalesState();
}

class _StoreSalesState extends State<_StoreSales> {
  StoreGateway get api => widget.api;
  final search = TextEditingController();
  final scanField = TextEditingController();
  final scale = StoreScalePort();
  List<StoreRecord> items = [];
  List<StoreRecord> registers = [];
  List<StoreRecord> shifts = [];
  List<StoreRecord> sales = [];
  List<StoreRecord> cameras = [];
  List<String> streams = [];
  final cart = <StoreRecord>[];
  String? register;
  StoreRecord? quote;
  StoreRecord? cursor;
  StreamSubscription<String>? scaleSubscription;
  Timer? refreshTimer;
  String scaleBuffer = '';
  String? status;
  bool busy = false;
  bool pendingPayment = false;

  bool get supervisor => api.role == 'supervisor';
  bool get canSell => api.role == 'clerk' || supervisor;
  String? get activeShift =>
      shifts
              .where(
                (row) =>
                    row['register_id'] == register && row['closed_at'] == null,
              )
              .firstOrNull?['shift_id']
          as String?;

  @override
  void initState() {
    super.initState();
    unawaited(perform(refresh));
    refreshTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!busy && quote == null && mounted) unawaited(perform(loadCatalog));
    });
  }

  @override
  void dispose() {
    refreshTimer?.cancel();
    unawaited(scaleSubscription?.cancel());
    scale.close();
    search.dispose();
    scanField.dispose();
    super.dispose();
  }

  Future<void> perform(Future<void> Function() task) async {
    if (busy || !mounted) return;
    setState(() {
      busy = true;
      status = null;
    });
    try {
      await task();
    } catch (error) {
      if (mounted) setState(() => status = _errorText(error));
    } finally {
      if (mounted) {
        setState(() => busy = false);
        if (!api.isSignedIn) widget.onSessionChange();
      }
    }
  }

  Future<List<StoreRecord>> lookup(String q) async => records(
    (await api.get('/catalog', {
      'q': q,
      if (register != null) 'register': register!,
    }))['items'],
  );

  Future<void> loadCatalog({bool next = false}) async {
    final result = await api.get('/catalog', {
      'q': search.text.trim(),
      if (register != null) 'register': register!,
      if (widget.catalogOnly && supervisor) 'inactive': '1',
      if (next && cursor != null) 'afterItem': cursor!['item'] as String,
      if (next && cursor != null) 'afterUnit': cursor!['unit'] as String,
    });
    if (!mounted) return;
    setState(() {
      final resultItems = records(result['items']);
      items = next ? [...items, ...resultItems] : resultItems;
      cursor = result['next'] as StoreRecord?;
    });
  }

  Future<void> refreshFromButton() async {
    final message = await _refreshMessages(
      api,
      refresh,
      mayOpenUpdate: () =>
          !canSell &&
          activeShift == null &&
          cart.isEmpty &&
          quote == null &&
          !pendingPayment,
      stillMounted: () => mounted,
    );
    if (mounted) setState(() => status = message);
  }

  Future<void> refresh() async {
    registers = records((await api.get('/registers'))['items']);
    register ??= registers.firstOrNull?['register_id'] as String?;
    await loadCatalog();
    if (!widget.catalogOnly) {
      shifts = records((await api.get('/shifts'))['items']);
      sales = records((await api.get('/documents', {'kind': 'sale'}))['items']);
      if (supervisor || api.role == 'auditor') {
        final result = await api.get('/cameras');
        cameras = records(result['items']);
        streams = (result['streams'] as List).cast<String>();
      }
      pendingPayment = canSell && await api.pendingPayment() != null;
    }
    if (mounted) setState(() {});
  }

  void add(StoreRecord unit, String quantity) {
    if (!mounted) return;
    if (unit['price_fils'] == null ||
        unit['tax_bps'] == null ||
        unit['tax_included'] == null) {
      throw const StoreApiError('ITEM_PRICE_OR_TAX_UNVERIFIED');
    }
    if (BigInt.parse(quantity) <= BigInt.zero)
      throw const StoreApiError('INVALID_DECIMAL');
    setState(
      () => cart.add({
        'itemCode': unit['item_code'],
        'unitCode': unit['unit_code'],
        'quantity': quantity,
        'expectedPriceFils': unit['price_fils'],
        'description': unit['description'],
      }),
    );
  }

  Future<void> scanBarcode(String raw) async {
    if (activeShift == null || quote != null || pendingPayment) return;
    final barcode = raw.trim();
    if (barcode.isEmpty || barcode.length > 80) {
      throw const StoreApiError('INVALID_BARCODE');
    }
    final matches = (await lookup(barcode))
        .where(
          (unit) => records(unit['keys'])
              .any((key) => key['kind'] == 'barcode' && key['code'] == barcode),
        )
        .toList();
    if (matches.length == 1) {
      add(matches.single, '1000');
      scanField.clear();
      return;
    }
    // The physical register must explicitly opt in; never guess a new scale
    // protocol or substitute a weight where the unit isn't verified as kg.
    const mappedRegister = String.fromEnvironment('ERP_SA301_REGISTER');
    final label = verifiedSa301Label(barcode);
    if (matches.isNotEmpty ||
        mappedRegister.isEmpty ||
        register != mappedRegister ||
        label == null) {
      throw const StoreApiError('BARCODE_NOT_UNIQUE');
    }
    final (plu, weight) = label;
    final units = (await lookup(plu))
        .where(
          (unit) =>
              [
                'kg',
                'كيلو',
                'كغ',
              ].contains('${unit['unit_code']}'.toLowerCase()) &&
              records(unit['keys']).any(
                (key) =>
                    key['kind'] == 'plu' &&
                    int.tryParse('${key['code']}') == int.parse(plu),
              ),
        )
        .toList();
    if (units.length != 1) throw const StoreApiError('SCALE_CODE_NOT_UNIQUE');
    add(units.single, weight);
    scanField.clear();
  }

  Future<void> addManually(StoreRecord unit) async {
    final result = await _form(context, unit['description'] as String, [
      ('quantity', 'الكمية أو الوزن بالوحدة ${unit['unit_code']}', '1'),
    ]);
    if (result != null) add(unit, milli(result['quantity'] as String));
  }

  Future<void> serial() async {
    final result = await _form(context, 'منفذ الميزان', [
      ('port', 'منفذ COM', 'COM3'),
    ]);
    if (result == null) return;
    final port = result['port'] as String;
    if (!RegExp(r'^COM[1-9][0-9]*$', caseSensitive: false).hasMatch(port)) {
      throw const StoreApiError('INVALID_SCALE_PORT');
    }
    await scaleSubscription?.cancel();
    scaleBuffer = '';
    scaleSubscription = const Utf8Decoder(allowMalformed: true)
        .bind(scale.open(port))
        .listen(
          onScale,
          onError: (Object error) {
            if (mounted) setState(() => status = 'انقطع اتصال الميزان.');
          },
        );
    if (mounted) setState(() => status = 'الميزان متصل على $port.');
  }

  void onScale(String chunk) {
    scaleBuffer += chunk.replaceAll('\r', '\n');
    if (scaleBuffer.length > 4096) {
      scaleBuffer = '';
      return;
    }
    final parts = scaleBuffer.split('\n');
    scaleBuffer = parts.removeLast();
    final frame = parts.where((part) => part.trim().isNotEmpty).lastOrNull;
    if (frame == null) return;
    final match = RegExp(r'^([^:]{1,80}):\s*([0-9]{1,12}(?:\.[0-9]{1,3})?)$')
        .firstMatch(frame.trim());
    if (match == null || !mounted) return;
    setState(() => _reading = (match[1]!.trim(), milli(match[2]!)));
  }

  (String, String)? _reading;

  Future<void> useScale() async {
    final reading = _reading;
    if (reading == null || register == null) return;
    final chosen = (await lookup(reading.$1))
        .where(
          (unit) => records(unit['keys']).any(
            (key) =>
                key['code'] == reading.$1 &&
                ['plu', 'hotkey'].contains(key['kind']),
          ),
        )
        .toList();
    if (chosen.length != 1) throw const StoreApiError('SCALE_CODE_NOT_UNIQUE');
    add(chosen.single, reading.$2);
    if (mounted) setState(() => _reading = null);
  }

  Future<void> updatePrice(StoreRecord unit) async {
    final price = unit['price_fils'];
    final result = await _form(context, 'سعر ${unit['description']}', [
      ('price', 'السعر بالدينار', price == null ? '' : displayMilli(price)),
    ]);
    if (result == null) return;
    await api.post('/catalog/prices', {
      'itemCode': unit['item_code'],
      'unitCode': unit['unit_code'],
      'expectedPriceFils': price,
      'priceFils': milli(result['price'] as String),
    });
    await loadCatalog();
  }

  Future<void> addCatalogItem() async {
    final result = await _form(context, 'إضافة صنف إلى كتالوج جوافة', [
      ('item', 'رمز صنف يبدأ بـ JW-', 'JW-'),
      ('family', 'رمز عائلة موجودة', ''),
      ('description', 'وصف الصنف', ''),
      ('unit', 'الوحدة: KG أو PCS', ''),
      ('price', 'السعر بالدينار', ''),
      ('tax', 'الضريبة %', ''),
      ('included', 'السعر يشمل الضريبة؟ نعم أو لا', ''),
      ('barcode', 'باركود اختياري؛ اكتب - إن لم يتوفر', '-'),
    ]);
    if (result == null) return;
    final included = result['included'];
    if (included != 'نعم' && included != 'لا') {
      throw const StoreApiError('INVALID_TAX');
    }
    final taxMilli = BigInt.parse(milli(result['tax'] as String));
    if (taxMilli % BigInt.from(10) != BigInt.zero ||
        taxMilli < BigInt.zero ||
        taxMilli > BigInt.from(100000)) {
      throw const StoreApiError('INVALID_TAX');
    }
    await api.post('/catalog/items', {
      'itemCode': (result['item'] as String).trim().toUpperCase(),
      'familyCode': result['family'],
      'description': result['description'],
      'unit': (result['unit'] as String).trim().toUpperCase(),
      'priceFils': milli(result['price'] as String),
      'taxBps': (taxMilli ~/ BigInt.from(10)).toString(),
      'taxIncluded': included == 'نعم',
      if (result['barcode'] != '-') 'barcode': result['barcode'],
    });
    await loadCatalog();
    if (mounted)
      setState(() => status = 'أضيف الصنف إلى كتالوج جوافة المشترك.');
  }

  Future<void> priceHistory() async {
    final events = records((await api.get('/catalog/prices'))['items']);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('سجل الأسعار'),
        content: SizedBox(
          width: 500,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: events.isEmpty
                  ? [const Text('لا توجد تعديلات مسجّلة.')]
                  : [
                      for (final event in events)
                        ListTile(
                          title: Text(
                            '${event['item_code']} · ${event['unit_code']}',
                          ),
                          subtitle: Text(
                            '${event['changed_at']} · ${event['changed_by']}',
                          ),
                          trailing: Text(
                            '${displayMilli(event['previous_price_fils'])} ← ${displayMilli(event['price_fils'])}',
                          ),
                        ),
                    ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  Future<void> openShift() async {
    final result = await _form(context, 'فتح الوردية', [
      ('amount', 'النقد الافتتاحي بالدينار', '0'),
    ]);
    if (result == null) return;
    await api.post('/shifts', {
      'registerId': register,
      'openingFils': milli(result['amount'] as String),
    });
    await refresh();
  }

  Future<void> closeShift() async {
    final result = await _form(context, 'مطابقة وإغلاق الوردية', [
      ('cash', 'النقد المعدود', '0'),
      ('card', 'حصيلة جهاز البنك', '0'),
      ('transfer', 'حصيلة التحويلات', '0'),
    ]);
    if (result == null) return;
    final receipt = await api.post('/shifts/$activeShift/close', {
      for (final method in _methods.keys)
        method: milli(result[method] as String, signed: method != 'cash'),
    });
    await refresh();
    if (mounted) {
      final reconciliation = StoreRecord.from(receipt['reconciliation'] as Map);
      setState(
        () => status = _methods.entries
            .map(
              (entry) =>
                  '${entry.value}: فرق ${displayMilli(reconciliation[entry.key]['differenceFils'])} د.أ',
            )
            .join(' · '),
      );
    }
  }

  Future<void> freeze() async {
    final result = await api.post('/sales', {
      'shiftId': activeShift,
      'lines': cart.map((row) => Map.of(row)..remove('description')).toList(),
    });
    if (mounted)
      setState(() {
        quote = result;
        cart.clear();
      });
  }

  Future<List<StoreRecord>?> payments(
    String total, {
    bool refund = false,
  }) async {
    final fields = <_Field>[
      ('cash', 'الحصة النقدية بالدينار', refund ? '' : displayMilli(total)),
      if (!refund) ('tendered', 'النقد المستلم إذا اختلف عن الحصة', ''),
      ('card', 'حصة البطاقة بالدينار', ''),
      (
        'cardReference',
        refund ? 'مرجع رد البطاقة' : 'مرجع إيصال جهاز البنك',
        '',
      ),
      ('cardChannel', 'معرّف جهاز البنك', ''),
      ('transfer', 'حصة التحويل بالدينار', ''),
      ('transferReference', refund ? 'مرجع رد التحويل' : 'مرجع التحويل', ''),
      ('transferChannel', 'معرّف حساب التحصيل', ''),
    ];
    final result = await _form(
      context,
      refund ? 'مردود إلى وسائل الدفع الأصلية' : 'تسجيل التحصيل',
      fields,
      guidance:
          'إجمالي الفاتورة ${displayMilli(total)} د.أ. '
          'راجع إيصال البنك أو التحويل قبل تأكيد الوسيلة. أدخل مرجع العملية فقط.',
      confirmLabel: 'تحققت من كل دفعة، وأي مبالغ خارجية ظاهرة في الإيصالات.',
    );
    if (result == null) return null;
    return [
      for (final method in _methods.keys)
        if ((result[method] as String).isNotEmpty &&
            milli(result[method] as String) != '0')
          {
            'method': method,
            'amountFils': milli(result[method] as String),
            if (method != 'cash') ...{
              'reference': result['${method}Reference'],
              'channel': result['${method}Channel'],
              'externallyConfirmed': result['checked'],
            },
            if (method == 'cash' &&
                !refund &&
                (result['tendered'] as String).isNotEmpty)
              'tenderedFils': milli(result['tendered'] as String),
          },
    ];
  }

  Future<void> settle() async {
    final current = quote!;
    final paid = await payments(current['totalFils'] as String);
    if (paid == null) return;
    try {
      final receipt = await api.confirmPayment(
        current['documentId'] as String,
        paid,
      );
      await acceptReceipt(receipt);
    } finally {
      if (api.isSignedIn && mounted) {
        final pending = await api.pendingPayment() != null;
        if (mounted) setState(() => pendingPayment = pending);
      }
    }
  }

  Future<void> acceptReceipt(StoreRecord receipt) async {
    if (!mounted) return;
    setState(() {
      quote = null;
      pendingPayment = false;
      status = receipt['changeFils'] == null
          ? 'سُجل المردود.'
          : 'سُجلت الفاتورة. الباقي ${displayMilli(receipt['changeFils'])} د.أ';
    });
    await refresh();
  }

  Future<void> cancelQuote() async {
    final result = await _form(context, 'إلغاء فاتورة مثبتة', [
      ('reason', 'السبب', ''),
    ], confirmLabel: 'أؤكد أنه لم يُحصّل أي مبلغ لهذه الفاتورة.');
    if (result == null) return;
    await api.post('/documents/${quote!['documentId']}/cancel', {
      'reason': result['reason'],
      'noPaymentCollected': result['checked'],
    });
    if (mounted) setState(() => quote = null);
    await refresh();
  }

  Future<void> refund(StoreRecord row) async {
    final result = await _form(context, 'رد الفاتورة كاملة', [
      ('reason', 'سبب المردود', ''),
    ]);
    if (result == null || !mounted) return;
    final data = row['data'] as Map;
    final paid = await payments(data['totalFils'] as String, refund: true);
    if (paid == null) return;
    try {
      final receipt = await api.recordTender(
        row['document_id'] as String,
        'refund',
        {'shiftId': activeShift, 'reason': result['reason'], 'payments': paid},
      );
      await acceptReceipt(receipt);
    } finally {
      if (api.isSignedIn && mounted) {
        final pending = await api.pendingPayment() != null;
        if (mounted) setState(() => pendingPayment = pending);
      }
    }
  }

  Future<void> configureCamera() async {
    final result = await _form(
      context,
      'ربط كاميرا بالصندوق',
      [('stream', 'القناة المهيأة على الخادم', streams.first)],
      choices: {
        'stream': {for (final stream in streams) stream: stream},
      },
      guidance: 'المشاهدة متاحة عبر زر البث. لتفعيل الرجوع إلى التسجيل، اختر «نعم» في الخطوة التالية.',
    );
    if (result == null || !mounted) return;
    final playback = await _form(
      context,
      'تسجيلات جهاز الكاميرات',
      [('mode', 'فتح التسجيل عند وقت الفاتورة', 'off')],
      choices: const {
        'mode': {'on': 'نعم، المسجّل يدعمها', 'off': 'بث مباشر فقط'},
      },
    );
    if (playback == null) return;
    await api.post('/cameras', {
      'registerId': register,
      'streamKey': result['stream'],
      'playback': playback['mode'] == 'on',
    });
    await refresh();
  }

  Future<void> viewCamera() async {
    final result = await api.post('/cameras/view', {'registerId': register});
    if (!await launchUrl(
      api.cameraView(result['viewPath'] as String),
      mode: LaunchMode.externalApplication,
    )) {
      throw const StoreApiError('CAMERA_NOT_AVAILABLE');
    }
  }

  Future<void> playback(StoreRecord row) async {
    final result = await api.get('/documents/${row['document_id']}/camera');
    final raw = result['playbackUrl'] as String?;
    final link = raw == null ? null : Uri.parse(raw);
    if (link == null ||
        link.scheme != 'https' ||
        link.userInfo.isNotEmpty ||
        !await launchUrl(link, mode: LaunchMode.externalApplication)) {
      throw const StoreApiError('PLAYBACK_NOT_AVAILABLE');
    }
  }

  @override
  Widget build(BuildContext context) {
    final unitRows = items.map(
      (unit) => ListTile(
        title: Text('${unit['description']} · ${unit['item_code']}'),
        subtitle: Text(
          'الوحدة ${unit['unit_code']} · ${records(unit['keys']).map((key) => key['code']).join('، ')}',
        ),
        trailing: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(displayMilli(unit['price_fils'])),
            if (!widget.catalogOnly && canSell)
              IconButton(
                tooltip: 'إضافة إلى السلة',
                onPressed: busy || quote != null || pendingPayment
                    ? null
                    : () => perform(() => addManually(unit)),
                icon: const Icon(Icons.add_shopping_cart),
              ),
            if (widget.catalogOnly && supervisor)
              IconButton(
                tooltip: 'تعديل السعر',
                onPressed: busy ? null : () => perform(() => updatePrice(unit)),
                icon: const Icon(Icons.edit_outlined),
              ),
          ],
        ),
      ),
    );
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        if (busy) const LinearProgressIndicator(),
        if (status != null) Text(status!, semanticsLabel: status),
        if (registers.isNotEmpty)
          DropdownButton<String>(
            value: register,
            isExpanded: true,
            items: registers
                .map(
                  (row) => DropdownMenuItem(
                    value: row['register_id'] as String,
                    child: Text('الصندوق ${row['register_id']}'),
                  ),
                )
                .toList(),
            onChanged:
                busy || quote != null || cart.isNotEmpty || pendingPayment
                ? null
                : (next) {
                    setState(() {
                      register = next;
                      _reading = null;
                    });
                    unawaited(perform(loadCatalog));
                  },
          ),
        if (widget.catalogOnly && supervisor)
          OutlinedButton.icon(
            onPressed: busy ? null : () => perform(addCatalogItem),
            icon: const Icon(Icons.add_box_outlined),
            label: const Text('إضافة صنف'),
          ),
        if (widget.catalogOnly &&
            ['supervisor', 'auditor', 'accountant'].contains(api.role))
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(
              onPressed: busy ? null : () => perform(priceHistory),
              child: const Text('سجل الأسعار'),
            ),
          ),
        OutlinedButton.icon(
          key: const Key('store_update'),
          onPressed: busy ? null : () => perform(refreshFromButton),
          icon: const Icon(Icons.refresh),
          label: const Text('تحديث'),
        ),
        if (!widget.catalogOnly)
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (canSell && activeShift == null)
                FilledButton(
                  onPressed: busy || register == null
                      ? null
                      : () => perform(openShift),
                  child: const Text('فتح وردية'),
                ),
              if (supervisor && activeShift != null)
                OutlinedButton(
                  onPressed: busy ? null : () => perform(closeShift),
                  child: const Text('مطابقة الوردية وإغلاقها'),
                ),
              if (canSell && hasSerialScale)
                OutlinedButton(
                  onPressed: busy ? null : () => perform(serial),
                  child: const Text('ربط الميزان'),
                ),
              if (_reading case (final code, final amount))
                OutlinedButton(
                  onPressed: busy || quote != null
                      ? null
                      : () => perform(useScale),
                  child: Text('استخدام قراءة $code · ${displayMilli(amount)}'),
                ),
              if (supervisor && register != null && streams.isNotEmpty)
                OutlinedButton(
                  onPressed: busy ? null : () => perform(configureCamera),
                  child: const Text('تعيين الكاميرا'),
                ),
              if (cameras.any((row) => row['register_id'] == register))
                OutlinedButton(
                  onPressed: busy ? null : () => perform(viewCamera),
                  child: const Text('مشاهدة البث'),
                ),
            ],
          ),
        if (pendingPayment)
          FilledButton(
            onPressed: busy
                ? null
                : () => perform(() async {
                    await acceptReceipt(await api.resumePayment());
                  }),
            child: const Text('التحقق من التحصيل المعلّق'),
          ),
        if (quote case final current?) ...[
          const Divider(),
          Text('الإجمالي المثبّت ${displayMilli(current['totalFils'])} د.أ'),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: busy || pendingPayment
                    ? null
                    : () => perform(settle),
                child: const Text('تسجيل المدفوعات'),
              ),
              TextButton(
                onPressed: busy || pendingPayment
                    ? null
                    : () => perform(cancelQuote),
                child: const Text('إلغاء التثبيت'),
              ),
            ],
          ),
        ],
        if (cart.isNotEmpty) ...[
          const Divider(),
          for (final (index, line) in cart.indexed)
            ListTile(
              title: Text(line['description'] as String),
              subtitle: Text(displayMilli(line['quantity'])),
              trailing: IconButton(
                onPressed: busy
                    ? null
                    : () => setState(() => cart.removeAt(index)),
                tooltip: 'حذف السطر',
                icon: const Icon(Icons.close),
              ),
            ),
          FilledButton(
            onPressed: busy || activeShift == null || pendingPayment
                ? null
                : () => perform(freeze),
            child: const Text('تثبيت الإجمالي قبل التحصيل'),
          ),
        ],
        if (!widget.catalogOnly && canSell)
          TextField(
            key: const Key('store_barcode'),
            controller: scanField,
            enabled:
                !busy &&
                activeShift != null &&
                quote == null &&
                !pendingPayment,
            textInputAction: TextInputAction.go,
            decoration: const InputDecoration(
              labelText: 'مسح باركود الصنف أو ليبل الميزان',
              prefixIcon: Icon(Icons.qr_code_scanner),
            ),
            onSubmitted: (value) => perform(() => scanBarcode(value)),
          ),
        TextField(
          controller: search,
          decoration: InputDecoration(
            labelText: 'بحث باسم الصنف أو رمزه أو الباركود أو اختصار الميزان',
            suffixIcon: IconButton(
              onPressed: busy ? null : () => perform(loadCatalog),
              icon: const Icon(Icons.search),
              tooltip: 'بحث',
            ),
          ),
          onSubmitted: (_) => perform(loadCatalog),
        ),
        ...unitRows,
        if (cursor != null)
          TextButton(
            onPressed: busy
                ? null
                : () => perform(() => loadCatalog(next: true)),
            child: const Text('عرض المزيد'),
          ),
        if (!widget.catalogOnly && sales.isNotEmpty) ...[
          const Divider(),
          const Text('أحدث الفواتير'),
          for (final row in sales)
            ListTile(
              title: Text('${displayMilli(row['data']['totalFils'])} د.أ'),
              subtitle: Text(
                row['posted_at'] != null
                    ? 'مرحّلة'
                    : row['cancelled'] != null
                    ? 'ملغاة'
                    : 'مثبّتة',
              ),
              trailing: Wrap(
                children: [
                  if (canSell &&
                      row['posted_at'] == null &&
                      row['cancelled'] == null &&
                      row['shift_id'] == activeShift)
                    TextButton(
                      onPressed: busy || quote != null || pendingPayment
                          ? null
                          : () => setState(() {
                              quote = {
                                'documentId': row['document_id'],
                                ...(row['data'] as Map).cast<String, dynamic>(),
                              };
                            }),
                      child: const Text('متابعة'),
                    ),
                  if (supervisor &&
                      row['posted_at'] != null &&
                      activeShift != null &&
                      !pendingPayment)
                    TextButton(
                      onPressed: busy ? null : () => perform(() => refund(row)),
                      child: const Text('مردود'),
                    ),
                  if ((supervisor || api.role == 'auditor') &&
                      (row['posting'] as Map?)?['camera'] != null)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => perform(() => playback(row)),
                      child: const Text('التسجيل'),
                    ),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

class _StoreFinance extends StatefulWidget {
  final StoreGateway api;
  final bool reportsOnly;
  final VoidCallback onSessionChange;
  const _StoreFinance({
    super.key,
    required this.api,
    required this.reportsOnly,
    required this.onSessionChange,
  });

  @override
  State<_StoreFinance> createState() => _StoreFinanceState();
}

class _StoreFinanceState extends State<_StoreFinance> {
  StoreGateway get api => widget.api;
  List<StoreRecord> documents = [];
  StoreRecord? report;
  String? status;
  bool busy = false;
  String? filter;
  bool get canPrepare => ['accountant', 'supervisor'].contains(api.role);

  @override
  void initState() {
    super.initState();
    unawaited(perform(refresh));
  }

  Future<void> perform(Future<void> Function() operation) async {
    if (busy || !mounted) return;
    setState(() {
      busy = true;
      status = null;
    });
    try {
      await operation();
    } catch (error) {
      if (mounted) setState(() => status = _errorText(error));
    } finally {
      if (mounted) {
        setState(() => busy = false);
        if (!api.isSignedIn) widget.onSessionChange();
      }
    }
  }

  Future<void> refreshFromButton() async {
    final message = await _refreshMessages(
      api,
      refresh,
      mayOpenUpdate: () => true,
      stillMounted: () => mounted,
    );
    if (mounted) setState(() => status = message);
  }

  Future<void> refresh() async {
    if (widget.reportsOnly) {
      final result = await api.get('/reports');
      if (mounted) setState(() => report = result);
    } else {
      final result = await api.get('/documents', {
        if (filter != null) 'kind': filter!,
      });
      if (mounted) setState(() => documents = records(result['items']));
    }
  }

  Future<void> sealBusinessDay() async {
    final result = await _form(context, 'إغلاق يوم العمل نهائيًا', [
      ('businessDate', 'تاريخ يوم العمل YYYY-MM-DD', ''),
      ('confirmation', 'اكتب «إغلاق» لتأكيد عدم إمكانية تعديل يوم العمل', ''),
    ]);
    if (result == null || result['confirmation'] != 'إغلاق') return;
    final receipt = await api.post('/business-days/seal', {
      'businessDate': result['businessDate'],
    });
    if (mounted) {
      setState(
        () => status =
            'تثبّت يوم ${receipt['businessDate']} · الورديات ${receipt['shiftCount']}.',
      );
    }
  }

  Future<void> period() async {
    final data = await _form(context, 'فترة التقرير', [
      ('from', 'من تاريخ YYYY-MM-DD', report?['from'] as String? ?? ''),
      ('to', 'إلى تاريخ YYYY-MM-DD', report?['to'] as String? ?? ''),
    ]);
    if (data == null) return;
    final result = await api.get('/reports', {
      'from': data['from'] as String,
      'to': data['to'] as String,
    });
    if (mounted) setState(() => report = result);
  }

  Future<void> expense() async {
    final result = await _form(
      context,
      'تسجيل مصروف',
      [
        ('description', 'بيان المصروف', ''),
        ('account', 'حساب المصروف', '6100'),
        ('amount', 'المبلغ بالدينار', ''),
        ('settlement', 'التسوية', 'cash'),
      ],
      choices: {
        'account': {
          for (final code in ['6100', '6110', '6120', '6130'])
            code: _accounts[code]!,
        },
        'settlement': _settlements,
      },
    );
    if (result == null) return;
    await api.post('/expenses', {
      'description': result['description'],
      'account': result['account'],
      'amountFils': milli(result['amount'] as String),
      'settlement': result['settlement'],
    });
    await refresh();
  }

  Future<List<StoreRecord>?> enterLines(
    String title,
    List<_Field> fields,
    StoreRecord Function(StoreRecord) pack, {
    Map<String, Map<String, String>> choices = const {},
  }) async {
    final lines = <StoreRecord>[];
    while (mounted && lines.length < 100) {
      final line = await _form(
        context,
        '$title ${lines.length + 1}',
        fields,
        choices: choices,
        addAnother: true,
      );
      if (line == null) return null;
      lines.add(pack(line));
      if (line['another'] != true) return lines;
    }
    return lines;
  }

  Future<void> journal() async {
    final head = await _form(context, 'تسجيل قيد', [
      ('description', 'البيان', ''),
    ]);
    if (head == null || !mounted) return;
    final lines = await enterLines(
      'سطر القيد',
      [
        ('account', 'الحساب', '6100'),
        ('debit', 'مدين بالدينار', '0'),
        ('credit', 'دائن بالدينار', '0'),
      ],
      (line) => {
        'account': line['account'],
        'debitFils': milli(line['debit'] as String),
        'creditFils': milli(line['credit'] as String),
      },
      choices: {'account': _accounts},
    );
    if (lines == null) return;
    await api.post('/journals', {
      'description': head['description'],
      'lines': lines,
    });
    await refresh();
  }

  Future<void> opening() async {
    final head = await _form(context, 'رصيد مخزون افتتاحي', [
      ('source', 'مرجع الجرد أو كشف المصدر', ''),
    ]);
    if (head == null || !mounted) return;
    final lines = await enterLines(
      'رصيد الصنف',
      [
        ('item', 'رمز المادة', ''),
        ('quantity', 'الكمية بالوحدة الأساسية', ''),
        ('cost', 'قيمة الرصيد بالدينار إن كانت موثقة', ''),
      ],
      (line) => {
        'itemCode': line['item'],
        'quantity': milli(line['quantity'] as String),
        'costFils': line['cost'] == '' ? null : milli(line['cost'] as String),
      },
    );
    if (lines == null) return;
    await api.post('/opening', {'source': head['source'], 'lines': lines});
    await refresh();
  }

  Future<void> purchase() async {
    final response = await api.get('/suppliers');
    final vendors = {
      for (final vendor in records(response['items']))
        vendor['supplier_id'] as String: vendor['legal_name'] as String,
    };
    if (vendors.isEmpty) throw const StoreApiError('SUPPLIER_NOT_FOUND');
    if (!mounted) return;
    final head = await _form(
      context,
      'فاتورة مشتريات',
      [
        ('supplier', 'المورّد', vendors.keys.first),
        ('invoice', 'رقم فاتورة المورد', ''),
        ('date', 'تاريخ الفاتورة YYYY-MM-DD', ''),
        ('settlement', 'التسوية', 'payable'),
      ],
      choices: {'supplier': vendors, 'settlement': _settlements},
    );
    if (head == null || !mounted) return;
    final lines = await enterLines(
      'سطر المشتريات',
      [
        ('item', 'رمز المادة', ''),
        ('unit', 'رمز الوحدة', ''),
        ('quantity', 'الكمية', '1'),
        ('net', 'قيمة السطر قبل الضريبة بالدينار', ''),
        ('tax', 'الضريبة بالدينار', '0'),
      ],
      (line) => {
        'itemCode': line['item'],
        'unitCode': line['unit'],
        'quantity': milli(line['quantity'] as String),
        'netFils': milli(line['net'] as String),
        'taxFils': milli(line['tax'] as String),
      },
    );
    if (lines == null) return;
    await api.post('/purchases', {
      'supplierId': head['supplier'],
      'invoiceNumber': head['invoice'],
      'invoiceDate': head['date'],
      'settlement': head['settlement'],
      'lines': lines,
    });
    await refresh();
  }

  Future<void> approve(StoreRecord row) async {
    final accepted = await _form(
      context,
      'اعتماد ${_kinds[row['kind']]}',
      [],
      guidance: 'سيُرحّل المستند إلى الحسابات ويظهر في تقارير الفرع.',
      confirmLabel: 'راجعت بيانات المستند.',
    );
    if (accepted == null) return;
    await api.post('/documents/${row['document_id']}/approve', {});
    await refresh();
  }

  Future<void> reverse(StoreRecord row) async {
    final data = await _form(context, 'تسجيل قيد عكسي', [
      ('reason', 'سبب التصحيح', ''),
    ], confirmLabel: 'راجعت المستند والرصيد المتأثر.');
    if (data == null) return;
    await api.post('/documents/${row['document_id']}/reverse', {
      'reason': data['reason'],
    });
    await refresh();
  }

  Future<void> details(StoreRecord row) async {
    final data = row['data'] as Map;
    final lines = records(data['lines']);
    final values = row['kind'] == 'journal'
        ? lines
              .map(
                (line) =>
                    '${_accounts[line['account']] ?? line['account']} · '
                    'مدين ${displayMilli(line['debitFils'])} · دائن ${displayMilli(line['creditFils'])}',
              )
              .toList()
        : lines
              .map(
                (line) =>
                    'المادة ${line['itemCode']} ${line['unitCode'] ?? ''} · '
                    'الكمية ${displayMilli(line['quantity'])} · القيمة '
                    '${displayMilli(line['netFils'] ?? line['costFils'])}',
              )
              .toList();
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_kinds[row['kind']] ?? ''),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final key in [
                'description',
                'source',
                'supplierName',
                'reference',
                'invoiceDate',
                'reason',
              ])
                if (data[key] != null) Text(data[key].toString()),
              if (data['totalFils'] != null)
                Text('الإجمالي ${displayMilli(data['totalFils'])} د.أ'),
              for (final value in values) Text(value),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  Widget row(String label, Object? amount) => ListTile(
    title: Text(label),
    trailing: Text(
      amount == null ? 'غير مكتمل' : '${displayMilli(amount)} د.أ',
    ),
  );

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        if (busy) const LinearProgressIndicator(),
        if (status != null) Text(status!, semanticsLabel: status),
        OutlinedButton.icon(
          key: const Key('store_update'),
          onPressed: busy ? null : () => perform(refreshFromButton),
          icon: const Icon(Icons.refresh),
          label: const Text('تحديث'),
        ),
        if (widget.reportsOnly && api.role == 'supervisor')
          OutlinedButton(
            onPressed: busy ? null : () => perform(sealBusinessDay),
            child: const Text('إغلاق يوم العمل'),
          ),
        if (widget.reportsOnly) ...[
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(
              onPressed: busy ? null : () => perform(period),
              child: const Text('اختيار الفترة'),
            ),
          ),
          if (report case final range?) ...[
            Text(
              '${range['from']} — ${range['to']}',
              textDirection: TextDirection.ltr,
            ),
            row('إجمالي البيع', range['grossSalesFils']),
            row('المردودات', range['refundsFils']),
            row('صافي المبيعات', range['netSalesFils']),
            for (final method in _methods.entries)
              row('تحصيل ${method.value}', range['paymentsFils'][method.key]),
            row('المشتريات', range['purchasesFils']),
            row('المصاريف', range['expensesFils']),
            row('تكلفة البضاعة الموثّقة', range['knownCostFils']),
            row('مجمل الربح', range['grossProfitFils']),
            row('صافي النتيجة', range['netResultFils']),
            if (range['costsComplete'] == false)
              const Text('تتضمن الفترة مبيعات أو مردودات بتكلفة غير موثّقة.'),
          ],
        ] else ...[
          if (canPrepare)
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final (action, title)
                    in <(Future<void> Function(), String)>[
                      (purchase, 'تسجيل مشتريات'),
                      (expense, 'تسجيل مصروف'),
                      (journal, 'تسجيل قيد'),
                      (opening, 'رصيد افتتاحي'),
                    ])
                  FilledButton(
                    onPressed: busy ? null : () => perform(action),
                    child: Text(title),
                  ),
              ],
            ),
          const SizedBox(height: 12),
          DropdownButton<String?>(
            value: filter,
            hint: const Text('كل المستندات'),
            items: [
              const DropdownMenuItem(value: null, child: Text('كل المستندات')),
              for (final key in [
                'purchase',
                'expense',
                'journal',
                'opening',
                'reversal',
              ])
                DropdownMenuItem(value: key, child: Text(_kinds[key]!)),
            ],
            onChanged: busy
                ? null
                : (value) {
                    setState(() => filter = value);
                    unawaited(perform(refresh));
                  },
          ),
          for (final row in documents)
            ListTile(
              title: Text(_kinds[row['kind']] ?? ''),
              subtitle: Text(
                row['posted_at'] == null
                    ? row['cancelled'] == null
                          ? 'مسودة'
                          : 'ملغى'
                    : 'مرحّل',
              ),
              onTap: () => details(row),
              trailing:
                  api.role == 'supervisor' &&
                      row['posted_at'] == null &&
                      row['cancelled'] == null &&
                      [
                        'purchase',
                        'expense',
                        'journal',
                        'opening',
                      ].contains(row['kind'])
                  ? TextButton(
                      onPressed: busy
                          ? null
                          : () => perform(() => approve(row)),
                      child: const Text('اعتماد'),
                    )
                  : api.role == 'supervisor' &&
                        row['posted_at'] != null &&
                        ['purchase', 'expense', 'journal'].contains(row['kind'])
                  ? TextButton(
                      onPressed: busy
                          ? null
                          : () => perform(() => reverse(row)),
                      child: const Text('قيد عكسي'),
                    )
                  : null,
            ),
        ],
      ],
    );
  }
}
