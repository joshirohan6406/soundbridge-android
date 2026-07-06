package com.soundbridge.soundbridge_android

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val audioPlayer = PcmAudioPlayer()
    private val micHostStreamer = MicUdpStreamer()
    private val systemHostStreamer by lazy {
        SystemAudioUdpStreamer(::obtainMediaProjection, ::clearMediaProjectionPermission)
    }
    private var activeHostStreamer: HostAudioStreamer? = null
    private var mediaProjectionResultCode: Int? = null
    private var mediaProjectionData: Intent? = null
    private var pendingSystemAudioPermissionResult: MethodChannel.Result? = null

    companion object {
        private const val SYSTEM_AUDIO_REQUEST_CODE = 4042
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "soundbridge/audio_playback"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val sampleRate = call.argument<Int>("sampleRate") ?: 48000
                    val channels = call.argument<Int>("channels") ?: 2
                    audioPlayer.start(sampleRate, channels)
                    result.success(null)
                }
                "writePcm" -> {
                    val data = call.argument<ByteArray>("data")
                    if (data == null) {
                        result.error("missing_data", "PCM payload is missing.", null)
                    } else {
                        audioPlayer.enqueue(data)
                        result.success(null)
                    }
                }
                "setVolume" -> {
                    val volume = (call.argument<Double>("volume") ?: 1.0).toFloat()
                    audioPlayer.setVolume(volume)
                    result.success(null)
                }
                "stop" -> {
                    audioPlayer.stop()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "soundbridge/audio_host"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isSystemAudioSupported" -> {
                    result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
                }
                "requestSystemAudioPermission" -> {
                    handleSystemAudioPermissionRequest(result)
                }
                "startHostAudio" -> {
                    val sampleRate = call.argument<Int>("sampleRate") ?: 48000
                    val channels = call.argument<Int>("channels") ?: 1
                    val modeIndex = call.argument<Int>("modeIndex") ?: 1
                    val source = call.argument<String>("source") ?: "microphone"
                    try {
                        val streamer = selectHostStreamer(source)
                        activeHostStreamer?.takeIf { it !== streamer }?.stop()
                        activeHostStreamer = streamer
                        streamer.start(sampleRate, channels, modeIndex)
                        result.success(null)
                    } catch (error: Throwable) {
                        result.error("host_start_failed", error.message, null)
                    }
                }
                "addClient" -> {
                    val deviceId = call.argument<String>("deviceId")
                    val ip = call.argument<String>("ip")
                    val port = call.argument<Int>("port") ?: 5555
                    if (deviceId.isNullOrBlank() || ip.isNullOrBlank()) {
                        result.error("invalid_client", "Client details are missing.", null)
                    } else {
                        activeHostStreamer?.addClient(deviceId, ip, port)
                        result.success(null)
                    }
                }
                "removeClient" -> {
                    val deviceId = call.argument<String>("deviceId")
                    if (deviceId.isNullOrBlank()) {
                        result.error("invalid_client", "Device id is missing.", null)
                    } else {
                        activeHostStreamer?.removeClient(deviceId)
                        result.success(null)
                    }
                }
                "clearClients" -> {
                    activeHostStreamer?.clearClients()
                    result.success(null)
                }
                "setMode" -> {
                    val modeIndex = call.argument<Int>("modeIndex") ?: 1
                    activeHostStreamer?.setMode(modeIndex)
                    result.success(null)
                }
                "isHostAudioRunning" -> {
                    result.success(activeHostStreamer?.isRunning() == true)
                }
                "stopHostAudio" -> {
                    activeHostStreamer?.stop()
                    activeHostStreamer = null
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // ── Foreground Service Channel ──
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "soundbridge/foreground_service"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val mode = call.argument<String>("mode") ?: "Music"
                    val hostName = call.argument<String>("hostName") ?: "Host"
                    AudioForegroundService.start(this, mode, hostName)
                    result.success(null)
                }
                "stop" -> {
                    AudioForegroundService.stop(this)
                    result.success(null)
                }
                "update" -> {
                    val mode = call.argument<String>("mode") ?: "Music"
                    val hostName = call.argument<String>("hostName") ?: "Host"
                    AudioForegroundService.start(this, mode, hostName)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun handleSystemAudioPermissionRequest(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.success(false)
            return
        }
        if (mediaProjectionResultCode != null && mediaProjectionData != null) {
            result.success(true)
            return
        }
        if (pendingSystemAudioPermissionResult != null) {
            result.error(
                "system_audio_request_in_progress",
                "System audio permission is already being requested.",
                null
            )
            return
        }

        pendingSystemAudioPermissionResult = result
        val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        startActivityForResult(manager.createScreenCaptureIntent(), SYSTEM_AUDIO_REQUEST_CODE)
    }

    private fun selectHostStreamer(source: String): HostAudioStreamer {
        return if (source == "system") {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                throw IllegalStateException("System audio capture requires Android 10 or newer.")
            }
            if (mediaProjectionResultCode == null || mediaProjectionData == null) {
                throw IllegalStateException("system_audio_permission_required")
            }
            systemHostStreamer
        } else {
            micHostStreamer
        }
    }

    private fun obtainMediaProjection(): MediaProjection? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            return null
        }
        val resultCode = mediaProjectionResultCode ?: return null
        val data = mediaProjectionData ?: return null
        val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        return manager.getMediaProjection(resultCode, data)
    }

    private fun clearMediaProjectionPermission() {
        mediaProjectionResultCode = null
        mediaProjectionData = null
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != SYSTEM_AUDIO_REQUEST_CODE) {
            return
        }

        val pendingResult = pendingSystemAudioPermissionResult
        pendingSystemAudioPermissionResult = null
        if (resultCode == Activity.RESULT_OK && data != null) {
            mediaProjectionResultCode = resultCode
            mediaProjectionData = data
            pendingResult?.success(true)
        } else {
            pendingResult?.success(false)
        }
    }

    override fun onDestroy() {
        activeHostStreamer?.stop()
        activeHostStreamer = null
        audioPlayer.stop()
        clearMediaProjectionPermission()
        super.onDestroy()
    }
}
