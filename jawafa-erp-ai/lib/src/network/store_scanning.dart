/// Observed SA301 label layout, enabled only after the register is mapped.
(String, String)? verifiedSa301Label(String code) {
  if (!RegExp(r'^21[0-9]{11}$').hasMatch(code) || code.length != 13) {
    return null;
  }
  final digits = code.codeUnits.map((c) => c - 48).toList();
  var sum = 0;
  for (var i = 0; i < 12; i++) {
    sum += digits[i] * (i.isEven ? 1 : 3);
  }
  if ((10 - sum % 10) % 10 != digits[12]) return null;
  final plu = int.parse(code.substring(2, 7));
  final grams = int.parse(code.substring(7, 12));
  if (plu == 0 || grams == 0) return null;
  return (plu.toString(), grams.toString());
}
