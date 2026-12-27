// Small changes skip the video codec: the blocks that changed travel exactly as they are, squeezed with LZ4.
// The encoder needs about 8 ms for a frame whatever is in it; finding and packing a few blocks takes about 0.2.
// Payload: u32 sequence, LZ4 of [one byte per block, 1 = included][the pixels of those blocks].
import Compression
import CoreVideo
import Foundation

private func withPicture<Result>(_ image: CVPixelBuffer, _ flags: CVPixelBufferLockFlags,
                                 _ body: (inout Picture) -> Result) -> Result? {
    guard CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
          CVPixelBufferLockBaseAddress(image, flags) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(image, flags) }
    guard let luma = CVPixelBufferGetBaseAddressOfPlane(image, 0),
          let chroma = CVPixelBufferGetBaseAddressOfPlane(image, 1) else { return nil }
    let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
    guard width > 0, height > 0, width % 2 == 0, height % 2 == 0 else { return nil }
    var picture = Picture(luma: luma.assumingMemoryBound(to: UInt8.self),
                          chroma: chroma.assumingMemoryBound(to: UInt8.self),
                          lumaStride: CVPixelBufferGetBytesPerRowOfPlane(image, 0),
                          chromaStride: CVPixelBufferGetBytesPerRowOfPlane(image, 1),
                          width: width, height: height)
    return body(&picture)
}

/// Sender side: remembers the last picture sent and which of its blocks the other Mac holds exactly.
final class PatchMaker {
    private var sent: CVPixelBuffer?
    private var exact: [UInt8] = []
    private var changed: [UInt8] = []
    private var raw: [UInt8] = []
    private var packed: [UInt8] = []

    func reset() { sent = nil }

    /// The whole picture went out as video: close to the original, but exact nowhere.
    func sentAsVideo(_ image: CVPixelBuffer) {
        sent = image
        exact = [UInt8](repeating: 0, count: blocks_count(CVPixelBufferGetWidth(image), CVPixelBufferGetHeight(image)))
    }

    enum Outcome { case nothing, tooBig, patch(Data) }

    /// What changed since the last picture sent, unless it takes more than `limit` bytes.
    /// Nothing is remembered until `sentAsPatch`.
    func changes(in image: CVPixelBuffer, limit: Int) -> Outcome {
        guard let before = sent, CVPixelBufferGetWidth(before) == CVPixelBufferGetWidth(image),
              CVPixelBufferGetHeight(before) == CVPixelBufferGetHeight(image) else { return .tooBig }
        if changed.count != exact.count { changed = [UInt8](repeating: 0, count: exact.count) }
        let count = withPicture(before, .readOnly) { old in
            withPicture(image, .readOnly) { new in blocks_compare(&old, &new, &changed) }
        }
        guard let found = count, let blocks = found else { return .tooBig }
        if blocks == 0 { return .nothing }
        // Screens shrink to a fifth or so; far beyond that there is no point in trying.
        guard blocks * 1536 <= limit * 8, let patch = pack(image), patch.count <= limit else { return .tooBig }
        return .patch(patch)
    }

    /// The patch of the last `changes` is on its way.
    func sentAsPatch(_ image: CVPixelBuffer) {
        sent = image
        for i in 0..<exact.count where changed[i] == 1 { exact[i] = 1 }
    }

    /// The next blocks, up to `limit` bytes before squeezing, that the other Mac only has as video.
    func refinement(limit: Int) -> Data? {
        guard let image = sent else { return nil }
        changed = [UInt8](repeating: 0, count: exact.count)
        var left = limit / 1536
        for i in 0..<exact.count where exact[i] == 0 && left > 0 { (changed[i], left) = (1, left - 1) }
        guard left < limit / 1536, let patch = pack(image) else { return nil }
        sentAsPatch(image)
        return patch
    }

    private func pack(_ image: CVPixelBuffer) -> Data? {
        let done = withPicture(image, .readOnly) { picture -> Int in
            let head = changed.count
            let size = head + blocks_size(picture.width, picture.height, changed)
            if raw.count < size { raw = [UInt8](repeating: 0, count: size) }
            if packed.count < size + 4096 { packed = [UInt8](repeating: 0, count: size + 4096) }
            raw.replaceSubrange(0..<head, with: changed)
            raw.withUnsafeMutableBufferPointer { blocks_pack(&picture, changed, $0.baseAddress! + head) }
            return compression_encode_buffer(&packed, packed.count, raw, size, nil, COMPRESSION_LZ4)
        }
        guard let length = done, length > 0 else { return nil }
        return Data(packed[0..<length])
    }
}

/// Receiver side: applies a patch to a copy of the picture on screen, never to the decoder's own buffer,
/// which the next video frames are built on.
final class PatchPainter {
    private var pool: CVPixelBufferPool?
    private var size = (width: 0, height: 0)
    private var raw: [UInt8] = []

    func paint(_ patch: Data, over image: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
        let head = blocks_count(width, height)
        // One byte to spare, so that a patch that is too long does not look like one that just fits.
        let most = head + width * height * 3 / 2 + 1
        if raw.count != most { raw = [UInt8](repeating: 0, count: most) }
        let length = patch.withUnsafeBytes {
            $0.isEmpty ? 0 : compression_decode_buffer(&raw, most, $0.bindMemory(to: UInt8.self).baseAddress!, $0.count,
                                                       nil, COMPRESSION_LZ4)
        }
        guard length > head, length == head + blocks_size(width, height, raw), let copy = blank(width, height) else { return nil }
        let copied: Bool?? = withPicture(image, .readOnly) { from in
            withPicture(copy, []) { to in
                copyPlane(from.luma, from.lumaStride, to.luma, to.lumaStride, width, height)
                copyPlane(from.chroma, from.chromaStride, to.chroma, to.chromaStride, width, height / 2)
                raw.withUnsafeBufferPointer { blocks_unpack(&to, $0.baseAddress!, $0.baseAddress! + head) }
                return true
            }
        }
        guard copied == .some(.some(true)) else { return nil }
        CVBufferPropagateAttachments(image, copy)     // same colours as the video around it
        return copy
    }

    private func copyPlane(_ from: UnsafeMutablePointer<UInt8>, _ fromStride: Int,
                           _ to: UnsafeMutablePointer<UInt8>, _ toStride: Int, _ width: Int, _ rows: Int) {
        if fromStride == toStride { memcpy(to, from, fromStride * (rows - 1) + width); return }
        for row in 0..<rows { memcpy(to + row * toStride, from + row * fromStride, width) }
    }

    private func blank(_ width: Int, _ height: Int) -> CVPixelBuffer? {
        if pool == nil || size != (width, height) {
            let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                              kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                              kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
            pool = nil
            CVPixelBufferPoolCreate(nil, nil, attributes, &pool)
            size = (width, height)
        }
        var buffer: CVPixelBuffer?
        if let pool = pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) }
        return buffer
    }
}
