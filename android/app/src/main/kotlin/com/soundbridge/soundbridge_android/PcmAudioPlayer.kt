package com.soundbridge.soundbridge_android

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import java.util.concurrent.LinkedBlockingDeque
import kotlin.math.max

class PcmAudioPlayer {
    companion object {
        private const val FRAME_DURATION_MS = 20
        private const val MAX_PENDING_FRAMES = 4
    }

    @Volatile
    private var audioTrack: AudioTrack? = null

    @Volatile
    private var started = false

    @Volatile
    private var softwareGain = 1f

    private val pendingFrames = LinkedBlockingDeque<ByteArray>(MAX_PENDING_FRAMES)
    private var playbackThread: Thread? = null

    fun start(sampleRate: Int, channels: Int) {
        stop()

        val channelConfig = if (channels == 1) {
            AudioFormat.CHANNEL_OUT_MONO
        } else {
            AudioFormat.CHANNEL_OUT_STEREO
        }

        val minBufferSize = AudioTrack.getMinBufferSize(
            sampleRate,
            channelConfig,
            AudioFormat.ENCODING_PCM_16BIT
        )
        val frameBytes = (sampleRate / (1000 / FRAME_DURATION_MS)) * channels * 2
        val bufferSize = max(minBufferSize, frameBytes * 3)

        val trackBuilder = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(sampleRate)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(channelConfig)
                    .build()
            )
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setBufferSizeInBytes(bufferSize)
            .setSessionId(AudioManager.AUDIO_SESSION_ID_GENERATE)
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
            trackBuilder.setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
        }
        val track = trackBuilder.build()

        track.play()
        audioTrack = track
        started = true
        pendingFrames.clear()
        playbackThread = Thread {
            while (started) {
                val currentTrack = audioTrack ?: break
                val frame = try {
                    pendingFrames.takeFirst()
                } catch (_: InterruptedException) {
                    break
                }
                if (!started || audioTrack !== currentTrack) {
                    continue
                }
                try {
                    currentTrack.write(frame, 0, frame.size, AudioTrack.WRITE_BLOCKING)
                } catch (_: Throwable) {
                }
            }
        }.apply {
            name = "soundbridge-audio-writer"
            isDaemon = true
            start()
        }
    }

    fun enqueue(data: ByteArray) {
        if (!started || audioTrack == null) {
            return
        }

        val pcmCopy = applyGain(data.copyOf(), softwareGain)
        while (!pendingFrames.offerLast(pcmCopy)) {
            pendingFrames.pollFirst()
        }
    }

    fun setVolume(volume: Float) {
        softwareGain = volume.coerceIn(0f, 2f)
        audioTrack?.setVolume(volume.coerceIn(0f, 1f))
    }

    fun stop() {
        started = false
        pendingFrames.clear()
        playbackThread?.interrupt()
        playbackThread = null
        val track = audioTrack
        audioTrack = null
        if (track != null) {
            try {
                track.pause()
            } catch (_: Throwable) {
            }
            try {
                track.flush()
            } catch (_: Throwable) {
            }
            try {
                track.stop()
            } catch (_: Throwable) {
            }
            try {
                track.release()
            } catch (_: Throwable) {
            }
        }
    }

    private fun applyGain(input: ByteArray, gain: Float): ByteArray {
        if (gain <= 1f) {
            return input
        }

        var index = 0
        while (index + 1 < input.size) {
            val sample = ((input[index + 1].toInt() shl 8) or (input[index].toInt() and 0xFF)).toShort()
            val boosted = (sample.toInt() * gain).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
            input[index] = (boosted and 0xFF).toByte()
            input[index + 1] = ((boosted shr 8) and 0xFF).toByte()
            index += 2
        }
        return input
    }
}
