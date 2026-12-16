import 'dart:typed_data';
import 'package:crypto/crypto.dart';

/// Bitmask layout shared verbatim between mGBA's GBAKey enum and the 12-byte UDP controller protocol.
class GbaKeys {
  static const int a = 1 << 0;
  static const int b = 1 << 1;
  static const int select = 1 << 2;
  static const int start = 1 << 3;
  static const int right = 1 << 4;
  static const int left = 1 << 5;
  static const int up = 1 << 6;
  static const int down = 1 << 7;
  static const int r = 1 << 8;
  static const int l = 1 << 9;

  // Extended flags carried over the UDP controller protocol
  static const int fastForward = 1 << 10;
  static const int quickSave = 1 << 11;
  static const int heartbeat = 1 << 15;

  static const int gbaHardwareMask = 0x03FF;
}

class GbaRomHeader {
  final String sha256Hex;
  final String title;
  final String gameCode;

  const GbaRomHeader({
    required this.sha256Hex,
    required this.title,
    required this.gameCode,
  });
}

/// Computes SHA-256 and parses the standard GBA ROM header at offsets 0xA0..0xAF.
GbaRomHeader parseGbaRomHeader(Uint8List romBytes, {String fallbackName = 'GBA ROM'}) {
  final digest = sha256.convert(romBytes).toString();
  String title = fallbackName;
  String code = '';

  if (romBytes.length >= 0xB0) {
    final rawTitle = romBytes.sublist(0xA0, 0xAC);
    final cleanedTitle = String.fromCharCodes(
      rawTitle.where((b) => b >= 0x20 && b <= 0x7E),
    ).trim();
    if (cleanedTitle.isNotEmpty) {
      title = cleanedTitle;
    }

    final rawCode = romBytes.sublist(0xAC, 0xB0);
    final cleanedCode = String.fromCharCodes(
      rawCode.where((b) => b >= 0x20 && b <= 0x7E),
    ).trim();
    if (cleanedCode.isNotEmpty) {
      code = 'AGB-$cleanedCode';
    }
  }

  return GbaRomHeader(
    sha256Hex: digest,
    title: title,
    gameCode: code,
  );
}
