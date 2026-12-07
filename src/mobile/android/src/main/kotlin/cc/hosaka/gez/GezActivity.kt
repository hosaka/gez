package cc.hosaka.gez

import android.app.Activity
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.view.MotionEvent
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView

class GezActivity : Activity(), SurfaceHolder.Callback {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val view = SurfaceView(this)
        view.holder.addCallback(this)
        setContentView(view)
        Native.start(filesDir.absolutePath, resources.displayMetrics.density)
    }

    override fun onDestroy() {
        Native.stop()
        super.onDestroy()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        Native.density(resources.displayMetrics.density)
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        // the Game Boy's frame rate, which a 90 or 120 Hz display judders at
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            holder.surface.setFrameRate(60f, Surface.FRAME_RATE_COMPATIBILITY_FIXED_SOURCE)
        }
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) =
        Native.surfaceChanged(holder.surface, width, height)

    override fun surfaceDestroyed(holder: SurfaceHolder) = Native.surfaceDestroyed(holder.surface)

    override fun onTouchEvent(event: MotionEvent): Boolean {
        val up = event.actionMasked == MotionEvent.ACTION_UP || event.actionMasked == MotionEvent.ACTION_CANCEL
        Native.touch(event.getX(0), event.getY(0), !up)
        return true
    }
}

private object Native {
    init {
        System.loadLibrary("gez")
    }

    external fun start(files: String, density: Float)
    external fun stop()
    external fun surfaceChanged(surface: Surface, width: Int, height: Int)
    external fun surfaceDestroyed(surface: Surface)
    external fun density(density: Float)
    external fun touch(x: Float, y: Float, down: Boolean)
}
