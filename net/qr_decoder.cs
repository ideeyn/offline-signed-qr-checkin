// Conceptual .NET 10 QR decoder: unshuffles compact payload, verifies per-user session_key HMAC in constant time,
// and enforces a tight UTC expiry window.
// Constants, alphabet, and shuffling below are illustrative placeholders only.

using System.Security.Cryptography;
using System.Text;

namespace checkin.features.qr;

public sealed record QrDecodeResult(bool IsSuccess, string Message, string? UserRef = null, int MetaA = 0, int MetaB = 0);

public static class OfflineQrDecoder
{
    private const int BaseYear = 2020; // example epoch offset
    private const string Alphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_-"; // example compact map
    private const int TimeLen = 6;
    private const int SigLen = 12; // example compact signature length
    private const int MetaLen = 2;
    private const int BaseLen = TimeLen + SigLen + MetaLen;
    private const int MaxUserRefLen = 24;
    private const int MaxLen = BaseLen + MaxUserRefLen;
    private const int MinLen = BaseLen + 3;
    private const int ValidWindowSeconds = 30; // example expiry window

    public static async Task<QrDecodeResult> DecodeAsync(
        string scannedRaw,
        Func<string, CancellationToken, Task<IReadOnlyList<string>>> resolveActiveSessionKeysAsync,
        CancellationToken ct)
    {
        // Split optional UI label after '|'
        var sepIdx = scannedRaw.IndexOf('|');
        var core = sepIdx >= 0 ? scannedRaw[..sepIdx] : scannedRaw;
        var uiLabel = sepIdx >= 0 ? scannedRaw[(sepIdx + 1)..] : "";

        if (core.Length < MinLen || core.Length > MaxLen)
            return new(false, "QR format corrupted");

        // 1) Inverse cosmetic permutation
        var raw = ReversibleUnshuffle(core);
        var strTime = raw[..TimeLen];
        var strSig  = raw[TimeLen..(TimeLen + SigLen)];
        var strMeta = raw[(TimeLen + SigLen)..BaseLen];
        var userRef = raw[BaseLen..];

        // 2) Resolve active per-device session_keys for this user (supports multi-device sessions; revoking a device kills its offline QRs)
        var sessionKeys = await resolveActiveSessionKeysAsync(userRef, ct);
        if (sessionKeys.Count == 0)
            return new(false, "Session inactive");

        // 3) Constant-time HMAC-SHA256 verification across active device sessions (no short-circuit)
        var payload = $"{strTime}{userRef}{strMeta}{uiLabel}";
        var receivedBytes = Encoding.UTF8.GetBytes(strSig.ToLowerInvariant());
        var matched = false;
        foreach (var sessionKey in sessionKeys)
        {
            var expectedSig = ComputeHmacHex(sessionKey, payload)[..SigLen];
            var expectedBytes = Encoding.UTF8.GetBytes(expectedSig);
            matched |= expectedBytes.Length == receivedBytes.Length
                && CryptographicOperations.FixedTimeEquals(expectedBytes, receivedBytes);
        }

        if (!matched)
            return new(false, "Invalid QR signature");

        // 4) Decode UTC timestamp and enforce server-side validity window
        if (!TryDecodeUtc(strTime, out var qrUtc))
            return new(false, "Invalid timestamp");

        var driftSeconds = Math.Abs((DateTime.UtcNow - qrUtc).TotalSeconds);
        if (driftSeconds > ValidWindowSeconds)
            return new(false, "QR expired");

        // 5) Metadata guards
        var metaA = Alphabet.IndexOf(strMeta[0]);
        var metaB = Alphabet.IndexOf(strMeta[1]);
        if (metaA < 0 || metaB < 0)
            return new(false, "Invalid metadata");

        return new(true, "OK", userRef, metaA, metaB);
    }

    // Placeholder inverse permutation (mirrors OfflineQrSigner._reversibleShuffle)
    private static string ReversibleUnshuffle(string input)
    {
        var chars = input.ToCharArray();
        Array.Reverse(chars);
        return new string(chars);
    }

    private static string ComputeHmacHex(string key, string payload)
    {
        using var hmac = new HMACSHA256(Encoding.UTF8.GetBytes(key));
        return Convert.ToHexString(hmac.ComputeHash(Encoding.UTF8.GetBytes(payload))).ToLowerInvariant();
    }

    private static bool TryDecodeUtc(string s, out DateTime utc)
    {
        utc = default;
        var y = Alphabet.IndexOf(s[0]);
        var m = Alphabet.IndexOf(s[1]);
        var d = Alphabet.IndexOf(s[2]);
        var h = Alphabet.IndexOf(s[3]);
        var mi = Alphabet.IndexOf(s[4]);
        var sc = Alphabet.IndexOf(s[5]);
        if (y < 0 || m < 1 || d < 1 || h < 0 || mi < 0 || sc < 0) return false;
        try { utc = new DateTime(BaseYear + y, m, d, h, mi, sc, DateTimeKind.Utc); return true; }
        catch { return false; }
    }
}
