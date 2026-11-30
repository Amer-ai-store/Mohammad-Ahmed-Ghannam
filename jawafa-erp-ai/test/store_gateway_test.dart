import 'package:flutter_test/flutter_test.dart';
import 'package:jawafa_erp_ai/src/network/store_gateway.dart';

void main() {
  test(
    'money and weight convert from Arabic, Persian and Western digits exactly',
    () {
      expect(milli('٠٫٧٥'), '750');
      expect(milli('۱,۰۹۱'), '1091');
      expect(milli('-1.001', signed: true), '-1001');
      expect(displayMilli('9007199254740993'), '9007199254740.993');
      expect(displayMilli('-600'), '-0.600');
      expect(() => milli('-1'), throwsA(isA<StoreApiError>()));
      expect(() => milli('0.0001'), throwsA(isA<StoreApiError>()));
    },
  );

  test('financial retries use independent UUID v4 request keys', () {
    final values = List.generate(16, (_) => createRequestId());
    expect(values.toSet(), hasLength(16));
    for (final key in values) {
      expect(
        key,
        matches(
          r'^[\da-f]{8}-[\da-f]{4}-4[\da-f]{3}-[89ab][\da-f]{3}-[\da-f]{12}$',
        ),
      );
    }
  });
}
