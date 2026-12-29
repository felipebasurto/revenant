// Catalina through Monterey 12.2. Deliver the same two-plane video buffers as ScreenCaptureKit.
import CoreGraphics
import CoreVideo
import Foundation
import IOSurface

protocol DisplayCapture: AnyObject {
    func endCapture()
}

final class LegacyCapture: DisplayCapture {
    private var stream: CGDisplayStream?

    // The WindowServer must not recycle a surface while the encoder or the patch maker still holds it.
    private final class Lease {
        let surface: IOSurfaceRef
        init(_ surface: IOSurfaceRef) {
            self.surface = surface
            IOSurfaceIncrementUseCount(surface)
        }
        deinit { IOSurfaceDecrementUseCount(surface) }
    }

    static func image(from surface: IOSurfaceRef) -> CVPixelBuffer? {
        var buffer: Unmanaged<CVPixelBuffer>?
        guard CVPixelBufferCreateWithIOSurface(nil, surface, nil, &buffer) == kCVReturnSuccess,
              let image = buffer?.takeRetainedValue(),
              CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              CVPixelBufferGetPlaneCount(image) == 2 else { return nil }
        CVBufferSetAttachment(image, "RevenantSurface" as CFString, Lease(surface), .shouldNotPropagate)
        return image
    }

    // start, endCapture and the final release run on the sender queue. The callback runs on captureQueue.
    func start(display: CGDirectDisplayID, width: Int, height: Int, cursor: Bool, fps: Int32,
               sender: DispatchQueue, captureQueue: DispatchQueue, frame: @escaping (LegacyCapture, CVPixelBuffer) -> Void,
               stopped: @escaping (LegacyCapture) -> Void) -> Bool {
        let options: [CFString: Any] = [
            CGDisplayStream.showCursor: cursor,
            CGDisplayStream.queueDepth: 8,
            CGDisplayStream.yCbCrMatrix: CGDisplayStream.yCbCrMatrix_ITU_R_709_2,
            CGDisplayStream.minimumFrameTime: 1.0 / Double(fps)
        ]
        stream = CGDisplayStream(dispatchQueueDisplay: display, outputWidth: width, outputHeight: height,
                                 pixelFormat: Int32(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                                 properties: options as CFDictionary, queue: captureQueue) { [self] status, _, surface, _ in
            if status == .stopped {
                // CoreGraphics requires the stream to live until this callback, even after stop() returns.
                sender.async { self.stream = nil; stopped(self) }
            } else if status == .frameComplete, let surface {
                guard let image = Self.image(from: surface) else {
                    // Fail visibly instead of reporting a connection that never delivers a frame.
                    sender.async { self.endCapture() }
                    return
                }
                frame(self, image)
            }
        }
        guard stream?.start() == .success else { stream = nil; return false }
        return true
    }

    func endCapture() {
        if stream?.stop() != .success { stream = nil }
    }
}
