package com.gbalinksync.gba_linksync

import android.view.Surface
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry

class MainActivity : FlutterActivity() {
    private var videoTextureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var videoSurface: Surface? = null
    private var nativeLibLoaded = false

    private external fun nativeSetVideoSurface(surface: Surface)
    private external fun nativeClearVideoSurface()

    private fun ensureVideoTexture(engine: FlutterEngine): Long {
        videoTextureEntry?.let { return it.id() }
        if (!nativeLibLoaded) {
            System.loadLibrary("mgba_bridge")
            nativeLibLoaded = true
        }
        val entry = engine.renderer.createSurfaceTexture()
        entry.surfaceTexture().setDefaultBufferSize(240, 160)
        val surface = Surface(entry.surfaceTexture())
        nativeSetVideoSurface(surface)
        videoTextureEntry = entry
        videoSurface = surface
        return entry.id()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "gba_linksync/window"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getVideoTextureId" -> {
                    try {
                        result.success(ensureVideoTexture(flutterEngine))
                    } catch (_: Throwable) {
                        result.success(-1L)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        if (nativeLibLoaded) {
            try {
                nativeClearVideoSurface()
            } catch (_: Throwable) {
            }
        }
        videoSurface?.release()
        videoSurface = null
        videoTextureEntry?.release()
        videoTextureEntry = null
        super.onDestroy()
    }
}
