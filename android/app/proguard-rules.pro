# Keep Google ML Kit & Play Services Vision classes intact
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.** { *; }
-keep class com.google_mlkit_commons.** { *; }
-keep class com.google_mlkit_barcode_scanning.** { *; }
-keep class com.google_mlkit_text_recognition.** { *; }

# Optional ML Kit text recognition scripts not used by VietSage Scan (Latin only)
-dontwarn com.google.mlkit.vision.text.chinese.**
-dontwarn com.google.mlkit.vision.text.devanagari.**
-dontwarn com.google.mlkit.vision.text.japanese.**
-dontwarn com.google.mlkit.vision.text.korean.**
