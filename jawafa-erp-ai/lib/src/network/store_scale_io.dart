import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_libserialport/flutter_libserialport.dart';

bool get hasSerialScale => Platform.isWindows;

class StoreScalePort {
  SerialPort? _port;
  SerialPortReader? _reader;

  Stream<Uint8List> open(String name) {
    close();
    if (!hasSerialScale) throw UnsupportedError('SERIAL_UNAVAILABLE');
    final port = SerialPort(name);
    if (!port.openReadWrite()) {
      port.dispose();
      throw StateError('SCALE_PORT_OPEN_FAILED');
    }
    _port = port;
    try {
      final config = SerialPortConfig();
      try {
        config
          ..baudRate = 9600
          ..bits = 8
          ..stopBits = 1
          ..parity = SerialPortParity.none
          ..setFlowControl(SerialPortFlowControl.none);
        port.config = config;
      } finally {
        config.dispose();
      }
      final reader = SerialPortReader(port);
      _reader = reader;
      return reader.stream;
    } catch (_) {
      close();
      rethrow;
    }
  }

  void close() {
    _reader?.close();
    _reader = null;
    final port = _port;
    _port = null;
    if (port != null) {
      try {
        port.close();
      } finally {
        port.dispose();
      }
    }
  }
}
