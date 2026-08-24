import Foundation
import CoreMedia
import VideoToolbox

/// Turns depacketized access units into `CMSampleBuffer`s for
/// `AVSampleBufferDisplayLayer`.
///
/// This is the zero-copy path (PRD V4 §6.2): VideoToolbox decodes into
/// IOSurface-backed pixel buffers and Core Animation samples them directly, so
/// frames never round-trip through CPU memory.
public final class H264SampleBuilder {
    public enum BuildError: Error, CustomStringConvertible {
        case noParameterSets
        case formatDescriptionFailed(OSStatus)
        case blockBufferFailed(OSStatus)
        case sampleBufferFailed(OSStatus)

        public var description: String {
            switch self {
            case .noParameterSets: "no SPS/PPS seen yet"
            case .formatDescriptionFailed(let s): "CMVideoFormatDescriptionCreate failed (\(s))"
            case .blockBufferFailed(let s): "CMBlockBufferCreate failed (\(s))"
            case .sampleBufferFailed(let s): "CMSampleBufferCreate failed (\(s))"
            }
        }
    }

    private(set) public var formatDescription: CMFormatDescription?
    private var sps: Data?
    private var pps: Data?
    private let clockRate: Int32

    /// Dimensions of the current format description, once known.
    public var dimensions: CMVideoDimensions? {
        formatDescription.map(CMVideoFormatDescriptionGetDimensions)
    }

    public init(clockRate: UInt32 = 90_000) {
        self.clockRate = Int32(clockRate)
    }

    /// Supplies parameter sets, from SDP `sprop-parameter-sets` or in-band.
    ///
    /// Rebuilds the format description only when a set actually changes, so a
    /// camera that repeats SPS/PPS on every keyframe — most of them do — does
    /// not churn the decoder.
    @discardableResult
    public func setParameterSets(_ sets: [Data]) throws -> Bool {
        var changed = false
        for nal in sets {
            guard let first = nal.first else { continue }
            switch first & 0x1F {
            case 7: if sps != nal { sps = nal; changed = true }
            case 8: if pps != nal { pps = nal; changed = true }
            default: continue
            }
        }
        guard changed, let sps, let pps else { return false }

        var format: CMFormatDescription?
        let status = sps.withUnsafeBytes { spsBuf in
            pps.withUnsafeBytes { ppsBuf in
                let pointers = [
                    spsBuf.bindMemory(to: UInt8.self).baseAddress!,
                    ppsBuf.bindMemory(to: UInt8.self).baseAddress!,
                ]
                let sizes = [sps.count, pps.count]
                return pointers.withUnsafeBufferPointer { p in
                    sizes.withUnsafeBufferPointer { s in
                        CMVideoFormatDescriptionCreateFromH264ParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 2,
                            parameterSetPointers: p.baseAddress!,
                            parameterSetSizes: s.baseAddress!,
                            nalUnitHeaderLength: 4, // AVCC, matching the depacketizer
                            formatDescriptionOut: &format
                        )
                    }
                }
            }
        }
        guard status == noErr, let format else {
            throw BuildError.formatDescriptionFailed(status)
        }
        formatDescription = format
        return true
    }

    /// Builds a decodable sample buffer from one access unit.
    public func makeSampleBuffer(from unit: H264Depacketizer.AccessUnit) throws -> CMSampleBuffer {
        // Cameras usually repeat parameter sets on keyframes. Honour them so a
        // mid-stream resolution change is picked up without a reconnect.
        if !unit.parameterSets.isEmpty {
            try? setParameterSets(unit.parameterSets)
        }
        guard let formatDescription else { throw BuildError.noParameterSets }

        var blockBuffer: CMBlockBuffer?
        var payload = unit.data
        let length = payload.count

        let blockStatus = payload.withUnsafeMutableBytes { raw -> OSStatus in
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: raw.baseAddress,
                blockLength: length,
                blockAllocator: kCFAllocatorNull, // we copy below; do not free ours
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: length,
                flags: 0,
                blockBufferOut: &blockBuffer
            )
        }
        guard blockStatus == kCMBlockBufferNoErr, let blockBuffer else {
            throw BuildError.blockBufferFailed(blockStatus)
        }

        // The block above points at `payload`'s storage, which dies with this
        // scope, so take an owned copy before handing it to the decoder.
        var ownedBuffer: CMBlockBuffer?
        let copyStatus = CMBlockBufferCreateContiguous(
            allocator: kCFAllocatorDefault,
            sourceBuffer: blockBuffer,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: length,
            flags: kCMBlockBufferAlwaysCopyDataFlag,
            blockBufferOut: &ownedBuffer
        )
        guard copyStatus == kCMBlockBufferNoErr, let ownedBuffer else {
            throw BuildError.blockBufferFailed(copyStatus)
        }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = length
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(unit.timestamp), timescale: clockRate),
            decodeTimeStamp: .invalid
        )
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: ownedBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else {
            throw BuildError.sampleBufferFailed(sampleStatus)
        }

        // Display immediately: this is live surveillance, so a frame that
        // arrives late is worth less than one shown now.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            if !unit.isKeyframe {
                CFDictionarySetValue(dict,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
        }
        return sampleBuffer
    }
}
