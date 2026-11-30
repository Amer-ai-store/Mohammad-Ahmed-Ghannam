import 'dart:typed_data';

bool get hasSerialScale => false;

class StoreScalePort {
  Stream<Uint8List> open(String name) =>
      throw UnsupportedError('SERIAL_UNAVAILABLE');
  void close() {}
}
