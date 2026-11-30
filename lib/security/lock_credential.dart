import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// How the app lock is unlocked.
enum LockMethod { pin, pattern }

/// PBKDF2 rounds for new credentials.
///
/// About 45 ms on an Apple M-series core (measured in
/// `test/app_lock_test.dart`); a Cortex-A53/A55 TV box is roughly 6–10 times
/// slower, which keeps an unlock well under half a second. Hashing runs on a
/// background isolate so the pad stays responsive.
const lockHashIterations = 30000;

/// Shortest and longest PIN.
const minPinLength = 4;
const maxPinLength = 6;

/// Fewest dots a pattern must join.
const minPatternDots = 4;

bool isValidPin(String pin) =>
    pin.length >= minPinLength &&
    pin.length <= maxPinLength &&
    pin.codeUnits.every((unit) => unit >= 0x30 && unit <= 0x39);

/// A pattern joins distinct dots of the 3×3 grid, numbered 0–8 row by row.
bool isValidPattern(List<int> dots) =>
    dots.length >= minPatternDots &&
    dots.toSet().length == dots.length &&
    dots.every((dot) => dot >= 0 && dot <= 8);

/// The secret a pattern stands for, such as `0125`.
String patternSecret(List<int> dots) => dots.join();

/// PBKDF2-HMAC-SHA256 (RFC 8018), built on `package:crypto`'s [Hmac].
Uint8List pbkdf2HmacSha256(
  List<int> password,
  List<int> salt, {
  required int iterations,
  int length = 32,
}) {
  if (iterations < 1) throw ArgumentError.value(iterations, 'iterations');
  final hmac = Hmac(sha256, password);
  final output = Uint8List(length);
  final blocks = (length + 31) ~/ 32;
  for (var block = 1; block <= blocks; block++) {
    final first = Uint8List(salt.length + 4)..setAll(0, salt);
    ByteData.sublistView(first).setUint32(salt.length, block);
    var round = hmac.convert(first).bytes;
    final sum = Uint8List.fromList(round);
    for (var i = 1; i < iterations; i++) {
      round = hmac.convert(round).bytes;
      for (var j = 0; j < sum.length; j++) {
        sum[j] ^= round[j];
      }
    }
    final offset = (block - 1) * 32;
    output.setRange(offset, min(offset + 32, length), sum);
  }
  return output;
}

/// Derives the stored hash of a secret; tests pass a synchronous one.
typedef LockKeyDerivation = Future<Uint8List> Function(
  List<int> secret,
  List<int> salt,
  int iterations,
);

/// Runs PBKDF2 on a background isolate.
Future<Uint8List> deriveInBackground(
  List<int> secret,
  List<int> salt,
  int iterations,
) => Isolate.run(
  () => pbkdf2HmacSha256(secret, salt, iterations: iterations),
  debugName: 'app-lock-hash',
);

/// Runs PBKDF2 on the calling isolate.
Future<Uint8List> deriveInline(
  List<int> secret,
  List<int> salt,
  int iterations,
) async => pbkdf2HmacSha256(secret, salt, iterations: iterations);

/// A salted PBKDF2 hash of the PIN or pattern. The secret itself is never
/// stored.
class LockCredential {
  const LockCredential({
    required this.method,
    required this.length,
    required this.salt,
    required this.iterations,
    required this.hash,
  });

  static const _version = 1;

  final LockMethod method;

  /// Digits in the PIN or dots in the pattern, so a PIN can unlock as soon
  /// as the last digit is entered.
  final int length;
  final Uint8List salt;
  final int iterations;
  final Uint8List hash;

  static List<int> _input(LockMethod method, String secret) =>
      utf8.encode('${method.name}:$secret');

  static Future<LockCredential> create(
    LockMethod method,
    String secret, {
    LockKeyDerivation derive = deriveInBackground,
    int iterations = lockHashIterations,
    Random? random,
  }) async {
    final source = random ?? Random.secure();
    final salt = Uint8List.fromList(
      List.generate(16, (_) => source.nextInt(256)),
    );
    return LockCredential(
      method: method,
      length: secret.length,
      salt: salt,
      iterations: iterations,
      hash: await derive(_input(method, secret), salt, iterations),
    );
  }

  Future<bool> verify(
    String secret, {
    LockKeyDerivation derive = deriveInBackground,
  }) async {
    final candidate = await derive(_input(method, secret), salt, iterations);
    if (candidate.length != hash.length) return false;
    // Compares every byte so timing does not reveal the first mismatch.
    var difference = 0;
    for (var i = 0; i < hash.length; i++) {
      difference |= candidate[i] ^ hash[i];
    }
    return difference == 0;
  }

  Map<String, Object?> toJson() => {
    'version': _version,
    'method': method.name,
    'length': length,
    'salt': base64Encode(salt),
    'iterations': iterations,
    'hash': base64Encode(hash),
  };

  /// Reads a stored credential, or null when [json] is not one.
  static LockCredential? fromJson(Object? json) {
    if (json is! Map<String, dynamic> || json['version'] != _version) {
      return null;
    }
    final method = LockMethod.values
        .where((value) => value.name == json['method'])
        .firstOrNull;
    final length = json['length'];
    final iterations = json['iterations'];
    final salt = json['salt'];
    final hash = json['hash'];
    if (method == null ||
        length is! int ||
        iterations is! int ||
        iterations < 1 ||
        salt is! String ||
        hash is! String) {
      return null;
    }
    try {
      return LockCredential(
        method: method,
        length: length,
        salt: base64Decode(salt),
        iterations: iterations,
        hash: base64Decode(hash),
      );
    } on FormatException {
      return null;
    }
  }
}
