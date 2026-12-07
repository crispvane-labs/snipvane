# Retain UniFFI Rust FFI bindings and JNA runtime symbols under R8 full-mode shrinking.
-keep class uniffi.text_expander_ffi.** { *; }
-keepclassmembers class uniffi.text_expander_ffi.** { *; }
-keep class com.sun.jna.** { *; }
-keepclassmembers class * extends com.sun.jna.** { *; }
-dontwarn java.awt.**
