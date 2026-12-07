import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'store_release_platform.dart';

const _embedded = String.fromEnvironment('ERP_RELEASE_VERSION');

enum StoreReleaseState { current, staged, available, unavailable }

class StoreReleaseResult {
  final StoreReleaseState state;
  final String? version;
  const StoreReleaseResult(this.state, [this.version]);
}

List<int>? releaseParts(Object? text) {
  if (text is! String ||
      !RegExp(
        r'^(0|[1-9][0-9]{0,7})\.(0|[1-9][0-9]{0,7})\.(0|[1-9][0-9]{0,7})$',
      ).hasMatch(text) ||
      text.trim() != text) {
    return null;
  }
  return text.split('.').map(int.parse).toList(growable: false);
}

StoreReleaseResult compareRelease(Object? installed, Object? offered) {
  final a = releaseParts(installed), b = releaseParts(offered);
  if (a == null || b == null) {
    return const StoreReleaseResult(StoreReleaseState.unavailable);
  }
  for (var i = 0; i < 3; i++) {
    if (b[i] > a[i]) {
      return StoreReleaseResult(StoreReleaseState.available, offered as String);
    }
    if (b[i] < a[i]) {
      return const StoreReleaseResult(StoreReleaseState.unavailable);
    }
  }
  return const StoreReleaseResult(StoreReleaseState.current);
}

Future<StoreReleaseResult> checkStoreRelease(Uri origin) async {
  const unavailable = StoreReleaseResult(StoreReleaseState.unavailable);
  if (origin.scheme != 'https' ||
      !origin.hasAuthority ||
      origin.userInfo.isNotEmpty ||
      releaseParts(_embedded) == null)
    return unavailable;
  try {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      return switch (await checkWindowsLauncher()) {
        0 => const StoreReleaseResult(StoreReleaseState.current),
        10 => const StoreReleaseResult(StoreReleaseState.staged),
        _ => unavailable,
      };
    }
    if (!kIsWeb && defaultTargetPlatform != TargetPlatform.android) {
      return unavailable;
    }
    final client = http.Client();
    try {
      final request =
          http.Request('GET', origin.resolve('/releases/jawafa-clients.json'))
            ..followRedirects = false
            ..headers['cache-control'] = 'no-cache';
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return unavailable;
      final data = <int>[];
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 6),
      )) {
        if (data.length + chunk.length > 4096) return unavailable;
        data.addAll(chunk);
      }
      final manifest = jsonDecode(utf8.decode(data));
      if (manifest is! Map || manifest['schema'] != 1) return unavailable;
      return compareRelease(_embedded, manifest[kIsWeb ? 'web' : 'android']);
    } finally {
      client.close();
    }
  } catch (_) {
    return unavailable;
  }
}

Future<bool> openStoreUpdate(Uri origin, String version) async {
  if (origin.scheme != 'https' ||
      !origin.hasAuthority ||
      origin.userInfo.isNotEmpty ||
      releaseParts(version) == null)
    return false;
  if (kIsWeb)
    return Uri.base.origin == origin.origin && reloadStoreWeb(version);
  if (defaultTargetPlatform != TargetPlatform.android) return false;
  // Android Package Installer requires the matching app identity and signing key.
  // We don't silently replace the currently running app.
  return launchUrl(
    origin.resolve('/releases/Jawafa-ERP-$version.apk'),
    mode: LaunchMode.externalApplication,
  );
}

class StoreRefreshResult {
  final Object? dataError;
  final StoreReleaseResult release;
  const StoreRefreshResult(this.dataError, this.release);
}

Future<StoreRefreshResult> refreshStore({
  required Future<void> Function() sync,
  required Future<StoreReleaseResult> Function() check,
}) async {
  final update = Future<StoreReleaseResult>.sync(check).then(
    (result) => result,
    onError: (Object _) =>
        const StoreReleaseResult(StoreReleaseState.unavailable),
  );
  Object? error;
  try {
    await sync();
  } catch (problem) {
    error = problem;
  }
  return StoreRefreshResult(error, await update);
}
