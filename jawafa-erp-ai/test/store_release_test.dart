import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jawafa_erp_ai/src/network/store_release.dart';
import 'package:jawafa_erp_ai/src/network/store_scanning.dart';

void main() {
  test('SA301 parser validates the known check digit and reads grams', () {
    expect(verifiedSa301Label('2100444016358'), ('444', '1635'));
    expect(verifiedSa301Label('2100444016357'), isNull);
    expect(verifiedSa301Label('2000444016358'), isNull);
  });

  test(
    'versions compare numerically and reject invalid or rollback versions',
    () {
      expect(
        compareRelease('2.9.9', '2.10.0').state,
        StoreReleaseState.available,
      );
      expect(
        compareRelease('2.10.0', '2.10.0').state,
        StoreReleaseState.current,
      );
      expect(
        compareRelease('2.10.0', '2.9.9').state,
        StoreReleaseState.unavailable,
      );
      for (final value in ['../1.2.3', '1.2.3-beta', '01.2.3', '1.2.3\n']) {
        expect(
          compareRelease('1.2.3', value).state,
          StoreReleaseState.unavailable,
        );
      }
    },
  );

  test('one press starts independent data and release operations', () async {
    final release = Completer<StoreReleaseResult>();
    final data = Completer<void>();
    var dataStarted = false, releaseStarted = false;
    final run = refreshStore(
      sync: () {
        dataStarted = true;
        return data.future;
      },
      check: () {
        releaseStarted = true;
        return release.future;
      },
    );
    expect(dataStarted, isTrue);
    expect(releaseStarted, isTrue);
    data.complete();
    release.completeError(StateError('offline release channel'));
    final result = await run;
    expect(result.dataError, isNull);
    expect(result.release.state, StoreReleaseState.unavailable);
  });

  test('data failure does not turn a checked release into unknown', () async {
    final result = await refreshStore(
      sync: () async => throw StateError('offline data'),
      check: () async => const StoreReleaseResult(StoreReleaseState.staged),
    );
    expect(result.dataError, isA<StateError>());
    expect(result.release.state, StoreReleaseState.staged);
  });
}
