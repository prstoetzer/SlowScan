import AudioToolbox
import CoreAudio
import Foundation

/// Plays a prepared sample buffer (or a looping tone) on any CoreAudio output
/// device through an AUHAL unit. The same mono signal feeds every channel.
final class AudioOutput {
    private var unit: AudioUnit?
    private let lock = NSLock()
    private var program: [Float] = []
    private var position = 0
    private var looping = false
    private var active = false
    private(set) var sampleRate: Double = 48000

    /// Called on the main queue when a non-looping program has been fully rendered.
    var onFinished: (() -> Void)?

    var isRunning: Bool { unit != nil }

    deinit { stop() }

    /// Current playback position and program length, in samples.
    var progress: (position: Int, total: Int) {
        lock.lock(); defer { lock.unlock() }
        return (position, program.count)
    }

    /// The rate the device will run at; encode at this rate.
    static func preferredSampleRate(deviceID: AudioDeviceID) -> Double {
        let r = AudioDevices.nominalSampleRate(deviceID)
        return r > 0 ? r : 48000
    }

    func play(_ samples: [Float], sampleRate rate: Double, deviceID: AudioDeviceID, loop: Bool = false) throws {
        stop()
        lock.lock()
        program = samples
        position = 0
        looping = loop
        active = true
        lock.unlock()

        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output,
                                             componentSubType: kAudioUnitSubType_HALOutput,
                                             componentManufacturer: kAudioUnitManufacturer_Apple,
                                             componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &desc) else {
            throw AudioError.message("The HAL audio unit is not available.")
        }
        var created: AudioUnit?
        try audioCheck(AudioComponentInstanceNew(component, &created), "create output unit")
        guard let au = created else { throw AudioError.message("Could not create the output audio unit.") }
        do {
            var one: UInt32 = 1
            var zero: UInt32 = 0
            let u32 = UInt32(MemoryLayout<UInt32>.size)
            try audioCheck(AudioUnitSetProperty(au, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &one, u32), "enable output")
            try audioCheck(AudioUnitSetProperty(au, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &zero, u32), "disable input")
            var device = deviceID
            try audioCheck(AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                                &device, UInt32(MemoryLayout<AudioDeviceID>.size)), "select output device")

            var hw = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try audioCheck(AudioUnitGetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &hw, &size),
                           "read output format")
            let channels = max(1, min(8, Int(hw.mChannelsPerFrame)))
            var client = AudioStreamBasicDescription(
                mSampleRate: rate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
            try audioCheck(AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &client,
                                                UInt32(MemoryLayout<AudioStreamBasicDescription>.size)), "set output format")

            var callback = AURenderCallbackStruct(inputProc: slowScanOutputCallback,
                                                  inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
            try audioCheck(AudioUnitSetProperty(au, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                                &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "install render callback")
            try audioCheck(AudioUnitInitialize(au), "initialize output")
            sampleRate = rate
            unit = au
            try audioCheck(AudioOutputUnitStart(au), "start output")
        } catch {
            unit = nil
            AudioUnitUninitialize(au)
            AudioComponentInstanceDispose(au)
            throw error
        }
    }

    func stop() {
        if let au = unit {
            AudioOutputUnitStop(au)
            AudioUnitUninitialize(au)
            AudioComponentInstanceDispose(au)
            unit = nil
        }
        lock.lock()
        active = false
        program = []
        position = 0
        lock.unlock()
    }

    /// Called on the CoreAudio I/O thread.
    fileprivate func render(_ frames: UInt32, _ data: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus {
        guard let data else { return noErr }
        let list = UnsafeMutableAudioBufferListPointer(data)
        guard list.count > 0, let first = list[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
        let n = Int(frames)
        var finished = false
        lock.lock()
        let count = program.count
        program.withUnsafeBufferPointer { src in
            for i in 0..<n {
                if position < count {
                    first[i] = src[position]
                    position += 1
                } else if looping && count > 0 {
                    position = 1
                    first[i] = src[0]
                } else {
                    first[i] = 0
                    if active {
                        active = false
                        finished = true
                    }
                }
            }
        }
        lock.unlock()
        if list.count > 1 {
            for b in 1..<list.count {
                if let dst = list[b].mData {
                    memcpy(dst, first, n * MemoryLayout<Float>.size)
                }
            }
        }
        if finished {
            DispatchQueue.main.async { [weak self] in self?.onFinished?() }
        }
        return noErr
    }
}

private func slowScanOutputCallback(_ refCon: UnsafeMutableRawPointer,
                                    _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                                    _ timeStamp: UnsafePointer<AudioTimeStamp>,
                                    _ bus: UInt32,
                                    _ frames: UInt32,
                                    _ data: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus {
    let output = Unmanaged<AudioOutput>.fromOpaque(refCon).takeUnretainedValue()
    return output.render(frames, data)
}
