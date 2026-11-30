import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win;

bool get hasSerialScale => Platform.isWindows;

class StoreScalePort {
  static const _bufferSize = 4096;
  static const _binaryMode = 1;
  static const _assertDtr = 1 << 4;
  static const _assertRts = 1 << 12;

  int? _handle;
  Timer? _timer;
  StreamController<Uint8List>? _reading;

  Stream<Uint8List> open(String name) {
    close();
    if (!hasSerialScale) throw UnsupportedError('SERIAL_UNAVAILABLE');
    if (!RegExp(r'^COM[1-9][0-9]*$', caseSensitive: false).hasMatch(name)) {
      throw ArgumentError.value(name, 'name', 'INVALID_SCALE_PORT');
    }

    final path = (r'\\.\' + name.toUpperCase()).toNativeUtf16();
    try {
      final handle = win.CreateFile(
        path,
        win.GENERIC_READ | win.GENERIC_WRITE,
        0,
        nullptr,
        win.OPEN_EXISTING,
        0,
        0,
      );
      if (handle == win.INVALID_HANDLE_VALUE) {
        throw _portError('SCALE_PORT_OPEN_FAILED');
      }
      _handle = handle;
      _configure(handle);
      final reading = StreamController<Uint8List>();
      _reading = reading;
      _timer = Timer.periodic(
        const Duration(milliseconds: 100),
        (_) => _poll(),
      );
      return reading.stream;
    } catch (_) {
      close();
      rethrow;
    } finally {
      calloc.free(path);
    }
  }

  void _configure(int handle) {
    final config = calloc<win.DCB>();
    final timeouts = calloc<win.COMMTIMEOUTS>();
    try {
      config.ref.DCBlength = sizeOf<win.DCB>();
      if (win.GetCommState(handle, config) == 0) {
        throw _portError('SCALE_PORT_CONFIG_FAILED');
      }
      config.ref
        ..BaudRate = 9600
        ..ByteSize = 8
        ..Parity = 0
        ..StopBits = 0
        ..bitfield = _binaryMode | _assertDtr | _assertRts;
      if (win.SetCommState(handle, config) == 0) {
        throw _portError('SCALE_PORT_CONFIG_FAILED');
      }

      // With the two total timeouts zero, MAXDWORD makes ReadFile return
      // immediately with any bytes already available from the scale.
      timeouts.ref.ReadIntervalTimeout = 0xffffffff;
      if (win.SetCommTimeouts(handle, timeouts) == 0) {
        throw _portError('SCALE_PORT_TIMEOUT_FAILED');
      }
    } finally {
      calloc.free(config);
      calloc.free(timeouts);
    }
  }

  void _poll() {
    final handle = _handle;
    final reading = _reading;
    if (handle == null || reading == null) return;

    final bytes = calloc<Uint8>(_bufferSize);
    final readCount = calloc<Uint32>();
    try {
      if (win.ReadFile(handle, bytes, _bufferSize, readCount, nullptr) == 0) {
        reading.addError(_portError('SCALE_PORT_READ_FAILED'));
        close();
      } else if (readCount.value != 0) {
        reading.add(Uint8List.fromList(bytes.asTypedList(readCount.value)));
      }
    } finally {
      calloc.free(bytes);
      calloc.free(readCount);
    }
  }

  FileSystemException _portError(String message) => FileSystemException(
    message,
    null,
    OSError('Windows COM', win.GetLastError()),
  );

  void close() {
    _timer?.cancel();
    _timer = null;
    final reading = _reading;
    _reading = null;
    if (reading != null) unawaited(reading.close());

    final handle = _handle;
    _handle = null;
    if (handle != null) win.CloseHandle(handle);
  }
}
