package cc.hosaka.gez

import android.app.Activity
import android.content.res.Configuration
import android.hardware.input.InputManager
import android.os.Build
import android.os.Bundle
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView

class GezActivity : Activity(), SurfaceHolder.Callback, InputManager.InputDeviceListener {
    private lateinit var inputs: InputManager

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val view = SurfaceView(this)
        view.holder.addCallback(this)
        setContentView(view)
        Native.start(filesDir.absolutePath, resources.displayMetrics.density)
        inputs = getSystemService(InputManager::class.java)
        inputs.registerInputDeviceListener(this, null)
        for (device in InputDevice.getDeviceIds()) onInputDeviceAdded(device)
    }

    override fun onDestroy() {
        inputs.unregisterInputDeviceListener(this)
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
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> touch(event, event.actionIndex, true)
            MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP -> touch(event, event.actionIndex, false)
            MotionEvent.ACTION_MOVE -> for (i in 0 until event.pointerCount) touch(event, i, true)
            MotionEvent.ACTION_CANCEL -> for (i in 0 until event.pointerCount) touch(event, i, false)
        }
        return true
    }

    private fun touch(event: MotionEvent, index: Int, down: Boolean) =
        Native.touch(event.getPointerId(index), event.getX(index), event.getY(index), down)

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val down = when (event.action) {
            KeyEvent.ACTION_DOWN -> true
            KeyEvent.ACTION_UP -> false
            else -> return super.dispatchKeyEvent(event)
        }
        val taken = if (isPad(event.source)) {
            Native.padButton(event.deviceId, event.keyCode, down)
        } else {
            Native.key(event.keyCode, down, event.repeatCount > 0)
        }
        return taken || super.dispatchKeyEvent(event)
    }

    override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean {
        if (!event.isFromSource(InputDevice.SOURCE_JOYSTICK) || event.actionMasked != MotionEvent.ACTION_MOVE) {
            return super.dispatchGenericMotionEvent(event)
        }
        val taken = Native.padAxes(
            event.deviceId,
            event.getAxisValue(MotionEvent.AXIS_X),
            event.getAxisValue(MotionEvent.AXIS_Y),
            event.getAxisValue(MotionEvent.AXIS_Z),
            event.getAxisValue(MotionEvent.AXIS_RZ),
            maxOf(event.getAxisValue(MotionEvent.AXIS_LTRIGGER), event.getAxisValue(MotionEvent.AXIS_BRAKE)),
            maxOf(event.getAxisValue(MotionEvent.AXIS_RTRIGGER), event.getAxisValue(MotionEvent.AXIS_GAS)),
            event.getAxisValue(MotionEvent.AXIS_HAT_X),
            event.getAxisValue(MotionEvent.AXIS_HAT_Y),
        )
        return taken || super.dispatchGenericMotionEvent(event)
    }

    override fun onInputDeviceAdded(deviceId: Int) {
        val device = InputDevice.getDevice(deviceId) ?: return
        if (!device.isVirtual && isPad(device.sources)) Native.padConnected(deviceId, device.name)
    }

    override fun onInputDeviceRemoved(deviceId: Int) = Native.padDisconnected(deviceId)

    override fun onInputDeviceChanged(deviceId: Int) {}
}

private fun isPad(sources: Int) =
    (sources and InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD ||
        (sources and InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK

private object Native {
    init {
        System.loadLibrary("gez")
    }

    external fun start(files: String, density: Float)
    external fun stop()
    external fun surfaceChanged(surface: Surface, width: Int, height: Int)
    external fun surfaceDestroyed(surface: Surface)
    external fun density(density: Float)
    external fun touch(pointer: Int, x: Float, y: Float, down: Boolean)
    external fun key(keyCode: Int, down: Boolean, repeat: Boolean): Boolean
    external fun padConnected(device: Int, name: String)
    external fun padDisconnected(device: Int)
    external fun padButton(device: Int, keyCode: Int, down: Boolean): Boolean
    external fun padAxes(
        device: Int,
        x: Float,
        y: Float,
        z: Float,
        rz: Float,
        leftTrigger: Float,
        rightTrigger: Float,
        hatX: Float,
        hatY: Float,
    ): Boolean
}
