package io.github.jimbambuli.ahl.hello;

/** JNI test (jni/hello_jni.c): abi() and quarters() registered in JNI_OnLoad, add() found by name; vulkan() (jni/hello_vk.c). */
final class Native {
    static native String abi();
    static native int add(int a, int b);
    static native boolean quarters(android.view.Surface s, int transform, int w, int h, boolean solid);
    static native String vulkan(android.view.Surface s);   // jni/hello_vk.c
}
