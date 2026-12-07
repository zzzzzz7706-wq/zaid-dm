# Flutter Engine & Plugins Keep Rules
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

# Optional Google Play Core Deferred Components referenced by Flutter Engine
-dontwarn com.google.android.play.core.splitcompat.SplitCompatApplication
-dontwarn com.google.android.play.core.splitinstall.**
-dontwarn com.google.android.play.core.tasks.**
-dontwarn com.google.android.play.core.**

# Foreground Task Service & Receivers
-keep class com.pravera.flutter_foreground_task.** { *; }
-dontwarn com.pravera.flutter_foreground_task.**

# InAppWebView JavaScript Bridges & Native Models
-keep class com.pichillilorenzo.flutter_inappwebview_android.** { *; }
-dontwarn com.pichillilorenzo.flutter_inappwebview_android.**
-dontwarn android.window.BackEvent

# Receive Sharing Intent
-keep class com.kasem.receive_sharing_intent.** { *; }
-dontwarn com.kasem.receive_sharing_intent.**
