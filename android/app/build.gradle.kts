import java.io.File

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.multipad.multipad"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.multipad.multipad"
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
        val resolveSigningValue: (String) -> String? = { key ->
            System.getenv(key)?.takeIf { it.isNotBlank() }
                ?: (project.findProperty(key) as? String)?.takeIf { it.isNotBlank() }
        }

        val keystorePath = resolveSigningValue("ANDROID_KEYSTORE_PATH")
        val storePasswordValue = resolveSigningValue("ANDROID_STORE_PASSWORD")
        val keyAliasValue = resolveSigningValue("ANDROID_KEY_ALIAS")
        val keyPasswordValue = resolveSigningValue("ANDROID_KEY_PASSWORD")

        val keystoreFile: File? = keystorePath?.let { rawPath ->
            val candidate = File(rawPath)
            if (candidate.isAbsolute) {
                candidate.takeIf { it.isFile }
            } else {
                listOfNotNull(
                    rootProject.projectDir.parentFile?.resolve(rawPath),
                    rootProject.file(rawPath),
                    file(rawPath),
                ).firstOrNull { it.isFile }
            }
        }

        if (keystoreFile != null &&
            storePasswordValue != null &&
            keyAliasValue != null &&
            keyPasswordValue != null
        ) {
            create("release") {
                storeFile = keystoreFile
                storePassword = storePasswordValue
                keyAlias = keyAliasValue
                keyPassword = keyPasswordValue
            }
        }
    }

    buildTypes {
        release {
            val releaseConfig = signingConfigs.findByName("release")
            if (releaseConfig != null) {
                signingConfig = releaseConfig
            }
        }
    }
}

gradle.taskGraph.whenReady {
    val hasReleaseArtifactTask = allTasks.any { task ->
        val name = task.name.lowercase()
        (name.contains("assemblerelease") || name.contains("bundlerelease") || name.contains("packagerelease"))
    }
    val allowUnsigned = (project.findProperty("allowUnsignedRelease") as? String)?.equals("true", ignoreCase = true) == true
    if (hasReleaseArtifactTask && android.signingConfigs.findByName("release") == null && !allowUnsigned) {
        throw GradleException(
            "Release build requires signing credentials (ANDROID_KEYSTORE_PATH, ANDROID_STORE_PASSWORD, " +
                "ANDROID_KEY_ALIAS, ANDROID_KEY_PASSWORD). Refusing to fall back to debug signing key.",
        )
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
    implementation("androidx.autofill:autofill:1.1.0")
    implementation("androidx.biometric:biometric:1.1.0")
    testImplementation("junit:junit:4.13.2")
}

