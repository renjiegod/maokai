plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val distributionKeystore = providers.environmentVariable("MAOKAI_ANDROID_KEYSTORE")

android {
    namespace = "io.github.renjiegod.maokai"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.github.renjiegod.maokai"
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        buildConfigField("boolean", "IS_TV", "false")
    }

    buildFeatures {
        buildConfig = true
    }

    flavorDimensions += "device"
    productFlavors {
        create("mobile") {
            dimension = "device"
        }
        create("tv") {
            dimension = "device"
            applicationIdSuffix = ".tv"
            buildConfigField("boolean", "IS_TV", "true")
        }
    }

    sourceSets["main"].java.srcDir("../third_party/media3_ffmpeg/java")
    sourceSets["main"].jniLibs.srcDir("../../build/transcoder/android")

    signingConfigs {
        if (distributionKeystore.isPresent) {
            create("distribution") {
                storeFile = file(distributionKeystore.get())
                storePassword = providers.environmentVariable("MAOKAI_ANDROID_STORE_PASSWORD").get()
                keyAlias = providers.environmentVariable("MAOKAI_ANDROID_KEY_ALIAS").get()
                keyPassword = providers.environmentVariable("MAOKAI_ANDROID_KEY_PASSWORD").get()
            }
        }
    }

    packaging {
        // The standalone encoder executes from the read-only native library directory.
        jniLibs.useLegacyPackaging = true
        resources {
            // BouncyCastle, which SMBJ uses for SMB crypto, ships data files
            // for algorithms SMB never uses (about 1.2 MB).
            excludes += "org/bouncycastle/**"
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("distribution") ?: signingConfigs.getByName("debug")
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
    compileOnly("org.checkerframework:checker-qual:3.43.0")
    val media3Version = "1.11.1"
    implementation("androidx.media3:media3-exoplayer:$media3Version")
    implementation("androidx.media3:media3-exoplayer-hls:$media3Version")
    implementation("androidx.media3:media3-datasource-okhttp:$media3Version")
    implementation("androidx.media3:media3-session:$media3Version")
    implementation("androidx.media3:media3-ui:$media3Version")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    // SMB 2/3 for network storage; see proguard-rules.pro.
    implementation("com.hierynomus:smbj:0.15.0")

    testImplementation("junit:junit:4.13.2")
    testImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
    testImplementation("com.squareup.okhttp3:okhttp-tls:4.12.0")
}
