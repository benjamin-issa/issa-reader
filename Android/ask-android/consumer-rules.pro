# LiteRT-LM, the search model's runtime, ships no rules of its own. Its native
# library binds its methods by name and looks these classes up by name; with
# any of them renamed or removed the first load fails, and only in a minified
# build.
-keep class com.google.ai.edge.litertlm.LiteRtLmJni { *; }
-keep class com.google.ai.edge.litertlm.NativeLibraryLoader { *; }
-keep class com.google.ai.edge.litertlm.LiteRtLmJniException { *; }
-keep class com.google.ai.edge.litertlm.EmbeddingResponse { *; }
-keep class com.google.ai.edge.litertlm.BenchmarkInfo { *; }
-keep class com.google.ai.edge.litertlm.InputData { *; }
-keep class com.google.ai.edge.litertlm.InputData$* { *; }

# Of LiteRT itself only the native library is used (build.gradle.kts leaves
# its Kotlin API out). The few Java classes that come in the same archive are
# never loaded, and refer to that API.
-dontwarn org.tensorflow.lite.InterpreterFactoryApi
-dontwarn org.tensorflow.lite.annotations.UsedByReflection

# ML Kit starts by making each of its component registrars by name, through
# the constructor that takes nothing. firebase-components keeps the classes
# with a rule that names no members, and since Android Gradle Plugin 9 such a
# rule no longer keeps that constructor (android.r8.strictFullModeForKeepRules).
# R8 took it out of every release build up to 1.12.1 (21): ML Kit then started
# with no components, said so only in logcat, and Gemini Nano threw a
# NullPointerException on every phone. Debug builds keep everything, so no test
# saw it; `registrar_guard` in scripts/android-release.sh reads the bundle that
# ships instead. This is the rule firebase-components itself has since taken.
-keep class * implements com.google.firebase.components.ComponentRegistrar { void <init>(); }
