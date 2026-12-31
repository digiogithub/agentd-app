import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Push notifications (FCM): android/app/google-services.json is gitignored
// (see docs/push.md). Without it the app builds and runs without push.
if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

// Release signing: android/key.properties (gitignored; see docs/signing.md).
// Without it, release builds fall back to the debug key.
val keystoreProperties = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

android {
    namespace = "dev.digio.agentd_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Google Play package name: never change it after the first upload.
        applicationId = "es.digio.agentd"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (keystoreProperties.containsKey("storeFile")) {
            create("release") {
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
        }
    }

    // `flutter build appbundle -P carPanel=false`: the public Play bundle,
    // without the Android Auto Panel (docs/android-auto.md).
    if (project.findProperty("carPanel") == "false") {
        sourceSets.getByName("release") {
            manifest.srcFile("src/noCarPanel/AndroidManifest.xml")
            res.srcDir("src/noCarPanel/res")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // Android Auto: templated car app (messaging category, ConversationItem
    // needs car API level 7) and CarConnection.
    implementation("androidx.car.app:app:1.7.0")
    // AppCompat themes: local_auth's biometric dialog crashes on Android 7-8
    // without them (MainActivity is a FlutterFragmentActivity for it).
    implementation("androidx.appcompat:appcompat:1.7.1")
    // Step-up approval key: BiometricPrompt with a CryptoObject.
    implementation("androidx.biometric:biometric:1.1.0")
}
