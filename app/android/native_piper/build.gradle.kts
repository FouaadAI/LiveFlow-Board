plugins {
    id("com.android.library")
}

android {
    namespace = "com.fouaadai.liveflow.nativepiper"
    compileSdk = 36
    ndkVersion = "28.2.13676358"

    defaultConfig {
        minSdk = 24
        externalNativeBuild {
            cmake {
                arguments += listOf("-DANDROID_STL=c++_shared")
                cppFlags += "-O2"
            }
        }
        ndk {
            abiFilters += listOf("arm64-v8a")
        }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    // libonnxruntime.so is staged from the pinned onnxruntime-android AAR
    // into app/android/third_party by tools/flutter/fetch_native_sources.ps1
    // (the AAR ships no Prefab metadata, so the CMake build imports the
    // library from the same staging dir). Packaging it from jniLibs puts
    // it next to libliveflow_piper.so in the APK.
    sourceSets {
        getByName("main") {
            jniLibs.srcDirs("../third_party/onnxruntime-android/jni")
        }
    }

    buildFeatures {
        buildConfig = false
    }
}
