package com.soundbridge.soundbridge_android

import android.media.MediaCodec
import android.media.MediaFormat

class OpusPacketEncoder(
    sampleRate: Int,
    channels: Int
) {
    companion object {
        private const val MIME_TYPE = MediaFormat.MIMETYPE_AUDIO_OPUS
        private const val BITRATE_MONO = 48_000
        private const val BITRATE_STEREO = 64_000
    }

    private val codec: MediaCodec = MediaCodec.createEncoderByType(MIME_TYPE)
    private val bufferInfo = MediaCodec.BufferInfo()
    private var presentationTimeUs = 0L

    init {
        val format = MediaFormat.createAudioFormat(MIME_TYPE, sampleRate, channels).apply {
            setInteger(
                MediaFormat.KEY_BIT_RATE,
                if (channels == 1) BITRATE_MONO else BITRATE_STEREO
            )
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, sampleRate * channels * 2)
        }
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()
    }

    fun encode(pcmBytes: ByteArray): List<ByteArray> {
        if (pcmBytes.isEmpty()) {
            return emptyList()
        }

        val inputIndex = codec.dequeueInputBuffer(10_000)
        if (inputIndex < 0) {
            return emptyList()
        }

        codec.getInputBuffer(inputIndex)?.apply {
            clear()
            put(pcmBytes)
        }
        codec.queueInputBuffer(
            inputIndex,
            0,
            pcmBytes.size,
            presentationTimeUs,
            0
        )
        presentationTimeUs += 20_000L

        val outputs = mutableListOf<ByteArray>()
        while (true) {
            when (val outputIndex = codec.dequeueOutputBuffer(bufferInfo, 0)) {
                MediaCodec.INFO_TRY_AGAIN_LATER -> return outputs
                MediaCodec.INFO_OUTPUT_FORMAT_CHANGED,
                MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> continue
                else -> {
                    if (outputIndex >= 0) {
                        val outputBuffer = codec.getOutputBuffer(outputIndex)
                        if (outputBuffer != null &&
                            bufferInfo.size > 0 &&
                            (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0
                        ) {
                            val packet = ByteArray(bufferInfo.size)
                            outputBuffer.position(bufferInfo.offset)
                            outputBuffer.limit(bufferInfo.offset + bufferInfo.size)
                            outputBuffer.get(packet)
                            outputs.add(packet)
                        }
                        codec.releaseOutputBuffer(outputIndex, false)
                    }
                }
            }
        }
    }

    fun release() {
        try {
            codec.stop()
        } catch (_: Throwable) {
        }
        try {
            codec.release()
        } catch (_: Throwable) {
        }
    }
}
