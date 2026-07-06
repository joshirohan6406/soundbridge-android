package com.soundbridge.soundbridge_android

import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import kotlin.math.max

class MicUdpStreamer : HostAudioStreamer {
    companion object {
        private const val FRAME_DURATION_MS = 20
    }

    @Volatile
    private var audioRecord: AudioRecord? = null

    @Volatile
    private var socket: DatagramSocket? = null

    @Volatile
    private var encoder: OpusPacketEncoder? = null

    @Volatile
    private var running = false

    @Volatile
    private var modeIndex = 1

    private var sequenceNumber = 0
    private val clients = ConcurrentHashMap<String, InetSocketAddress>()
    private val captureExecutor = Executors.newSingleThreadExecutor()

    override fun start(sampleRate: Int, channels: Int, modeIndex: Int) {
        stop()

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
        require(minBufferSize > 0) { "Microphone configuration is not supported on this device." }

        val frameBytes = (sampleRate / (1000 / FRAME_DURATION_MS)) * channels * 2
        val bufferSize = max(minBufferSize, frameBytes * 2)
        val audioFormat = AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setSampleRate(sampleRate)
            .setChannelMask(inputChannelConfig)
            .build()
        val recorder = buildRecorder(audioFormat, bufferSize)

        try {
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
                        releaseResources()
                    }
                }
            }
        } catch (error: Throwable) {
            releaseResources()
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
        releaseResources()
    }

    @Synchronized
    private fun releaseResources() {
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

        clients.clear()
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

    private fun buildRecorder(audioFormat: AudioFormat, bufferSize: Int): AudioRecord {
        val preferredSources = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                add(MediaRecorder.AudioSource.UNPROCESSED)
            }
            add(MediaRecorder.AudioSource.VOICE_RECOGNITION)
            add(MediaRecorder.AudioSource.MIC)
        }

        var lastError: Throwable? = null
        for (audioSource in preferredSources) {
            try {
                val builder = AudioRecord.Builder()
                    .setAudioSource(audioSource)
                    .setAudioFormat(audioFormat)
                    .setBufferSizeInBytes(bufferSize)
                val recorder = builder.build()
                if (recorder.state == AudioRecord.STATE_INITIALIZED) {
                    return recorder
                }
                recorder.release()
            } catch (error: Throwable) {
                lastError = error
            }
        }

        throw lastError ?: IllegalStateException("Unable to initialize microphone recorder.")
    }
}
