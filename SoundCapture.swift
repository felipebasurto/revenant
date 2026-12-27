// New Mac: takes what it is about to play through its own speakers, keeps them quiet meanwhile and hands the sound over.
// Only its own speakers: with headphones or a monitor chosen, sound stays there. During a call it stays here as well,
// since the call only cancels the echo of what this Mac plays.
import CoreAudio
import AudioToolbox
import Foundation
import QuartzCore

final class SoundCapture {
    static var supported: Bool { if #available(macOS 14.2, *) { return true } else { return false } }

    /// Payloads of `sound` and `volume` messages, on a queue of its own.
    var onSound: ((Data) -> Void)?
    var onVolume: ((Data) -> Void)?

    private let queue = DispatchQueue(label: "sound", qos: .userInteractive)
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private typealias Watch = (object: AudioObjectID, address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)
    private var on = false
    private var chosen: [Watch] = []            // which output is chosen
    private var watches: [Watch] = []           // the speakers, while they are the chosen output
    private var speakers: AudioObjectID?
    private var timer: DispatchSourceTimer?
    private var lastUsed: CFTimeInterval = 0
    private var tap = AudioObjectID(0), device = AudioObjectID(0)
    private var reader: AudioDeviceIOProcID?
    private var number: UInt32 = 0
    private var rate: UInt32 = 48000
    private var taken: [UInt32: CFTimeInterval] = [:]     // when the sound of some packets was taken
    private var delays: [Double] = []

    func set(_ on: Bool) {
        queue.async { [weak self] in
            guard let self = self, on != self.on, SoundCapture.supported else { return }
            self.on = on
            if on {
                // Taking sound must not keep this Mac awake.
                setSoundProperty(self.system, kAudioHardwarePropertySleepingIsAllowed, UInt32(1))
                self.chosen = [self.watch(self.system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in self?.outputChanged() }]
                self.outputChanged()
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(200))
                timer.setEventHandler { [weak self] in self?.decide() }
                timer.resume()
                self.timer = timer
            } else {
                self.timer?.cancel()
                self.timer = nil
                self.stop()
                self.forget(&self.watches)
                self.forget(&self.chosen)
                self.speakers = nil
                self.onVolume?(Data([0]))
            }
        }
    }

    /// The other Mac says how many microseconds were left until packet `number` is heard.
    func heard(_ number: UInt32, in microseconds: UInt32) {
        queue.async {
            guard let since = self.taken.removeValue(forKey: number) else { return }
            self.delays.append(CACurrentMediaTime() - since + Double(microseconds) / 1_000_000)
        }
    }

    /// Median since the last time, in seconds.
    func takeDelay() -> Double? {
        queue.sync {
            defer { delays.removeAll() }
            return delays.isEmpty ? nil : delays.sorted()[delays.count / 2]
        }
    }

    // MARK: when

