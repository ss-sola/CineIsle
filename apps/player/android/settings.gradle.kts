pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.3.1" apply false
    id("org.jetbrains.kotlin.android") version "2.4.20" apply false
}

include(":app")

// flutter_inappwebview_android 1.1.3 still requests proguard-android.txt,
// which AGP 9 removed. Isolate its Android source in the ignored project
// cache and adjust only this build option. Never edit the user's Pub cache.
findProject(":flutter_inappwebview_android")?.let { webView ->
    val original = webView.projectDir
    val script = original.resolve("build.gradle")
    if (script.isFile && original.parentFile.name == "flutter_inappwebview_android-1.1.3") {
        val from = "getDefaultProguardFile('proguard-android.txt')"
        val source = script.readText()
        if (source.contains(from)) {
            val local = settingsDir.resolve(".gradle/cineisle-webview/1.1.3")
            local.mkdirs()
            original.resolve("src/main").copyRecursively(local.resolve("src/main"), overwrite = true)
            original.resolve("proguard-rules.pro").copyTo(local.resolve("proguard-rules.pro"), overwrite = true)
            local.resolve("build.gradle").writeText(
                source.replace(from, "getDefaultProguardFile('proguard-android-optimize.txt')")
            )
            webView.projectDir = local
        }
    }
}
