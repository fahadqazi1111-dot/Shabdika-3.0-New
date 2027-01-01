# FFmpegKit rules to prevent R8/ProGuard from stripping native symbols
-keep class com.antonkarpenko.ffmpegkit.** { *; }
-dontwarn com.antonkarpenko.ffmpegkit.**

# Zego stack (rev 25 — voice/video calls, live audio rooms, ZIM messaging):
# zego_express_engine (im.zego.zegoexpress), zego_zim (im.zego.zim),
# zego_uikit_* (com.zego.*) — native SDKs with JNI callbacks, keep everything.
-keep class im.zego.** { *; }
-keep class com.zego.** { *; }
-dontwarn im.zego.**
-dontwarn com.zego.**

# Rev 26 — Shabdika's own Kotlin components (MainActivity,
# CallKeepAliveService). Referenced from the manifest (auto-kept) but their
# members/callbacks are also reached from native code paths — keep all.
-keep class com.example.shabdka_app.** { *; }

# Rev 26 — Flutter embedding + generated plugin registry (defensive: R8
# with -optimize can strip classes that plugins bind to reflectively; this
# is the release-only difference that most often breaks Zego login in
# minified builds).
-keep class io.flutter.embedding.** { *; }
-keep class io.flutter.plugins.** { *; }

# flutter_callkit_incoming (WhatsApp-style incoming call UI)
-keep class com.hiennv.** { *; }
-dontwarn com.hiennv.**

# Google Play Billing (in_app_purchase — coin store, rev 11+)
-keep class com.android.billingclient.** { *; }
-dontwarn com.android.billingclient.**

# Common transitive annotation deps pulled by grpc/protobuf chains
-dontwarn javax.annotation.**
-dontwarn javax.naming.**
-dontwarn com.google.errorprone.annotations.**
-dontwarn org.checkerframework.**
-dontwarn org.codehaus.mojo.animal_sniffer.**

# Audio Plugins (just_audio, audioplayers, record)
-keep class com.ryanheise.just_audio.** { *; }
-keep class com.ryanheise.audioservice.** { *; }
-keep class xyz.luan.audioplayers.** { *; }
-keep class com.llfbandit.record.** { *; }

# Firebase and GMS
-keep class com.google.firebase.** { *; }
-keep class com.google.android.gms.** { *; }
-keep class com.google.firestore.** { *; }
-keep class io.grpc.** { *; }
-dontwarn com.google.firebase.**
-dontwarn com.google.android.gms.**
-dontwarn com.google.firestore.**
-dontwarn io.grpc.**

# Additional gRPC/Protobuf requirements
-keepclassmembers enum * {
    public static **[] values();
    public static ** valueOf(java.lang.String);
}
-keep class com.google.protobuf.** { *; }
-dontwarn com.google.protobuf.**

# Keep Application Data Models (Prevents Firestore mapping issues)
-keep class com.example.shabdka_app.models.** { *; }

# Keep all native methods
-keepclasseswithmembernames class * {
    native <methods>;
}

# Preserve core FFmpegKit logic for linkage
-keep class com.antonkarpenko.ffmpegkit.FFmpegKitConfig { *; }
-keep class com.antonkarpenko.ffmpegkit.AbiDetect { *; }
-keep class com.antonkarpenko.ffmpegkit.*Session { *; }
-keep class com.antonkarpenko.ffmpegkit.*Callback { *; }

# Preserve public access
-keep public class com.antonkarpenko.ffmpegkit.** { public *; }
-keepattributes *Annotation*
-keepattributes Signature
-keepattributes InnerClasses
