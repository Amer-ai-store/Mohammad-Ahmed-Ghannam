import 'dart:io';

Future<int?> checkWindowsLauncher() async {
  if (!Platform.isWindows) return null;
  // Official setup layout: {app}/versions/{version}/jawafa_erp_ai.exe.
  // No PATH lookup, shell, remote command, or caller-selected executable.
  final exe = File(Platform.resolvedExecutable);
  final versions = exe.parent.parent;
  if (!RegExp(
        r'^[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}$',
      ).hasMatch(exe.parent.uri.pathSegments.where((x) => x.isNotEmpty).last) ||
      versions.uri.pathSegments.where((x) => x.isNotEmpty).last != 'versions') {
    return null;
  }
  final launcher = File.fromUri(
    versions.parent.uri.resolve('JawafaLauncher.exe'),
  );
  if (!await launcher.exists()) return null;
  // The installed launcher validates the publisher, signed metadata and package.
  final result = await Process.run(launcher.path, [
    '--check-update',
  ]).timeout(const Duration(minutes: 3));
  return result.exitCode;
}

bool reloadStoreWeb(String build) => false;
