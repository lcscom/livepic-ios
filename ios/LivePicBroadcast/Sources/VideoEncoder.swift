// 영상 인코더 — 안드로이드 `MediaCodec`(H.264) 자리를 VideoToolbox가 맡는다
//  · 화면 프레임(CVPixelBuffer)을 차량이 요청한 크기에 맞춰 줄이고 H.264로 압축
//  · 출력은 Annex-B(NAL 앞 00 00 00 01)로 바꿔 보낸다 — 차량 웹(`car.js`)의 WebCodecs가 description 없이 푸는 형식
//  · 키프레임 앞에는 SPS/PPS를 붙여, 차량이 어느 키프레임에서든 디코드를 시작할 수 있게 한다
//  · 차량에 WebCodecs가 없으면 JPEG 모드(프레임 독립)로 대신 보낸다
import Foundation
import VideoToolbox
import CoreImage
import CoreVideo
import CoreMedia
import ImageIO
import UniformTypeIdentifiers
import os

protocol FrameEncoder: AnyObject {
    /// (압축 데이터, 키프레임 여부)
    var onOutput: ((Data, Bool) -> Void)? { get set }
    func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime)
    func requestKeyframe()
    func setBitrate(_ bps: Int)
    func stop()
}

// ───────── H.264 (VideoToolbox) ─────────
final class H264Encoder: FrameEncoder {
    var onOutput: ((Data, Bool) -> Void)?

    private var session: VTCompressionSession?
    private var width = 0
    private var height = 0
    private var fps = 30
    private var bitrate = 4_000_000
    private var forceKey = true
    private var transfer: VTPixelTransferSession?
    private var scaledPool: CVPixelBufferPool?
    private var scaledW = 0
    private var scaledH = 0
    private var paramSets = Data()

