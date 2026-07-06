package com.soundbridge.soundbridge_android

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.projection.MediaProjection
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.annotation.RequiresApi
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import kotlin.math.max

@RequiresApi(Build.VERSION_CODES.Q)
class SystemAudioUdpStreamer(
    private val projectionProvider: () -> MediaProjection?,
    private val onProjectionInvalidated: () -> Unit = {}
) : HostAudioStreamer {
    companion object {
        private const val FRAME_DURATION_MS = 20
    }

    @Volatile
    private var audioRecord: AudioRecord? = null

    @Volatile
    private var socket: DatagramSocket? = null

    @Volatile
    private var mediaProjection: MediaProjection? = null

    @Volatile
    private var encoder: OpusPacketEncoder? = null

    @Volatile
    private var projectionCallback: MediaProjection.Callback? = null

    @Volatile
    private var running = false

    @Volatile
    private var modeIndex = 1

    private var sequenceNumber = 0
    private val clients = ConcurrentHashMap<String, InetSocketAddress>()
    private val captureExecutor = Executors.newSingleThreadExecutor()

    override fun start(sampleRate: Int, channels: Int, modeIndex: Int) {
        stop()

        try {
            val projection = projectionProvider()
                ?: throw IllegalStateException("System audio permission is required before hosting.")
            mediaProjection = projection
            projectionCallback = object : MediaProjection.Callback() {
                override fun onStop() {
                    releaseResources(stopProjection = false, invalidatePermission = true)
                }
            }.also { callback ->
                projection.registerCallback(
                    callback,
                    Handler(Looper.getMainLooper())
                )
            }

            val inputChannelConfig = if (channels == 1) {
                AudioFormat.CHANNEL_IN_MONO
            } else {
                AudioFormat.CHANNEL_IN_STEREO
            }
            val minBufferSize = AudioRecord.getMinBufferSize(
                sampleRate,
                inputChannelConfig,
                AudioFormat.ENCODING_PCM_16BIT
            )
            require(minBufferSize > 0) { "System audio capture is not supported on this device." }

            val frameBytes = (sampleRate / (1000 / FRAME_DURATION_MS)) * channels * 2
            val bufferSize = max(minBufferSize, frameBytes * 2)
            val audioFormat = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(sampleRate)
                .setChannelMask(inputChannelConfig)
                .build()
            val captureConfig = AudioPlaybackCaptureConfiguration.Builder(projection)
                .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                .addMatchingUsage(AudioAttributes.USAGE_GAME)
                .build()

            val recorder = AudioRecord.Builder()
                .setAudioFormat(audioFormat)
                .setBufferSizeInBytes(bufferSize)
                .setAudioPlaybackCaptureConfig(captureConfig)
                .build()
            require(recorder.state == AudioRecord.STATE_INITIALIZED) {
                "Unable to initialize system audio capture."
            }

            val packetEncoder = OpusPacketEncoder(sampleRate, channels)
            recorder.startRecording()
            audioRecord = recorder
            encoder = packetEncoder
            socket = DatagramSocket()
            running = true
            this.modeIndex = modeIndex
            sequenceNumber = 0

            captureExecutor.execute {
                try {
                    val frameBuffer = ByteArray(frameBytes)
                    while (running) {
                        val currentRecorder = audioRecord ?: break
                        val bytesRead = try {
                            currentRecorder.read(
                                frameBuffer,
                                0,
                                frameBuffer.size,
                                AudioRecord.READ_BLOCKING
                            )
                        } catch (_: Throwable) {
                            break
                        }
                        if (bytesRead <= 0) {
                            continue
                        }

                        val payload = if (bytesRead == frameBuffer.size) {
                            frameBuffer.copyOf()
                        } else {
                            frameBuffer.copyOf(bytesRead)
                        }
                        val encodedPackets = encoder?.encode(payload).orEmpty()
                        val currentSocket = socket ?: break

                        for (encodedPayload in encodedPackets) {
                            val packetBytes = buildPacket(encodedPayload, channels)
                            for (client in clients.values) {
                                try {
                                    currentSocket.send(
                                        DatagramPacket(
                                            packetBytes,
                                            packetBytes.size,
                                            client.address,
                                            client.port
                                        )
                                    )
                                } catch (_: Throwable) {
                                }
                            }
                        }
                    }
                } finally {
                    if (running) {
                        releaseResources(stopProjection = true, invalidatePermission = true)
                    }
                }
            }
        } catch (error: Throwable) {
            releaseResources(stopProjection = true, invalidatePermission = true)
            throw error
        }
    }

    override fun addClient(deviceId: String, ip: String, port: Int) {
        clients[deviceId] = InetSocketAddress(ip, port)
    }

    override fun removeClient(deviceId: String) {
        clients.remove(deviceId)
    }

    override fun clearClients() {
        clients.clear()
    }

    override fun setMode(modeIndex: Int) {
        this.modeIndex = modeIndex
    }

    override fun isRunning(): Boolean = running

    override fun stop() {
        releaseResources(stopProjection = true, invalidatePermission = true)
    }

    private fun buildPacket(payload: ByteArray, channels: Int): ByteArray {
        val timestampUs = System.currentTimeMillis() * 1000L
        val buffer = ByteBuffer.allocate(16 + payload.size).order(ByteOrder.BIG_ENDIAN)
        buffer.putInt(sequenceNumber++)
        buffer.putLong(timestampUs)
        buffer.putShort(payload.size.toShort())
        buffer.put(channels.toByte())
        buffer.put(modeIndex.toByte())
        buffer.put(payload)
        return buffer.array()
    }

    @Synchronized
    private fun releaseResources(
        stopProjection: Boolean,
        invalidatePermission: Boolean
    ) {
        running = false

        val recorder = audioRecord
        audioRecord = null
        if (recorder != null) {
            try {
                recorder.stop()
            } catch (_: Throwable) {
            }
            try {
                recorder.release()
            } catch (_: Throwable) {
            }
        }

        val datagramSocket = socket
        socket = null
        try {
            datagramSocket?.close()
        } catch (_: Throwable) {
        }

        val packetEncoder = encoder
        encoder = null
        try {
            packetEncoder?.release()
        } catch (_: Throwable) {
        }

        val projection = mediaProjection
        mediaProjection = null
        val callback = projectionCallback
        projectionCallback = null
        if (projection != null && callback != null) {
            try {
                projection.unregisterCallback(callback)
            } catch (_: Throwable) {
            }
        }
        if (stopProjection) {
            try {
                projection?.stop()
            } catch (_: Throwable) {
            }
        }

        clients.clear()

        if (invalidatePermission) {
            onProjectionInvalidated()
        }
    }
}
