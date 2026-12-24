import java.util.Properties

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
    id("com.chaquo.python")
}

val appPackageName = System.getenv("PACKAGE_NAME")?.trim()?.takeIf { it.isNotEmpty() } ?: "com.cangshu.app"

val releaseKey = rootProject.file("key.properties")
val releaseProperties = Properties()
if (releaseKey.exists()) {
    releaseKey.inputStream().use { releaseProperties.load(it) }
} else {
    mapOf(
        "storeFile" to "ANDROID_KEYSTORE_PATH",
        "storePassword" to "ANDROID_KEYSTORE_PASSWORD",
        "keyAlias" to "ANDROID_KEY_ALIAS",
        "keyPassword" to "ANDROID_KEY_PASSWORD",
    ).forEach { (key, name) -> System.getenv(name)?.let { releaseProperties[key] = it } }
}
val hasReleaseKey = releaseProperties.getProperty("storeFile") != null

android {
    namespace = "com.hopeapp"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = appPackageName
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            // Chaquopy 要求 ndk.abiFilters（Build #85）；构建脚本已去掉
            // --split-per-abi 避免与 splits 冲突（Build #84），只打 arm64。
            abiFilters += listOf("arm64-v8a")
        }
        manifestPlaceholders["appLabel"] = "仓鼠"
        manifestPlaceholders["appBanner"] = "@drawable/tv_banner"
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                val rawStore = requireNotNull(releaseProperties.getProperty("storeFile"))
                storeFile = if (file(rawStore).exists()) file(rawStore) else rootProject.file(rawStore)
                storePassword = requireNotNull(releaseProperties.getProperty("storePassword"))
                keyAlias = requireNotNull(releaseProperties.getProperty("keyAlias"))
                keyPassword = requireNotNull(releaseProperties.getProperty("keyPassword"))
            }
        }
    }

    buildTypes {
        // Flutter 插件给 debug variant 塞了 armeabi-v7a，Chaquopy 17 的
        // Python 无该 ABI，配置期报错（Build #86/#87）；每个 buildType
        // 显式清掉只留 arm64-v8a。
        debug {
            signingConfig = signingConfigs.getByName(if (hasReleaseKey) "release" else "debug")
            ndk {
                abiFilters.clear()
                abiFilters += listOf("arm64-v8a")
            }
        }
        release {
            signingConfig = signingConfigs.getByName(if (hasReleaseKey) "release" else "debug")
            ndk {
                abiFilters.clear()
                abiFilters += listOf("arm64-v8a")
            }
        }
        getByName("profile") {
            signingConfig = signingConfigs.getByName(if (hasReleaseKey) "release" else "debug")
            ndk {
                abiFilters.clear()
                abiFilters += listOf("arm64-v8a")
            }
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation("androidx.media3:media3-exoplayer:1.8.0")
    implementation("androidx.media3:media3-exoplayer-hls:1.8.0")
    implementation("androidx.media3:media3-ui:1.8.0")
}

flutter { source = "../.." }

tasks.withType<JavaCompile>().configureEach {
    if (name.contains("Release")) {
        doFirst {
            val registrant = file("src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java")
            if (registrant.exists()) {
                val generated = registrant.readText()
                val integrationPlugin = Regex(
                    """(?s)    try \{\s*flutterEngine\.getPlugins\(\)\.add\(new dev\.flutter\.plugins\.integration_test\.IntegrationTestPlugin\(\)\);\s*\} catch \(Exception e\) \{[^}]*\}\s*"""
                )
                val release = generated.replace(integrationPlugin, "")
                if (release != generated) registrant.writeText(release)
            }
        }
    }
}

// Flutter 给 debug variant 塞 armeabi-v7a，Chaquopy 17 Python 无该 ABI，
// 配置期报错（#86-#88，abiFilters.clear() 也拦不住插件后注入）。
// 直接禁用 debug/profile variant，只编 release。
androidComponents {
    // Flutter 插件给每个 variant 注入全部 ABI（含 armeabi-v7a），
    // finalizeDsl 在 variant 创建前最后把 abiFilters 收回 arm64（#91）。
    finalizeDsl { ext ->
        ext.defaultConfig.ndk {
            abiFilters.clear()
            abiFilters += listOf("arm64-v8a")
        }
        ext.buildTypes.forEach { bt ->
            bt.ndk {
                abiFilters.clear()
                abiFilters += listOf("arm64-v8a")
            }
        }
    }
    // enable/enabled 在本项目 AGP9+newDsl=false 组合下都 unresolved
    // （#89/#90），用反射调用 setter 绕开脚本编译期引用。
    beforeVariants(selector().withBuildType("debug")) { builder ->
        builder.javaClass.methods
            .firstOrNull { it.name == "setEnable" || it.name == "setEnabled" }
            ?.invoke(builder, false)
    }
    beforeVariants(selector().withBuildType("profile")) { builder ->
        builder.javaClass.methods
            .firstOrNull { it.name == "setEnable" || it.name == "setEnabled" }
            ?.invoke(builder, false)
    }
}

chaquopy {
    defaultConfig {
        version = "3.12" // 3.13 无 armeabi-v7a，Flutter debug variant 带该 ABI 会报错（Build #86）
        pip {
            install("lxml")
            install("pycryptodome")
        }
    }
}
