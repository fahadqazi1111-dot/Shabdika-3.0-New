import java.util.Properties

plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    // END: FlutterFire Configuration
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keyProperties = Properties()
val keyPropertiesFile = rootProject.file("key.properties")
if (keyPropertiesFile.exists()) keyProperties.load(keyPropertiesFile.inputStream())

android {
    namespace = "com.shabdika.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    defaultConfig {
        applicationId = "com.shabdika.app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        multiDexEnabled = true
    }

    signingConfigs {
        create("release") {
            keyAlias = keyProperties["keyAlias"] as String?
            keyPassword = keyProperties["keyPassword"] as String?
            storeFile = keyProperties["storeFile"]?.let { file(it as String) }
            storePassword = keyProperties["storePassword"] as String?
        }
        // OFFICIAL signing keystore — committed to the (private) repo so ALL
        // builds (testing APK, Play Store AAB + APK) sign with the SAME
        // certificate — required for Google Sign-In (the SHA-1 below is
        // registered in Firebase):
        // SHA-1  3F:5F:7C:0A:45:93:37:4B:6A:D7:74:0A:73:FA:75:A3:E9:92:71:DB
        // Task 70: this is also the upload key for Google Play. If Play ever
        // rejects an upload, use "Request upload key reset" in Play Console
        // (Setup → App signing); after the reset this same keystore works.
        // A real externally-held keystore can still be used via
        // android/key.properties without touching this file.
        create("testing") {
            keyAlias = "androiddebugkey"
            keyPassword = "android"
            storeFile = file("shabdika-testing.keystore")
            storePassword = "android"
        }
    }

    buildTypes {
        release {
            // Sign with the real release keystore when android/key.properties
            // exists; otherwise fall back to the COMMITTED fixed testing
            // keystore so a testing APK can be built without the private
            // keystore (which is never committed to the repo). Play Store
            // builds MUST provide key.properties + the keystore file
            // (see codemagic.yaml + SIGNING_FIX.md).
            signingConfig = if (keyPropertiesFile.exists()) {
                println("Shabdika signing: using EXTERNAL keystore from android/key.properties (storeFile=${keyProperties["storeFile"]})")
                signingConfigs.getByName("release")
            } else {
                println("Shabdika signing: NO key.properties — falling back to committed TESTING keystore (SHA-1 3F:5F:7C:0A:...). Play Console will REJECT this AAB unless an upload key reset has been performed. See SIGNING_FIX.md.")
                signingConfigs.getByName("testing")
            }
            // R8/minify DISABLED for CI testing builds — R8 with the zego +
            // ffmpeg-kit native SDKs is a common CI failure and a testing
            // APK does not need shrinking. Re-enable (with the kept
            // proguard-rules.pro) for Play Store release builds.
            isMinifyEnabled = false
            // Flutter 3.38's Gradle plugin enables resource shrinking for
            // release builds; AGP fails configuration when shrinking is on
            // but minify is off ("Removing unused resources requires unused
            // code shrinking to be turned on"). Turn it off explicitly.
            isShrinkResources = false
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    implementation("androidx.multidex:multidex:2.0.1")
}

flutter {
    source = "../.."
}

// FINAL SAY on shrinking. The Flutter Gradle plugin configures the release
// build type inside its own afterEvaluate (which runs before this one —
// blocks execute in registration order and this file registers last).
// Re-asserting here guarantees minify + resource shrinking stay OFF for
// CI testing builds no matter what defaults the plugin applies.
afterEvaluate {
    android {
        buildTypes {
            getByName("release") {
                isMinifyEnabled = false
                isShrinkResources = false
            }
        }
    }
}