    func start(width: Int, height: Int, fps: Int, bitrate: Int) -> Bool {
        stop()
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrate = bitrate
        self.forceKey = true
        self.paramSets = Data()
        self.scaledW = 0
        self.scaledH = 0

        let spec: [String: Any] = [
            // kVTVideoEncoderSpecification_* 상수는 iOS 17.4 SDK부터 노출되지만 문자열 값은 그 전에도 유효하다
            "EnableHardwareAcceleratedVideoEncoder": true,
            "RequireHardwareAcceleratedVideoEncoder": false,
        ]
        let sourceAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ]
        var out: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width), height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: (spec as NSDictionary) as CFDictionary,
            imageBufferAttributes: (sourceAttrs as NSDictionary) as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: { refcon, _, status, flags, sample in
                guard let refcon else { return }
                let encoder = Unmanaged<H264Encoder>.fromOpaque(refcon).takeUnretainedValue()
                encoder.didEncode(status: status, flags: flags, sample: sample)
            },
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &out)
        guard status == noErr, let session = out else { return false }

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: (fps * 10) as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits,
                             value: ([bitrate * 2 / 8, 1] as NSArray) as CFArray)
        VTCompressionSessionPrepareToEncodeFrames(session)
        self.session = session
        return true
    }

    func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime) {
        guard let session else { return }
        guard let frame = fit(pixelBuffer) else { return }
        var props: CFDictionary?
        if forceKey {
            props = ([kVTEncodeFrameOptionKey_ForceKeyFrame: true] as NSDictionary) as CFDictionary
            forceKey = false
        }
        VTCompressionSessionEncodeFrame(session, imageBuffer: frame, presentationTimeStamp: pts,
                                        duration: .invalid, frameProperties: props,
                                        sourceFrameRefcon: nil, infoFlagsOut: nil)
    }

    func requestKeyframe() { forceKey = true }

    func setBitrate(_ bps: Int) {
        guard let session, bps > 0 else { return }
        bitrate = bps
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bps as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits,
                             value: ([bps * 2 / 8, 1] as NSArray) as CFArray)
    }

    func stop() {
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
        session = nil
        transfer = nil
        scaledPool = nil
    }

    // ───────── 크기 맞추기 (VTPixelTransferSession = GPU 경로) ─────────
    private func fit(_ src: CVPixelBuffer) -> CVPixelBuffer? {
        let sw = CVPixelBufferGetWidth(src), sh = CVPixelBufferGetHeight(src)
        if sw == width && sh == height { return src }
        if transfer == nil {
            var t: VTPixelTransferSession?
            guard VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &t) == noErr else { return nil }
            transfer = t
        }
        if scaledPool == nil || scaledW != width || scaledH != height {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, (attrs as NSDictionary) as CFDictionary, &pool)
            scaledPool = pool
            scaledW = width
            scaledH = height
        }
        var dst: CVPixelBuffer?
        guard let pool = scaledPool, CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &dst) == kCVReturnSuccess,
              let out = dst, let transfer else { return nil }
        guard VTPixelTransferSessionTransferImage(transfer, from: src, to: out) == noErr else { return nil }
        return out
    }

    // ───────── 출력 → Annex-B ─────────
    private func didEncode(status: OSStatus, flags: VTEncodeInfoFlags, sample: CMSampleBuffer?) {
        guard status == noErr, let sample, !flags.contains(.frameDropped) else { return }
        let key = !notSync(sample)
        if key, let fd = CMSampleBufferGetFormatDescription(sample) { paramSets = Self.parameterSets(fd) }
        guard let data = Self.annexB(sample) else { return }
        var payload = Data()
        if key { payload.append(paramSets) }   // 키프레임 앞에 SPS/PPS (안드로이드 `cfg + data`와 같은 역할)
        payload.append(data)
        onOutput?(payload, key)
    }

    private func notSync(_ sample: CMSampleBuffer) -> Bool {
        guard let attach = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
              let first = attach.first else { return true }   // 첨부가 없으면 키프레임으로 본다
        if let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool { return notSync }
        return false
    }

    private static func parameterSets(_ fd: CMFormatDescription) -> Data {
        var count = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: 0,
              parameterSetPointerOut: nil, parameterSetSizeOut: nil,
              parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil) == noErr else { return Data() }
        var out = Data()
        for i in 0..<count {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: i,
                  parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                  parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
                  let p = ptr, size > 0 else { continue }
            out.append(contentsOf: [0, 0, 0, 1])
            out.append(p, count: size)
        }
        return out
    }

    /// AVCC(4바이트 길이) → Annex-B(00 00 00 01)
    private static func annexB(_ sample: CMSampleBuffer) -> Data? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        var length = 0
        var ptr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
              totalLengthOut: &length, dataPointerOut: &ptr) == noErr, let p = ptr, length > 4 else { return nil }
        var out = Data(capacity: length + 16)
        var offset = 0
        while offset + 4 <= length {
            let b0 = UInt32(UInt8(bitPattern: p[offset]))
            let b1 = UInt32(UInt8(bitPattern: p[offset + 1]))
            let b2 = UInt32(UInt8(bitPattern: p[offset + 2]))
            let b3 = UInt32(UInt8(bitPattern: p[offset + 3]))
            let n = Int((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
            offset += 4
            if n <= 0 || offset + n > length { break }
            out.append(contentsOf: [0, 0, 0, 1])
            out.append(Data(bytes: p + offset, count: n))
            offset += n
        }
        return out.isEmpty ? nil : out
    }
}

// ───────── JPEG (WebCodecs가 없는 차량용 대체) ─────────
final class JpegEncoder: FrameEncoder {
    var onOutput: ((Data, Bool) -> Void)?

    private var quality: CGFloat = 0.6
    private var targetW = 0
    private var targetH = 0
    private var context: CIContext?

    func start(width: Int, height: Int, fps: Int, quality: CGFloat) {
        targetW = width
        targetH = height
        self.quality = quality
        if context == nil { context = CIContext(options: [.useSoftwareRenderer: false]) }
    }

    func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime) {
        guard let context else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let scale = min(1, CGFloat(targetW) / max(image.extent.width, image.extent.height))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, cg, ([kCGImageDestinationLossyCompressionQuality: quality] as NSDictionary) as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return }
        onOutput?(data as Data, true)   // JPEG는 프레임 독립 → 항상 키프레임으로 표시
    }

    func requestKeyframe() {}
    func setBitrate(_ bps: Int) {}
    func stop() { context = nil }
}
