import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// ── Firma de release (upload key para Google Play) ────────────────────────────
// android/key.properties NO va al repo. Si no existe (máquina sin claves),
// el build de release cae a la firma de debug para no bloquear `flutter run`.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "com.example.ventiq_app"
    compileSdk = 36
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
        // Habilitar desugaring para flutter_local_notifications
        isCoreLibraryDesugaringEnabled = true
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // applicationId definitivo: es permanente en Google Play.
        applicationId = "com.inventtia.caja"
        // Configuración de compatibilidad amplia
        minSdk = flutter.minSdkVersion  // Android 5.0 - Compatibilidad con ~95% de dispositivos
        targetSdk = 36  // Android 16 - obligatorio para apps nuevas en Play desde 2026-08-31
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        
        // Configuración adicional para compatibilidad
        multiDexEnabled = true
    }

    signingConfigs {
        create("release") {
            if (keystorePropertiesFile.exists()) {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                    ?: error("android/key.properties: falta keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                    ?: error("android/key.properties: falta keyPassword")
                storeFile = file(
                    keystoreProperties.getProperty("storeFile")
                        ?: error("android/key.properties: falta storeFile")
                )
                storePassword = keystoreProperties.getProperty("storePassword")
                    ?: error("android/key.properties: falta storePassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    testImplementation("junit:junit:4.13.2")
    // Core library desugaring para flutter_local_notifications
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.0.4")
}
