import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class StoreApiError implements Exception {
  final String code;
  final int? status;
  const StoreApiError(this.code, [this.status]);

  @override
  String toString() => code;
}

typedef StoreRecord = Map<String, dynamic>;

class StoreGateway {
  final Uri origin;
  final String tenant;
  final http.Client _client;
  late final SharedPreferencesAsync _preferences = SharedPreferencesAsync();
  String? _token;
  String? _subject;
  String? branch;
  String? role;

  StoreGateway(this.origin, this.tenant, {http.Client? client})
    : _client = client ?? http.Client() {
    if (origin.scheme != 'https' ||
        !origin.hasAuthority ||
        origin.userInfo.isNotEmpty ||
        origin.path.isNotEmpty && origin.path != '/' ||
        origin.hasQuery ||
        origin.hasFragment ||
        !RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(tenant)) {
      throw ArgumentError('INVALID_STORE_GATEWAY_CONFIGURATION');
    }
  }

  static StoreGateway? configured() {
    const address = String.fromEnvironment('ERP_BASE_URL');
    const tenant = String.fromEnvironment('ERP_TENANT_ID');
    if (address.isEmpty || tenant.isEmpty) return null;
    return StoreGateway(Uri.parse(address), tenant);
  }

  bool get isSignedIn => _token != null;

  void logout() {
    _token = null;
    _subject = null;
    branch = null;
    role = null;
  }

  void close() => _client.close();

  Future<StoreRecord> begin() => _request('POST', '/session/start', body: {});

  Future<StoreRecord> poll(String handle) async {
    final result = await _request(
      'POST',
      '/session/poll',
      body: {'handle': handle},
    );
    if (result['status'] == 'active' && result['accessToken'] is String) {
      final token = result['accessToken'] as String;
      try {
        final parts = token.split('.');
        final claims =
            jsonDecode(
                  utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
                )
                as Map;
        _subject = claims['sub'] as String;
        _token = token;
      } catch (_) {
        logout();
        throw const StoreApiError('INVALID_ACCESS_TOKEN');
      }
    }
    return result;
  }

  Future<List<StoreRecord>> branches() async {
    final result = await get('/branches');
    role = result['role'] as String?;
    return records(result['items']);
  }

  Future<StoreRecord> get(String path, [Map<String, String>? query]) =>
      _request('GET', path, query: query);

  Future<StoreRecord> post(String path, StoreRecord data, {String? key}) =>
      _request('POST', path, body: data, key: key ?? createRequestId());

  String _pendingKey() =>
      'store.pending.v1.${origin.authority}:$tenant:$branch:$_subject';

  Future<StoreRecord?> pendingPayment() async {
    final saved = await _preferences.getString(_pendingKey());
    return saved == null ? null : StoreRecord.from(jsonDecode(saved) as Map);
  }

  Future<StoreRecord> confirmPayment(
    String document,
    List<StoreRecord> paymentLines,
  ) => recordTender(document, 'confirm', {'payments': paymentLines});

  Future<StoreRecord> recordTender(
    String document,
    String action,
    StoreRecord body,
  ) async {
    if (!['confirm', 'refund'].contains(action))
      throw const StoreApiError('INVALID_TENDER_ACTION');
    final storageKey = _pendingKey();
    if (await pendingPayment() != null) {
      throw const StoreApiError('PENDING_PAYMENT_MUST_BE_RESOLVED');
    }
    if (storageKey != _pendingKey())
      throw const StoreApiError('SESSION_CHANGED');
    final pending = {
      'document': document,
      'key': createRequestId(),
      'action': action,
      'body': body,
    };
    await _preferences.setString(storageKey, jsonEncode(pending));
    if (storageKey != _pendingKey())
      throw const StoreApiError('SESSION_CHANGED');
    return resumePayment(pendingRecord: pending, checkReceipt: false);
  }

