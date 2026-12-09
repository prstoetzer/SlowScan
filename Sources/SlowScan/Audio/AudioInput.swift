import AudioToolbox
import CoreAudio
import Foundation
import SSTVCore

/// Captures audio from any CoreAudio input device with an AUHAL unit and
/// pushes mono Float32 samples into a ring buffer for the DSP queue.
final class AudioInput {
    let ring = SampleRingBuffer(capacity: 192_000 * 4)
    private(set) var sampleRate: Double = 0
    private(set) var channelCount = 1
    /// 0 = first (left), 1 = second (right), 2 = mix of the first two.
    var channelSelection = 0

    private var unit: AudioUnit?
    private var bufferList: UnsafeMutableAudioBufferListPointer?
    private var channelBuffers: [UnsafeMutablePointer<Float>] = []
    private var mixBuffer: UnsafeMutablePointer<Float>?
    private var maxFrames: UInt32 = 0

    var isRunning: Bool { unit != nil }

    deinit { stop() }

    func start(deviceID: AudioDeviceID) throws {
        stop()
        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output,
                                             componentSubType: kAudioUnitSubType_HALOutput,
                                             componentManufacturer: kAudioUnitManufacturer_Apple,
                                             componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &desc) else {
            throw AudioError.message("The HAL audio unit is not available.")
        }
        var created: AudioUnit?
        try audioCheck(AudioComponentInstanceNew(component, &created), "create input unit")
        guard let au = created else { throw AudioError.message("Could not create the input audio unit.") }

        do {
            var one: UInt32 = 1
            var zero: UInt32 = 0
            let u32 = UInt32(MemoryLayout<UInt32>.size)
            try audioCheck(AudioUnitSetProperty(au, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &one, u32), "enable input")
            try audioCheck(AudioUnitSetProperty(au, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &zero, u32), "disable output")
            var device = deviceID
            try audioCheck(AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                                &device, UInt32(MemoryLayout<AudioDeviceID>.size)), "select input device")

            var hw = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try audioCheck(AudioUnitGetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hw, &size),
                           "read input format")
            var rate = hw.mSampleRate
            if rate <= 0 { rate = AudioDevices.nominalSampleRate(deviceID) }
            if rate <= 0 { rate = 48000 }
            let channels = max(1, min(8, Int(hw.mChannelsPerFrame)))

            var client = AudioStreamBasicDescription(
                mSampleRate: rate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
            try audioCheck(AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &client,
                                                UInt32(MemoryLayout<AudioStreamBasicDescription>.size)), "set input format")

            var frames: UInt32 = 0
            var fsize = u32
            if AudioUnitGetProperty(au, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &frames, &fsize) != noErr {
                frames = 0
            }
            allocateBuffers(channels: channels, frames: max(frames, 8192))

            var callback = AURenderCallbackStruct(inputProc: slowScanInputCallback,
                                                  inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
            try audioCheck(AudioUnitSetProperty(au, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                                                &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "install input callback")
            try audioCheck(AudioUnitInitialize(au), "initialize input")
            sampleRate = rate
            channelCount = channels
            ring.clear()
            unit = au
            try audioCheck(AudioOutputUnitStart(au), "start input")
        } catch {
            unit = nil
            AudioUnitUninitialize(au)
            AudioComponentInstanceDispose(au)
            freeBuffers()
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
        freeBuffers()
    }

    private func allocateBuffers(channels: Int, frames: UInt32) {
        freeBuffers()
        let list = AudioBufferList.allocate(maximumBuffers: channels)
        for i in 0..<channels {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: Int(frames))
            p.initialize(repeating: 0, count: Int(frames))
            channelBuffers.append(p)
            list[i] = AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 4, mData: UnsafeMutableRawPointer(p))
        }
        bufferList = list
        let mix = UnsafeMutablePointer<Float>.allocate(capacity: Int(frames))
        mix.initialize(repeating: 0, count: Int(frames))
        mixBuffer = mix
        maxFrames = frames
    }

    private func freeBuffers() {
        if let list = bufferList {
            free(list.unsafeMutablePointer)
            bufferList = nil
        }
        for p in channelBuffers { p.deallocate() }
        channelBuffers.removeAll()
        mixBuffer?.deallocate()
        mixBuffer = nil
        maxFrames = 0
    }

    /// Called on the CoreAudio I/O thread.
    fileprivate func render(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                            _ timeStamp: UnsafePointer<AudioTimeStamp>,
                            _ bus: UInt32, _ frames: UInt32) -> OSStatus {
        guard let au = unit, let list = bufferList, let mix = mixBuffer else { return noErr }
        let n = min(frames, maxFrames)
        for i in 0..<list.count {
            list[i].mDataByteSize = n * 4
            list[i].mData = UnsafeMutableRawPointer(channelBuffers[i])
        }
        let status = AudioUnitRender(au, flags, timeStamp, bus, n, list.unsafeMutablePointer)
        guard status == noErr else { return status }
        let count = Int(n)
        let sel = channelSelection
        if channelBuffers.count == 1 || sel == 0 {
            ring.write(channelBuffers[0], count: count)
        } else if sel == 1 {
            ring.write(channelBuffers[1], count: count)
        } else {
            let a = channelBuffers[0], b = channelBuffers[1]
            for k in 0..<count { mix[k] = 0.5 * (a[k] + b[k]) }
            ring.write(mix, count: count)
        }
        return noErr
    }
}

private func slowScanInputCallback(_ refCon: UnsafeMutableRawPointer,
                                   _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                                   _ timeStamp: UnsafePointer<AudioTimeStamp>,
                                   _ bus: UInt32,
                                   _ frames: UInt32,
                                   _ data: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus {
    let input = Unmanaged<AudioInput>.fromOpaque(refCon).takeUnretainedValue()
    return input.render(flags, timeStamp, bus, frames)
}
