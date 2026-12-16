// Conceptual mock of a compact rotating HMAC-SHA256 QR generator.
// Uses per-user session_key cached at login + UTC timestamp from TimeTrusted (never DateTime.now()).
// Constants, alphabet, and shuffling below are illustrative placeholders only.

import 'dart:convert';
import 'package:crypto/crypto.dart';

class OfflineQrSigner {
  static const int baseYear = 2020; // example epoch offset
  static const String alphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_-"; // example compact map
  static const int sigLen = 12; // example compact signature length
  static const int maxUserRefLen = 24;

  static String? generate({
    required String userRef,
    required String sessionKey, // per-user secret cached at login (never a global app master key)
    required DateTime trustedUtcNow,
    int metaA = 0,
    int metaB = 0,
    String uiLabel = "",
  }) {
    final vYear = trustedUtcNow.year - baseYear;
    if (vYear < 0 || vYear >= alphabet.length) return null;
    if (userRef.length < 3 || userRef.length > maxUserRefLen) return null;
    if (metaA < 0 || metaA > 9 || metaB < 0 || metaB > 9) return null;

    // 1) Compact UTC timestamp (YMDHMS)
    final strTime = alphabet[vYear] +
        alphabet[trustedUtcNow.month] +
        alphabet[trustedUtcNow.day] +
        alphabet[trustedUtcNow.hour] +
        alphabet[trustedUtcNow.minute] +
        alphabet[trustedUtcNow.second];

    // 2) Generic metadata flags
    final strMeta = alphabet[metaA] + alphabet[metaB];

    // 3) Sign payload with per-user session_key (HMAC-SHA256)
    final payload = "$strTime$userRef$strMeta$uiLabel";
    final fullSig = Hmac(sha256, utf8.encode(sessionKey)).convert(utf8.encode(payload)).toString();
    final sig = fullSig.substring(0, sigLen);

    // 4) Cosmetic index permutation (deters casual copy/re-creation on first impression)
    final raw = "$strTime$sig$strMeta$userRef";
    final shuffled = _reversibleShuffle(raw);

    return uiLabel.isEmpty ? shuffled : "$shuffled|$uiLabel";
  }

  // Placeholder reversible permutation (real production implementation uses a custom deterministic bijection)
  static String _reversibleShuffle(String input) => input.split('').reversed.join();
}
