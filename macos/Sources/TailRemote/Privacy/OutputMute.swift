import CoreAudio
import Foundation

/// Touch only a writable output mute control. Never approximate mute by
/// changing volume or changing the selected audio device.
@MainActor
final class OutputMute {
    private var target: AudioDeviceID?
    private var changed = false
    private var mute = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)

    private func read(_ device: AudioObjectID, _ property: AudioObjectPropertyAddress) -> UInt32? {
        var property = property, value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private var device: AudioDeviceID? {
        read(AudioObjectID(kAudioObjectSystemObject), AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain))
    }

    private func set(_ device: AudioDeviceID, _ value: UInt32) -> Bool {
        var value = value
        return AudioObjectSetPropertyData(device, &mute, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    var available: Bool {
        var writable = DarwinBoolean(false)
        guard let device, AudioObjectIsPropertySettable(device, &mute, &writable) == noErr else { return false }
        return writable.boolValue && read(device, mute) != nil
    }
    var enabled: Bool { target != nil }
    var muted: Bool { device.flatMap { read($0, mute) } == 1 }

    func begin() throws {
        guard !enabled, available, let device, let previous = read(device, mute) else {
            throw PlatformError("Audio mute unavailable.", status: 409)
        }
        if previous == 0 && !set(device, 1) { throw PlatformError("Cannot mute this output.", status: 409) }
        target = device
        changed = previous == 0
    }

    func reconcile() {
        guard let target else { return }
        if device != target {
            restore()
            try? begin()
        } else if read(target, mute) == 0 {
            // Respect a change made directly on the Mac.
            changed = false
            self.target = nil
        }
    }

    func restore() {
        if let target, changed, read(target, mute) == 1 { _ = set(target, 0) }
        target = nil
        changed = false
    }
}
