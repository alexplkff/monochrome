import CoreVideo
import Foundation
import ImageIO

enum RollingShutterTiming {
    static let range: ClosedRange<TimeInterval> = 0.5...120
    static let initial: TimeInterval = 5

    static func duration(_ value: TimeInterval) -> TimeInterval {
        guard value.isFinite else { return initial }
        return min(range.upperBound, max(range.lowerBound, value))
    }
}

enum RollingShutterOrientation: Int, Codable, Sendable {
    case shutterRight = 0, portrait = 90, shutterLeft = 180, portraitUpsideDown = 270

    // The video feed is already aligned to the fixed portrait viewfinder.
    var imageOrientation: CGImagePropertyOrientation {
        switch self {
        case .shutterRight: .left
        case .portrait: .up
        case .shutterLeft: .right
        case .portraitUpsideDown: .down
        }
    }
}

struct RollingShutterAccumulator {
    let duration: TimeInterval
    let orientation: RollingShutterOrientation
    var colorProfile: Data?
    private(set) var firstTime: TimeInterval?
    private(set) var lastTime: TimeInterval?
    private var previousFrame: CVPixelBuffer?
    private var rows = Data()
    private var capturedRows = 0

    init(duration: TimeInterval, orientation: RollingShutterOrientation) {
        self.duration = RollingShutterTiming.duration(duration)
        self.orientation = orientation
    }

    var image: SlitScanImage? {
        guard let previousFrame else { return nil }
        let stripLength = min(CVPixelBufferGetWidth(previousFrame), CVPixelBufferGetHeight(previousFrame))
        return SlitScanImage(height: stripLength, columns: rows, colorProfile: colorProfile,
                             rollingOrientation: orientation)
    }

    var progress: Double {
        guard let previousFrame else { return 0 }
        let totalRows = max(CVPixelBufferGetWidth(previousFrame), CVPixelBufferGetHeight(previousFrame))
        return Double(capturedRows) / Double(totalRows)
    }

    mutating func append(_ buffer: CVPixelBuffer, at time: TimeInterval) -> SlitScanAccumulator.AppendResult {
        guard time.isFinite, CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else {
            return .ignored
        }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let totalRows = max(width, height)
        if let firstTime, let lastTime, let previousFrame {
            guard time > lastTime else { return .ignored }
            guard time - lastTime < SlitScanConfiguration.interruptionThreshold,
                  width == CVPixelBufferGetWidth(previousFrame), height == CVPixelBufferGetHeight(previousFrame)
            else { return .interrupted }

            let elapsed = min(duration, time - firstTime)
            let frontier = elapsed / duration * Double(totalRows)
            let endRow = max(1, Int(frontier.rounded(.up)))
            // The previous real frame supplies the corresponding rows up to this timestamp.
            guard appendRows(capturedRows..<endRow, from: previousFrame) else { return .interrupted }
            capturedRows = endRow
            self.lastTime = time
            self.previousFrame = buffer
            return elapsed == duration ? .limit : .accepted
        }

        rows.reserveCapacity(width * height * 4)
        guard appendRows(0..<1, from: buffer) else { return .ignored }
        capturedRows = 1
        firstTime = time
        lastTime = time
        previousFrame = buffer
        return .accepted
    }

    private mutating func appendRows(_ range: Range<Int>, from buffer: CVPixelBuffer) -> Bool {
        guard !range.isEmpty else { return true }
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        if width <= height {
            let source = base.assumingMemoryBound(to: UInt8.self)
            let rowBytes = width * 4
            if stride == rowBytes {
                rows.append(source + range.lowerBound * stride, count: range.count * rowBytes)
            } else {
                for y in range { rows.append(source + y * stride, count: rowBytes) }
            }
        } else {
            // Apply the same clockwise rotation as the live preview's landscape fallback.
            var strips = Data(count: range.count * height * 4)
            strips.withUnsafeMutableBytes { destination in
                let pixels = destination.bindMemory(to: UInt32.self)
                for (row, y) in range.enumerated() {
                    for x in 0..<height {
                        let offset = (height - 1 - x) * stride + y * 4
                        pixels[row * height + x] = base.load(fromByteOffset: offset, as: UInt32.self)
                    }
                }
            }
            rows.append(strips)
        }
        return true
    }
}
