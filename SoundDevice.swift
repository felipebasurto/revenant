// Shared by both apps: asking sound devices, and telling them.
import CoreAudio

/// A property of a sound device; nil when it has none.
func soundProperty<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ empty: T,
                      _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: 0)
    var value = empty, size = UInt32(MemoryLayout<T>.size)
    let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
    return status == noErr ? value : nil
}

@discardableResult
func setSoundProperty<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: 0)
    return withUnsafePointer(to: value) {
        AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), $0) == noErr
    }
}

func defaultOutput() -> AudioObjectID? {
    soundProperty(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0))
        .flatMap { $0 == 0 ? nil : $0 }
}
