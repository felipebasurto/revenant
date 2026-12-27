// Old Mac: plays the sound of the new one. What waits to be played, and the pace, are in sound.c.
import AudioToolbox
import CoreAudio
import Foundation

final class SoundPlayer {
    // Opening the output takes half a second, and the picture must not wait for it.
    private let queue = DispatchQueue(label: "sound", qos: .userInteractive)
    private var unit: AudioUnit?
    private var waiting: OpaquePointer?
    private var rate: UInt32 = 0
    private var delay = 0.0         // of the device itself
    private var failed = false      // until the next connection
    private var wifi = true
    private var learned: [Bool: Double] = [true: 0.08, false: 0.02]      // how much sound to hold, by Wi-Fi and by cable
    private var packets = 0
    private var gaps: UInt32 = 0
    private var before: (device: AudioObjectID, volume: Float32, muted: UInt32)?

    /// Payload: u32 number, u32 frames per second, 16-bit stereo, little-endian; without samples, silence follows.
    /// Answers now and then with the number and the microseconds until that sound is heard.
    func play(_ payload: Data, wifi: Bool, answer: @escaping (Data) -> Void) {
        queue.async { if let news = self.take(payload, wifi: wifi) { answer(news) } }
    }

    private func take(_ payload: Data, wifi: Bool) -> Data? {
        let data = Data(payload)
        guard data.count >= 8, (data.count - 8) % 4 == 0 else { return nil }
        let rate = data.u32(at: 4)
        if rate != self.rate || unit == nil { start(rate, wifi: wifi) }
        guard let waiting = waiting else { return nil }
        if data.count == 8 {
            sound_end(waiting)
            return nil
        }
        let ahead = sound_ahead(waiting)
        // A copy of its own: samples inside `data` may start at an odd address.
        let samples = [Int16](unsafeUninitializedCapacity: (data.count - 8) / 2) { buffer, count in
            count = data.copyBytes(to: UnsafeMutableRawBufferPointer(buffer), from: 8..<data.count) / 2
        }
        _ = sound_write(waiting, samples, UInt32(samples.count / 2))
        packets += 1
        if sound_gaps(waiting) != gaps {
            gaps = sound_gaps(waiting)
            log(String(format: "sound ran out, %d times in %d packets; %.0f ms wait from now on", gaps, packets, sound_wait(waiting) * 1000))
        }
        guard packets % 200 == 0 else { return nil }
        var answer = Data(data.prefix(4))
        answer.append(u32: UInt32(max(0, ahead + delay) * 1_000_000))
        return answer
    }

    /// Payload: u16 volume, u8 muted. The keys of the new Mac move the volume of this one, which gets its own back later.
    func setVolume(_ payload: Data) { queue.async { self.changeVolume(payload) } }

    private func changeVolume(_ payload: Data) {
        guard !testing, let device = defaultOutput() else { return }
        guard payload.count == 3 else { return restoreVolume() }
        let scope = kAudioObjectPropertyScopeOutput
        if before == nil,
           let volume = soundProperty(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(0), scope) {
            before = (device, volume, soundProperty(device, kAudioDevicePropertyMute, UInt32(0), scope) ?? 0)
        }
        setSoundProperty(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(payload.u16(at: 0)) / 65535, scope)
        setSoundProperty(device, kAudioDevicePropertyMute, UInt32(payload[payload.startIndex + 2]), scope)
    }

    private func restoreVolume() {
        guard let before = before else { return }
        self.before = nil
        setSoundProperty(before.device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, before.volume, kAudioObjectPropertyScopeOutput)
        setSoundProperty(before.device, kAudioDevicePropertyMute, before.muted, kAudioObjectPropertyScopeOutput)
    }

    /// The other Mac is gone, or keeps its sound.
    func stop() {
        queue.async {
            self.close()
            self.failed = false
            self.restoreVolume()
        }
    }

    private func close() {
        if let unit = unit {
            AudioOutputUnitStop(unit)
            AudioComponentInstanceDispose(unit)     // it plays no more once this returns
        }
        if let waiting = waiting {
            log("sound stopped after \(packets) packets, ran out \(sound_gaps(waiting)) times")
            learned[wifi] = sound_wait(waiting)
            sound_free(waiting)
        }
        (unit, waiting, rate, packets, gaps) = (nil, nil, 0, 0, 0)
    }

    private func start(_ rate: UInt32, wifi: Bool) {
        close()
        self.wifi = wifi
        guard !failed, (8000...192_000).contains(rate) else { return }
        failed = true
        var kind = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_DefaultOutput,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        var made: AudioUnit?
        guard let device = defaultOutput(), let out = soundProperty(device, kAudioDevicePropertyNominalSampleRate, 0.0), out > 0,
              let component = AudioComponentFindNext(nil, &kind), AudioComponentInstanceNew(component, &made) == noErr,
              let unit = made, let waiting = sound_create(Double(rate), out, learned[wifi]!) else { return log("no sound output") }
        sound_set_quiet(waiting, testing)
        var format = AudioStreamBasicDescription(
            mSampleRate: out, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var callback = AURenderCallbackStruct(inputProc: sound_callback, inputProcRefCon: UnsafeMutableRawPointer(waiting))
        var frames: UInt32 = 128        // 3 ms instead of 12
        AudioUnitSetProperty(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &frames, 4)
        let status = [
            AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format,
                                 UInt32(MemoryLayout.size(ofValue: format))),
            AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback,
                                 UInt32(MemoryLayout.size(ofValue: callback))),
            AudioUnitInitialize(unit), AudioOutputUnitStart(unit)]
        guard status.allSatisfy({ $0 == noErr }) else {
            AudioComponentInstanceDispose(unit)
            sound_free(waiting)
            return log("sound output failed \(status)")
        }
        (self.unit, self.waiting, self.rate, failed) = (unit, waiting, rate, false)
        let used = soundProperty(device, kAudioDevicePropertyBufferFrameSize, UInt32(0)) ?? frames
        let scope = kAudioObjectPropertyScopeOutput
        delay = Double(used + (soundProperty(device, kAudioDevicePropertyLatency, UInt32(0), scope) ?? 0)
                       + (soundProperty(device, kAudioDevicePropertySafetyOffset, UInt32(0), scope) ?? 0)) / out
        log(String(format: "sound at %d Hz, played at %.0f Hz, %.1f ms in the device", rate, out, delay * 1000))
    }
}