  Future<StoreRecord> resumePayment({
    StoreRecord? pendingRecord,
    bool checkReceipt = true,
  }) async {
    final storageKey = _pendingKey();
    final saved = pendingRecord ?? await pendingPayment();
    if (saved == null) throw const StoreApiError('NO_PENDING_PAYMENT');
    if (storageKey != _pendingKey())
      throw const StoreApiError('SESSION_CHANGED');
    final key = saved['key'] as String;
    if (checkReceipt) {
      try {
        final receipt = await get('/requests/$key');
        await _preferences.remove(storageKey);
        return receipt;
      } on StoreApiError catch (error) {
        if (error.status != 404) rethrow;
      }
    }
    try {
      if (storageKey != _pendingKey())
        throw const StoreApiError('SESSION_CHANGED');
      final action = saved['action'] ?? 'confirm';
      if (!['confirm', 'refund'].contains(action))
        throw const StoreApiError('INVALID_TENDER_ACTION');
      final result = await post(
        '/documents/${saved['document']}/$action',
        StoreRecord.from(saved['body'] as Map),
        key: key,
      );
      await _preferences.remove(storageKey);
      return result;
    } on StoreApiError catch (error) {
      final status = error.status;
      if (status != null &&
          status >= 400 &&
          status < 500 &&
          ![401, 403, 429].contains(status) &&
          error.code != 'DOCUMENT_IS_FINAL') {
        await _preferences.remove(storageKey);
      }
      rethrow;
    }
  }

  Uri cameraView(String path) {
    final url = origin.resolve(path);
    if (url.origin != origin.origin ||
        !url.path.startsWith('/v1/store/media/')) {
      throw const StoreApiError('INVALID_CAMERA_URL');
    }
    return url;
  }

  Future<StoreRecord> _request(
    String method,
    String path, {
    StoreRecord? body,
    String? key,
    Map<String, String>? query,
  }) async {
    final url = origin.replace(path: '/v1/store$path', queryParameters: query);
    final token = _token;
    final request = http.Request(method, url)..followRedirects = false;
    request.headers.addAll({
      'accept': 'application/json',
      'x-erp-tenant-id': tenant,
      if (token != null) 'authorization': 'Bearer $token',
      if (branch != null) 'x-erp-branch-id': branch!,
      if (key != null) 'idempotency-key': key,
      if (body != null) 'content-type': 'application/json',
    });
    if (body != null) request.body = jsonEncode(body);
    try {
      final response = await _client
          .send(request)
          .timeout(const Duration(seconds: 12));
      final data = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 12),
      )) {
        if (data.length + chunk.length > 1024 * 1024) {
          throw const StoreApiError('RESPONSE_TOO_LARGE');
        }
        data.add(chunk);
      }
      final json = jsonDecode(utf8.decode(data.takeBytes()));
      if (json is! Map) throw const StoreApiError('INVALID_RESPONSE');
      if (response.statusCode != 200) {
        if (response.statusCode == 401) logout();
        throw StoreApiError(
          json['error']?.toString() ?? 'API_REJECTED',
          response.statusCode,
        );
      }
      return StoreRecord.from(json);
    } on StoreApiError {
      rethrow;
    } catch (_) {
      throw const StoreApiError('API_UNAVAILABLE');
    }
  }
}

List<StoreRecord> records(Object? rows) => (rows as List<dynamic>? ?? [])
    .map((row) => StoreRecord.from(row as Map))
    .toList(growable: false);

String createRequestId() {
  final source = Random.secure();
  final bytes = List<int>.generate(16, (_) => source.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

String milli(String input, {bool signed = false}) {
  final arabic = '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹';
  var value = input.trim().replaceAll('٫', '.').replaceAll(',', '.');
  for (var index = 0; index < arabic.length; index++) {
    value = value.replaceAll(arabic[index], (index % 10).toString());
  }
  final match = RegExp(
    r'^(-?)([0-9]{1,12})(?:\.([0-9]{1,3}))?$',
  ).firstMatch(value);
  if (match == null || !signed && match[1] == '-') {
    throw const StoreApiError('INVALID_DECIMAL');
  }
  final units = BigInt.parse(match[2]! + (match[3] ?? '').padRight(3, '0'));
  return (match[1] == '-' ? -units : units).toString();
}

String displayMilli(Object? value) {
  if (value == null) return '—';
  final number = BigInt.parse(value.toString());
  final digits = number.abs().toString().padLeft(4, '0');
  return '${number.isNegative ? '-' : ''}${digits.substring(0, digits.length - 3)}.'
      '${digits.substring(digits.length - 3)}';
}
