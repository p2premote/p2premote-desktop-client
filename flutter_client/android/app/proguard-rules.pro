# JNI and gomobile resolve these classes and callbacks by their original names.
-keep class libwgmobile.** { *; }
-keep class go.** { *; }
-keep class top.p2premote.android.PunchNative { *; }
-keep class top.p2premote.android.Riperf3Native { *; }
-keep interface top.p2premote.android.PunchNative$ProtectCallback { *; }
-keep interface top.p2premote.android.PunchNative$SignalSender { *; }
-keepclassmembers class * implements top.p2premote.android.PunchNative$ProtectCallback {
    boolean protect(int);
    boolean setMulticastEnabled(boolean);
}
-keepclassmembers class * implements top.p2premote.android.PunchNative$SignalSender {
    boolean enqueue(long, java.lang.String, long);
}
