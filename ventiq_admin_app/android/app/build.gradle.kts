import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // Compose compiler: requerido por los widgets de pantalla de inicio (Jetpack Glance).
    id("org.jetbrains.kotlin.plugin.compose")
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
    namespace = "com.example.ventiq_admin_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
        // Enable core library desugaring for flutter_local_notifications
        isCoreLibraryDesugaringEnabled = true
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // applicationId definitivo: es permanente en Google Play.
        applicationId = "com.inventtia.gestion"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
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

    buildFeatures {
        // Jetpack Glance (Home Screen Widgets) se escribe con Compose.
        compose = true
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.security:security-crypto:1.1.0-alpha06")
    // Core library desugaring for flutter_local_notifications
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.0.4")

    // ── Home Screen Widgets (Jetpack Glance) ──────────────────────────────────
    // Los receivers de Glance extienden clases de home_widget
    // (HomeWidgetGlanceStateDefinition, HomeWidgetGlanceWidgetReceiver...), y el
    // classpath que inyecta Flutter no las expone al módulo :app. Se declara el
    // proyecto del plugin explícitamente; `:home_widget` lo incluye
    // FlutterAppPluginLoaderPlugin en settings.gradle.kts.
    implementation(project(":home_widget"))

    // glance-appwidget ya viene del plugin; se fija la versión y se añade
    // material3 para GlanceTheme/colores dinámicos.
    implementation("androidx.glance:glance-appwidget:1.1.1")
    implementation("androidx.glance:glance-material3:1.1.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("androidx.work:work-runtime-ktx:2.11.2")
}