    private func watch(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ changed: @escaping () -> Void) -> Watch {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: 0)
        let block: AudioObjectPropertyListenerBlock = { _, _ in changed() }
        AudioObjectAddPropertyListenerBlock(object, &address, queue, block)
        return (object, address, block)
    }

    private func forget(_ watches: inout [Watch]) {
        for var watch in watches { AudioObjectRemovePropertyListenerBlock(watch.object, &watch.address, queue, watch.block) }
        watches = []
    }

    private func outputChanged() {
        guard on else { return }
        stop()
        forget(&watches)
        speakers = nil
        let scope = kAudioObjectPropertyScopeOutput
        guard let output = defaultOutput() else { return }
        // On Intel, headphones are another source of the same device.
        watches = [watch(output, kAudioDevicePropertyDataSource, scope) { [weak self] in self?.outputChanged() }]
        guard soundProperty(output, kAudioDevicePropertyDataSource, UInt32(0), scope) == 0x6973_706b else {     // 'ispk'
            log("sound stays: its own speakers are not the chosen output")
            return
        }
        speakers = output
        watches += [
            watch(output, kAudioDevicePropertyDeviceIsRunningSomewhere) { [weak self] in self?.decide() },
            watch(output, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope) { [weak self] in self?.sendVolume() },
            watch(output, kAudioDevicePropertyMute, scope) { [weak self] in self?.sendVolume() }]
        decide()
    }

    private func sendVolume() {
        let scope = kAudioObjectPropertyScopeOutput
        guard device != 0, let speakers = speakers,
              let volume = soundProperty(speakers, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(0), scope) else { return }
        var payload = Data()
        payload.append(u16: UInt16(max(0, min(1, volume)) * 65535))
        payload.append(soundProperty(speakers, kAudioDevicePropertyMute, UInt32(0), scope) == 1 ? 1 : 0)
        onVolume?(payload)
    }

    private func decide() {
        guard on, let speakers = speakers else { return }
        let used = soundProperty(speakers, kAudioDevicePropertyDeviceIsRunningSomewhere, UInt32(0)) == 1
        let now = CACurrentMediaTime()
        if used { lastUsed = now }
        if used, inCall() {
            if device != 0 { log("sound stays: there is a call") }
            stop()
        } else if used, device == 0 {
            if #available(macOS 14.2, *) { start() }
        } else if !used, now - lastUsed > 30 {
            stop()          // starting again takes a moment, so not after every sound
        }
    }

    /// Some app listens and plays at once. The system's own listener for “Hey Siri” does so whenever anything plays,
    /// and so does this one: taking the sound counts as listening.
    private func inCall() -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / 4)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return false }
        return processes.prefix(Int(size) / 4).contains {
            soundProperty($0, kAudioProcessPropertyIsRunningInput, UInt32(0)) == 1
                && soundProperty($0, kAudioProcessPropertyIsRunningOutput, UInt32(0)) == 1
                && soundProperty($0, kAudioProcessPropertyPID, pid_t(0)) != getpid()
                && soundProperty($0, kAudioProcessPropertyBundleID, "" as CFString) as String? != "com.apple.CoreSpeech"
        }
    }

    // MARK: taking it

    @available(macOS 14.2, *)
    private func start() {
        guard let speakers = speakers,
              let name = soundProperty(speakers, kAudioDevicePropertyDeviceUID, "" as CFString) as String? else { return }
        let wanted: CATapDescription
        if testing {        // only its own sound: whatever else plays is not part of the test
            var me = getpid(), object = AudioObjectID(0), size: UInt32 = 4
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                     mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
            AudioObjectGetPropertyData(system, &address, 4, &me, &size, &object)
            guard object != 0 else { return }
            wanted = CATapDescription(__processes: [NSNumber(value: object)], andDeviceUID: name, withStream: 0)
        } else {
            wanted = CATapDescription(__excludingProcesses: [], andDeviceUID: name, withStream: 0)
        }
        wanted.isPrivate = true
        wanted.muteBehavior = .mutedWhenTapped      // if this app dies, sound comes back by itself
        guard AudioHardwareCreateProcessTap(wanted, &tap) == noErr,
              let format = soundProperty(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription()),
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 else {
            log("cannot take the sound")
            return stop()
        }
        let made: [String: Any] = [
            kAudioAggregateDeviceUIDKey: "revenant-" + UUID().uuidString, kAudioAggregateDeviceNameKey: "Revenant",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: wanted.uuid.uuidString]]]
        guard AudioHardwareCreateAggregateDevice(made as CFDictionary, &device) == noErr else {
            log("cannot read the sound")
            return stop()
        }
        setSoundProperty(device, kAudioDevicePropertyBufferFrameSize, UInt32(256))
        let rate = UInt32(format.mSampleRate)
        self.rate = rate
        var silent = 0          // frames of silence in a row
        let status = AudioDeviceCreateIOProcIDWithBlock(&reader, device, nil) { [weak self] _, input, time, _, _ in
            guard let self = self, let samples = SoundCapture.samples(input) else { return }
            silent = samples.contains { $0 != 0 } ? 0 : silent + samples.count / 2
            // Half a second of silence is the end. After that nothing is sent until there is sound again.
            let over = silent > Int(rate) / 2
            if over, silent - samples.count / 2 > Int(rate) / 2 { return }
            let since = Double(AudioConvertHostTimeToNanos(time.pointee.mHostTime)) / 1e9
            self.queue.async { self.send(over ? [] : samples, since) }
        }
        guard status == noErr, AudioDeviceStart(device, reader) == noErr else {
            log("cannot start taking the sound")
            return stop()
        }
        log("taking the sound, \(rate) Hz")
        sendVolume()
    }

    private func send(_ samples: [Int16], _ since: CFTimeInterval) {
        guard device != 0 else { return }
        number &+= 1
        if taken.count > 1000 { taken.removeAll() }
        taken[number] = since
        var payload = Data(capacity: samples.count * 2 + 8)
        payload.append(u32: number)
        payload.append(u32: rate)
        samples.withUnsafeBytes { payload.append(contentsOf: $0) }
        onSound?(payload)
    }

    /// 16-bit stereo out of whatever the speakers take: one channel goes to both sides, extra ones are left out.
    private static func samples(_ input: UnsafePointer<AudioBufferList>) -> [Int16]? {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = buffers.first, let left = first.mData?.assumingMemoryBound(to: Float32.self), first.mNumberChannels > 0
        else { return nil }
        var right = left, step = Int(first.mNumberChannels)
        let frames = Int(first.mDataByteSize) / 4 / step
        if step > 1 { right = left + 1 } else if buffers.count > 1, let second = buffers[1].mData {
            (right, step) = (second.assumingMemoryBound(to: Float32.self), 1)
        }
        return [Int16](unsafeUninitializedCapacity: frames * 2) { out, count in
            for frame in 0..<frames {
                out[frame * 2] = Int16(max(-1, min(1, left[frame * step])) * 32767)
                out[frame * 2 + 1] = Int16(max(-1, min(1, right[frame * step])) * 32767)
            }
            count = frames * 2
        }
    }

    private func stop() {
        if device != 0 {
            if let reader = reader {
                AudioDeviceStop(device, reader)
                AudioDeviceDestroyIOProcID(device, reader)
            }
            AudioHardwareDestroyAggregateDevice(device)
            log("sound is back on this Mac")
            send([], 0)
        }
        if tap != 0, #available(macOS 14.2, *) { AudioHardwareDestroyProcessTap(tap) }
        (reader, device, tap) = (nil, 0, 0)
        taken.removeAll()
    }
}
