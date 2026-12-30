package io.github.jimbambuli.ahl.perftest;

import android.opengl.GLES20;
import javax.microedition.khronos.egl.EGLConfig;
import javax.microedition.khronos.opengles.GL10;

/** Glowing rings over the whole window, each pixel worked out in WORK loops: load for the graphics card. */
final class Scene extends android.opengl.GLSurfaceView implements android.opengl.GLSurfaceView.Renderer {
    private static final String VERTEX = "attribute vec2 p; void main() { gl_Position = vec4(p, 0.0, 1.0); }";
    private static final String FRAGMENT = "precision highp float; uniform vec2 size; uniform float t; void main() {"
        + " vec2 q = (2.0 * gl_FragCoord.xy - size) / size.y; vec3 c = vec3(0.02, 0.03, 0.06);"
        + " for (int i = 0; i < WORK; i++) { float f = float(i) / float(WORK); float a = t * (0.3 + f) + 6.3 * f;"
        + "  float d = abs(length(q - 0.6 * vec2(cos(a), sin(1.3 * a))) - 0.25 - 0.1 * sin(t + 9.0 * f));"
        + "  c += (0.8 / float(WORK)) * vec3(0.3 + f, 0.9 - 0.5 * f, 0.7) * 0.25 / (d + 0.02); }"
        + " gl_FragColor = vec4(c, 1.0); }";
    private final int work, swap;
    private int program, frames;
    private long since;

    Scene(android.content.Context c, int work, int swap) {
        super(c);
        this.swap = swap;
        this.work = work;
        setEGLContextClientVersion(2);
        setRenderer(this);
    }

    private static int shader(int type, String text) {
        int s = GLES20.glCreateShader(type);
        GLES20.glShaderSource(s, text);
        GLES20.glCompileShader(s);
        return s;
    }

    @Override public void onSurfaceCreated(GL10 g, EGLConfig c) {
        program = GLES20.glCreateProgram();
        GLES20.glAttachShader(program, shader(GLES20.GL_VERTEX_SHADER, VERTEX));
        GLES20.glAttachShader(program, shader(GLES20.GL_FRAGMENT_SHADER, FRAGMENT.replace("WORK", String.valueOf(work))));
        GLES20.glLinkProgram(program);
        GLES20.glUseProgram(program);
        java.nio.FloatBuffer v = java.nio.ByteBuffer.allocateDirect(32).order(java.nio.ByteOrder.nativeOrder()).asFloatBuffer();
        v.put(new float[] {-1, -1, 1, -1, -1, 1, 1, 1}).position(0);
        int p = GLES20.glGetAttribLocation(program, "p");
        GLES20.glEnableVertexAttribArray(p);
        GLES20.glVertexAttribPointer(p, 2, GLES20.GL_FLOAT, false, 0, v);
        android.util.Log.i("perftest", "gl " + GLES20.glGetString(GLES20.GL_RENDERER) + " " + GLES20.glGetProgramInfoLog(program));
    }

    @Override public void onSurfaceChanged(GL10 g, int w, int h) {
        android.opengl.EGL14.eglSwapInterval(android.opengl.EGL14.eglGetCurrentDisplay(), swap);
        android.util.Log.i("perftest", "size " + w + "x" + h);
        GLES20.glViewport(0, 0, w, h);
        GLES20.glUniform2f(GLES20.glGetUniformLocation(program, "size"), w, h);
    }

    @Override public void onDrawFrame(GL10 g) {
        GLES20.glUniform1f(GLES20.glGetUniformLocation(program, "t"), android.os.SystemClock.uptimeMillis() % 1000000 / 1000f);
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4);
        float c = Main.mark ? 1 : 0;
        GLES20.glEnable(GLES20.GL_SCISSOR_TEST);
        GLES20.glScissor(0, 0, 64, 64);
        GLES20.glClearColor(c, c, c, 1);
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT);
        GLES20.glDisable(GLES20.GL_SCISSOR_TEST);
        frames++;
        long now = android.os.SystemClock.elapsedRealtimeNanos() / 1000;
        if (now - since < 1000000) return;
        if (since != 0) android.util.Log.i("perftest", "drawn " + frames + " in " + (now - since) + " us, until " + now);
        since = now;
        frames = 0;
    }
}
