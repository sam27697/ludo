package app.fayad.ludo

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.AudioRecordingConfiguration
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The in-room microphone gives way to any other app that needs it: a
 * WhatsApp or phone call, a voice note, a recorder. Two apps never hold the
 * microphone at once.
 *
 * flutter_webrtc asks for audio focus when the mic opens but its focus
 * listener does nothing, so on its own the game keeps capturing while a
 * call runs in another app. While Dart's mic is open ([watch] to [unwatch])
 * this class listens for two signals and tells Dart `taken` once:
 *
 * 1. Audio focus: another app's call or recording takes focus
 *    (AUDIOFOCUS_LOSS or AUDIOFOCUS_LOSS_TRANSIENT). A short duck for a
 *    notification is not a taker and is ignored.
 * 2. Android 10 and later: the system reports this app's own recording as
 *    silenced because another app is capturing
 *    (AudioRecordingConfiguration.isClientSilenced).
 *
 * Dart closes the microphone and tells the server; the player turns it on
 * again with a tap once the other app is done. Nothing reopens on its own.
 * No permission is needed for either signal.
 */
class MicGuard(context: Context, messenger: BinaryMessenger) {
    private val audioManager =
        context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    private val channel = MethodChannel(messenger, CHANNEL)
    private val main = Handler(Looper.getMainLooper())
    private var watching = false
    private var told = false
    private var focusRequest: AudioFocusRequest? = null

    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        Diag.d("mic", "focus_change", "change" to change)
        when (change) {
            AudioManager.AUDIOFOCUS_LOSS,
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> taken("focus")
        }
    }

    private val recordingCallback: AudioManager.AudioRecordingCallback? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            object : AudioManager.AudioRecordingCallback() {
                override fun onRecordingConfigChanged(
                    configs: MutableList<AudioRecordingConfiguration>,
                ) {
                    if (configs.any { it.isClientSilenced }) {
                        taken("silenced")
                    }
                }
            }
        } else {
            null
        }

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "watch" -> {
                    watch()
                    result.success(null)
                }
                "unwatch" -> {
                    unwatch()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun watch() {
        val am = audioManager ?: return
        if (watching) {
            return
        }
        watching = true
        told = false
        val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                .setOnAudioFocusChangeListener(focusListener, main)
                .build()
            focusRequest = request
            am.requestAudioFocus(request)
        } else {
            @Suppress("DEPRECATION")
            am.requestAudioFocus(
                focusListener,
                AudioManager.STREAM_VOICE_CALL,
                AudioManager.AUDIOFOCUS_GAIN,
            )
        }
        recordingCallback?.let { am.registerAudioRecordingCallback(it, main) }
        Diag.d("mic", "watch", "focus_granted" to granted)
        // A phone call already ringing or running refuses the request.
        if (granted == AudioManager.AUDIOFOCUS_REQUEST_FAILED) {
            taken("focus")
        }
    }

    private fun unwatch() {
        val am = audioManager ?: return
        if (!watching) {
            return
        }
        watching = false
        Diag.d("mic", "unwatch")
        recordingCallback?.let { am.unregisterAudioRecordingCallback(it) }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            focusRequest?.let { am.abandonAudioFocusRequest(it) }
            focusRequest = null
        } else {
            @Suppress("DEPRECATION")
            am.abandonAudioFocus(focusListener)
        }
    }

    private fun taken(reason: String) {
        if (!watching || told) {
            return
        }
        told = true
        Diag.d("mic", "taken", "reason" to reason)
        channel.invokeMethod("taken", reason)
    }

    fun dispose() {
        unwatch()
        channel.setMethodCallHandler(null)
    }

    companion object {
        const val CHANNEL = "app.fayad.ludo/mic"
    }
}
