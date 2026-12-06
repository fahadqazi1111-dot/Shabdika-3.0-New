# FFmpegKit rules to prevent R8/ProGuard from stripping native symbols
-keep class com.antonkarpenko.ffmpegkit.** { *; }
-dontwarn com.antonkarpenko.ffmpegkit.**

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
