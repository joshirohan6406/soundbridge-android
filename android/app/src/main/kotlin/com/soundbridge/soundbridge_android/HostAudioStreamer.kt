package com.soundbridge.soundbridge_android

interface HostAudioStreamer {
    fun start(sampleRate: Int, channels: Int, modeIndex: Int)
    fun addClient(deviceId: String, ip: String, port: Int)
    fun removeClient(deviceId: String)
    fun clearClients()
    fun setMode(modeIndex: Int)
    fun isRunning(): Boolean
    fun stop()
}
