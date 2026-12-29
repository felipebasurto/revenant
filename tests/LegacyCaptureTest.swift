// Exercise the old capture path's IOSurface lifetime even on Macs that only run ScreenCaptureKit.
import CoreVideo
import Foundation
import IOSurface

@main struct LegacyCaptureTest {
    static func main() {
        for format in [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_32BGRA] {
            var buffer: CVPixelBuffer?
            let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
            precondition(CVPixelBufferCreate(nil, 640, 480, format, attributes, &buffer) == kCVReturnSuccess)
            let surface = CVPixelBufferGetIOSurface(buffer!)!.takeUnretainedValue()
            let count = IOSurfaceGetUseCount(surface)
            autoreleasepool {
                let frame = LegacyCapture.image(from: surface)
                if format == kCVPixelFormatType_32BGRA {
                    precondition(frame == nil)
                } else {
                    precondition(CVPixelBufferGetWidth(frame!) == 640 && CVPixelBufferGetHeight(frame!) == 480)
                    precondition(CVPixelBufferGetPlaneCount(frame!) == 2)
                    precondition(CVPixelBufferGetIOSurface(frame!)!.takeUnretainedValue() === surface)
                    withExtendedLifetime(frame) { precondition(IOSurfaceGetUseCount(surface) > count) }
                }
            }
            withExtendedLifetime(buffer) { precondition(IOSurfaceGetUseCount(surface) == count) }
        }
        print("Legacy capture keeps 420v surfaces alive, releases them and rejects other formats")
    }
}
