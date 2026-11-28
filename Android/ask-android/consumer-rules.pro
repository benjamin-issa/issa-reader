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
