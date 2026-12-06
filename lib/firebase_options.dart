// Generated Firebase options — embeds config in Dart so no plist/json file
// needs to be bundled by Xcode. Safe to commit (no private keys).
// ignore_for_file: type=lint
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;

class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) {
      throw UnsupportedError('Web platform not configured.');
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      case TargetPlatform.iOS:
        return ios;
      default:
        throw UnsupportedError(
            'DefaultFirebaseOptions not configured for this platform.');
    }
  }

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: 'AIzaSyBrYwEOBVJITO-wXsHemSX4_a10RuNeqQ4',
    appId: '1:908175592243:android:22e0fc0c6f57b297940c46',
    messagingSenderId: '908175592243',
    projectId: 'shabkda-4a767',
    databaseURL: 'https://shabkda-4a767-default-rtdb.firebaseio.com',
    storageBucket: 'shabkda-4a767.firebasestorage.app',
  );

  static const FirebaseOptions ios = FirebaseOptions(
    apiKey: 'AIzaSyBbV-ID3v7fsqs1DBv-67rM1YhIAtP3VGw',
    // 2026-11-12: re-registered iOS app in Firebase with the CORRECT bundle
    // id (com.shabdika.app). The old appId pointed to a placeholder app
    // (com.example.shabdkaApp) — FCM routed APNs to the wrong bundle id, so
    // push never reached TestFlight builds.
    appId: '1:908175592243:ios:7876f9be97a1bb4b940c46',
    messagingSenderId: '908175592243',
    projectId: 'shabkda-4a767',
    databaseURL: 'https://shabkda-4a767-default-rtdb.firebaseio.com',
    storageBucket: 'shabkda-4a767.firebasestorage.app',
    iosClientId:
        '908175592243-nj8gu25hapep86anfciv7sjkbm9ommja.apps.googleusercontent.com',
    iosBundleId: 'com.shabdika.app',
  );
}
