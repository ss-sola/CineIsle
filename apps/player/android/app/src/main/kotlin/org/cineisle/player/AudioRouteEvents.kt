package org.cineisle.player

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel

/** Observe output loss only while there is a foreground player listening.
 * No Bluetooth scan, device address, name or microphone permission is needed. */
internal class AudioRouteEvents(
    private val context: Context,
    engine: FlutterEngine
) : EventChannel.StreamHandler {
    private val channel = EventChannel(engine.dartExecutor.binaryMessenger, "cineisle/audio_route")
    private val manager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val attrs = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
        .build()
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var connected = emptySet<Int>()
    private var routed = emptySet<Int>()
    private var routeKnown = false
    private var lastEvent: Long? = null
    private var receiverRegistered = false
    private var devicesRegistered = false

    init { channel.setStreamHandler(this) }

    private fun headset(device: AudioDeviceInfo): Boolean {
        if (!device.isSink) return false
        return when (device.type) {
            AudioDeviceInfo.TYPE_WIRED_HEADSET,
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
            AudioDeviceInfo.TYPE_USB_HEADSET,
            AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
            AudioDeviceInfo.TYPE_BLE_HEADSET,
            AudioDeviceInfo.TYPE_HEARING_AID -> true
            else -> false
        }
    }

    private fun refresh(checkForLoss: Boolean = false) {
        val outputs = manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            .filter(::headset).map { it.id }.toSet()
        // Android may deliver an added callback before the corresponding
        // removed callback. Compare snapshots instead of trusting that order.
        val lost = checkForLoss && (routed.any { it !in outputs } ||
            (!routeKnown && connected.isNotEmpty() && outputs.isEmpty()))
        connected = outputs
        val active = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            runCatching { manager.getAudioDevicesForAttributes(attrs) }.getOrNull()
        } else null
        routeKnown = !active.isNullOrEmpty()
        routed = active.orEmpty().filter(::headset).map { it.id }.toSet()
        if (lost) disconnected()
    }

    private fun disconnected() {
        val now = SystemClock.elapsedRealtime()
        if (lastEvent?.let { now - it < 900 } == true) return
        lastEvent = now
        sink?.success("disconnected")
    }

    // This system broadcast arrives before audio is redirected to the speaker.
    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY &&
                (connected.isNotEmpty() || routed.isNotEmpty())) disconnected()
        }
    }

    private val devices = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) {
            if (sink != null) refresh(checkForLoss = true)
        }

        override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) {
            if (sink != null) refresh(checkForLoss = true)
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        stop()
        sink = events
        refresh()
        val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(noisy, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(noisy, filter)
        }
        receiverRegistered = true
        manager.registerAudioDeviceCallback(devices, main)
        devicesRegistered = true
    }

    override fun onCancel(arguments: Any?) = stop()

    private fun stop() {
        sink = null
        if (devicesRegistered) manager.unregisterAudioDeviceCallback(devices)
        if (receiverRegistered) context.unregisterReceiver(noisy)
        devicesRegistered = false
        receiverRegistered = false
        routeKnown = false
        connected = emptySet()
        routed = emptySet()
        lastEvent = null
    }

    fun release() {
        stop()
        channel.setStreamHandler(null)
    }
}
