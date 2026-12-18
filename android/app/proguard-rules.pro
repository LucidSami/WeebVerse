# Keep all Flutter-related classes
-keep class io.flutter.** { *; }
-verbose

# Keep Kotlin stdlib and Coroutines shared across ChildFirstClassLoader (Compose/AndroidX ABI)
-keep class kotlin.** { *; }
-keep class kotlinx.coroutines.** { *; }

# Google Play Core classes
-keep class com.google.android.play.core.** { *; }

# Keep necessary AndroidX lifecycle, UI, Compose, and preference classes
-keep class androidx.activity.** { *; }
-keep class androidx.savedstate.** { *; }
-keep class androidx.lifecycle.** { *; }
-keep class androidx.appcompat.** { *; }
-keep class androidx.fragment.** { *; }
-keep class androidx.preference.** { *; }
-keep class androidx.core.** { *; }
-keep class androidx.coordinatorlayout.** { *; }
-keep class androidx.transition.** { *; }
-keep class androidx.recyclerview.** { *; }
-keep class androidx.compose.** { *; }
-keep class androidx.graphics.path.** { *; }
-keep class androidx.collection.** { *; }
-keep class androidx.customview.** { *; }
-keep class androidx.window.** { *; }
-keep class androidx.emoji2.** { *; }
-keep class androidx.autofill.** { *; }
-keep class com.google.android.material.** { *; }
-keep class soko.ekibun.flutter_qjs.** { *; }

# Keep all WeebVerse classes and runtime bridge classes
-keep class com.weebverse.** { *; }
-keepclassmembers class com.weebverse.** { *; }
-keep class androidx.media3.** { *; }
-keepclassmembers class androidx.media3.** { *; }
-keep class androidx.media3.exoplayer.offline.** { *; }
-keep class androidx.media3.exoplayer.hls.offline.** { *; }
-keep class androidx.media3.exoplayer.dash.offline.** { *; }
-keep class okio.** { *; }
# Keep Gson models (optimize to specific models if possible)
-keep class com.google.gson.** { *; }

# Retrofit and OkHttp rules
-keep class retrofit2.** { *; }
-keep class okhttp3.** { *; }

# Keep Jackson classes for JSON serialization
-keep class com.fasterxml.jackson.annotation.** { *; }
-keep class com.fasterxml.jackson.core.** { *; }
-keep class com.fasterxml.jackson.databind.** { *; }


# Keep Isar classes
-keep class isar.** { *; }

# Keep Riverpod classes
-keep class riverpod.** { *; }

# Freezed-specific rules (optimize to required classes if possible)
-keep class ** implements kotlin.Metadata
-keep class ** extends kotlin.Metadata
-keep class **_Freezed {
    <init>(...);
}
# Keep annotations and signatures for Kotlin reflection & Compose
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod
-keep, includedescriptorclasses class org.rustls.platformverifier.** { *; }
# Optional optimizations
-optimizationpasses 5
-dontpreverify
-dontnote
-ignorewarnings
