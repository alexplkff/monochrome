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

enum RollingShutterSpeed {
    static let range: ClosedRange<Double> = 0.25...4
    static let normal: Double = 1
    static let adjustmentStep: Double = 0.05
    // Keep the speed saved by the earlier Wave Shutter mode.
    private static let preferenceKey = "camera.waveShutterSpeed"

    static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return normal }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    static func remembered(in defaults: UserDefaults) -> Double {
        let saved = defaults.object(forKey: preferenceKey) as? NSNumber
        return clamped(saved?.doubleValue ?? normal)
    }

    static func remember(_ speed: Double, in defaults: UserDefaults) {
        defaults.set(speed, forKey: preferenceKey)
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
    private struct SpeedChange {
        let time: TimeInterval
        let speed: Double
    }

    let duration: TimeInterval
    let orientation: RollingShutterOrientation
    var colorProfile: Data?
    private(set) var firstTime: TimeInterval?
    private(set) var lastTime: TimeInterval?
    private var previousFrame: CVPixelBuffer?
    private var rows = Data()
    private var capturedRows = 0
    private var speed: Double
    private var speedAnchor: TimeInterval?
    // Distance measured in seconds at 1×, so `duration` is the length of one full pass.
    private var distanceAtSpeedAnchor: TimeInterval = 0
    private var speedChanges: [SpeedChange] = []

    init(duration: TimeInterval, orientation: RollingShutterOrientation, speed: Double = RollingShutterSpeed.normal) {
        self.duration = RollingShutterTiming.duration(duration)
        self.orientation = orientation
        self.speed = RollingShutterSpeed.clamped(speed)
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
        if let lastTime, let previousFrame {
            guard time > lastTime else { return .ignored }
            guard time - lastTime < SlitScanConfiguration.interruptionThreshold,
                  width == CVPixelBufferGetWidth(previousFrame), height == CVPixelBufferGetHeight(previousFrame)
            else { return .interrupted }

            let distance = min(duration, advanceSweep(to: time))
            let frontier = distance / duration * Double(totalRows)
            let endRow = max(1, Int(frontier.rounded(.up)))
            // The previous real frame supplies the corresponding rows up to this timestamp.
            guard appendRows(capturedRows..<endRow, from: previousFrame) else { return .interrupted }
            capturedRows = endRow
            self.lastTime = time
            self.previousFrame = buffer
            return distance == duration ? .limit : .accepted
        }

        rows.reserveCapacity(width * height * 4)
        guard appendRows(0..<1, from: buffer) else { return .ignored }
        capturedRows = 1
        firstTime = time
        lastTime = time
        speedAnchor = time
        previousFrame = buffer
        return .accepted
    }

    mutating func setSpeed(_ value: Double, at time: TimeInterval) {
        let frameTime = lastTime ?? -.infinity
        let effectiveTime = max(time.isFinite ? time : frameTime, frameTime, speedChanges.last?.time ?? frameTime)
        let change = SpeedChange(time: effectiveTime, speed: RollingShutterSpeed.clamped(value))
        if speedChanges.last?.time == effectiveTime {
            speedChanges[speedChanges.count - 1] = change
        } else {
            speedChanges.append(change)
        }
    }

    private mutating func advanceSweep(to time: TimeInterval) -> TimeInterval {
        var anchor = speedAnchor ?? time
        // A UI change can arrive ahead of the next video timestamp. Finish each speed segment
        // at its own timestamp and hold future changes until the video catches up.
        let applied = speedChanges.prefix { $0.time <= time }
        for change in applied {
            let changeTime = max(anchor, change.time)
            distanceAtSpeedAnchor += (changeTime - anchor) * speed
            speed = change.speed
            anchor = changeTime
        }
        speedAnchor = anchor
        speedChanges.removeFirst(applied.count)
        return distanceAtSpeedAnchor + (time - anchor) * speed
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
