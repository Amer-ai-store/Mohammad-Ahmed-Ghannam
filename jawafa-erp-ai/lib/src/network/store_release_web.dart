import 'dart:js_interop';

@JS('window.location.replace')
external void _replace(JSString url);

Future<int?> checkWindowsLauncher() async => null;

bool reloadStoreWeb(String build) {
  final current = Uri.base;
  if (current.scheme != 'https') return false;
  final refreshed = current.replace(
    queryParameters: {...current.queryParameters, 'jawafa_build': build},
  );
  // Avoid looping if a stale deployment is being served.
  if (refreshed == current) return false;
  _replace(refreshed.toString().toJS);
  return true;
}
