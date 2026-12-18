import 'dart:io';

/// What the current platform can do. The Android and Windows builds share
/// all code; only these capabilities differ.
class PlatformCaps {
  /// Google ML Kit (on-device OCR + offline translation): Android / iOS.
  static bool get hasMlKit => Platform.isAndroid || Platform.isIOS;

  /// Offline translation without an AI service (ML Kit models).
  static bool get hasOfflineTranslator => hasMlKit;

  /// Desktop (Windows): mouse, keyboard, big screens.
  static bool get isDesktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;
}
