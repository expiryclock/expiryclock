# flutter_local_notifications 18 uses Gson TypeToken when restoring alarms.
# Preserve generic type metadata during R8 full-mode optimization.
-keepattributes Signature
-keep,allowobfuscation class com.google.gson.reflect.TypeToken
-keep,allowobfuscation class * extends com.google.gson.reflect.TypeToken
