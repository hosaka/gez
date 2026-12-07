package cc.hosaka.gez

import android.app.Activity
import android.content.Intent
import android.content.res.Configuration
import android.hardware.input.InputManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.provider.OpenableColumns
import android.util.Log
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.WindowInsets
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import java.io.File
import java.io.IOException
import kotlin.concurrent.thread

class GezActivity : Activity(), SurfaceHolder.Callback, InputManager.InputDeviceListener {
    private lateinit var inputs: InputManager
    private val roms get() = File(filesDir, "roms")
    private var closing: OnBackInvokedCallback? = null
    private val vibrator by lazy { getSystemService(Vibrator::class.java) }
    private val click by lazy {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            vibrator.areAllPrimitivesSupported(VibrationEffect.Composition.PRIMITIVE_CLICK)
        ) {
            VibrationEffect.startComposition()
                .addPrimitive(VibrationEffect.Composition.PRIMITIVE_CLICK, HAPTIC_STRENGTH)
                .compose()
        } else {
            VibrationEffect.createPredefined(VibrationEffect.EFFECT_CLICK)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val view = SurfaceView(this)
        view.holder.addCallback(this)
        view.setOnApplyWindowInsetsListener { _, insets ->
            passInsets(insets)
            insets
        }
        setContentView(view)
        Native.activity = this
        Native.start(filesDir.absolutePath, roms.absolutePath)
        configure()
        updateBack()
        inputs = getSystemService(InputManager::class.java)
        inputs.registerInputDeviceListener(this, null)
        for (device in InputDevice.getDeviceIds()) onInputDeviceAdded(device)
    }

    override fun onDestroy() {
        inputs.unregisterInputDeviceListener(this)
        if (Native.activity === this) Native.activity = null
        Native.stop()
        super.onDestroy()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        configure()
    }

    private fun configure() {
        val night = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK
        Native.configure(resources.displayMetrics.density, night == Configuration.UI_MODE_NIGHT_YES)
    }

    private fun passInsets(insets: WindowInsets) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val clear = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            Native.insets(clear.top, clear.right, clear.bottom, clear.left)
        } else {
            val cutout = insets.displayCutout
            @Suppress("DEPRECATION")
            Native.insets(
                maxOf(insets.systemWindowInsetTop, cutout?.safeInsetTop ?: 0),
                maxOf(insets.systemWindowInsetRight, cutout?.safeInsetRight ?: 0),
                maxOf(insets.systemWindowInsetBottom, cutout?.safeInsetBottom ?: 0),
                maxOf(insets.systemWindowInsetLeft, cutout?.safeInsetLeft ?: 0),
            )
        }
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

    fun pickRom() = runOnUiThread {
        // a Game Boy ROM has no type of its own that Android knows
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
        startActivityForResult(intent, PICK_ROM)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val uri = data?.data
        if (requestCode != PICK_ROM || resultCode != RESULT_OK || uri == null) return
        // it could be in the cloud, and take a while
        thread { copyRom(uri)?.let(Native::picked) }
    }

    /** Into gez's ROMs, where its picker has it from then on. Anything else is only named, for gez to say why it can't load it. */
    private fun copyRom(uri: Uri): String? {
        try {
            val name = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0) else null
            } ?: uri.lastPathSegment ?: return null
            val rom = File(roms, name.replace('/', '_'))
            if (!Regex("""\.gbc?$""", RegexOption.IGNORE_CASE).containsMatchIn(name)) return rom.path
            try {
                contentResolver.openInputStream(uri)?.use { input -> rom.outputStream().use { input.copyTo(it) } }
            } catch (e: IOException) {
                rom.delete()
                throw e
            }
            return rom.path
        } catch (e: Exception) {
            Log.e("gez", "can't copy $uri", e)
            return null
        }
    }

    /** Back closes what gez has open, if there's anything, and otherwise it's Android's */
    fun updateBack() = runOnUiThread {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return@runOnUiThread
        val callback = closing ?: OnBackInvokedCallback { Native.back() }.also { closing = it }
        if (Native.closable) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT, callback)
        } else {
            onBackInvokedDispatcher.unregisterOnBackInvokedCallback(callback)
        }
    }

    fun haptic() {
        // as touch feedback, which the phone's setting for it turns down or off
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            vibrator.vibrate(click, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_TOUCH))
        } else {
            vibrator.vibrate(click)
        }
    }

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
        // before Android 13, which has the callback for it
        if (event.keyCode == KeyEvent.KEYCODE_BACK && Native.closable) {
            if (!down) Native.back()
            return true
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

    private companion object {
        const val PICK_ROM = 1
        const val HAPTIC_STRENGTH = 0.8f
    }
}

private fun isPad(sources: Int) =
    (sources and InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD ||
        (sources and InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK

private object Native {
    init {
        System.loadLibrary("gez")
    }

    /** the one gez's thread asks, the last to start */
    @Volatile
    var activity: GezActivity? = null

    /** Set on gez's thread */
    @Volatile
    var closable = false
        set(value) {
            field = value
            activity?.updateBack()
        }

    external fun start(files: String, roms: String)
    external fun stop()
    external fun surfaceChanged(surface: Surface, width: Int, height: Int)
    external fun surfaceDestroyed(surface: Surface)
    external fun configure(density: Float, dark: Boolean)
    external fun insets(top: Int, right: Int, bottom: Int, left: Int)
    external fun picked(path: String)
    external fun back()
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

    /** On gez's thread */
    fun pickRom() {
        activity?.pickRom()
    }

    /** On gez's thread */
    fun haptic() {
        activity?.haptic()
    }
}
