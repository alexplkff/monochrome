import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO

enum SlitScanConfiguration {
    // Initial values for calibration on iPhone.
    static let pixelsPerSecond = 60
    static let maximumDuration: TimeInterval = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "SlitScanMaximumDuration") as? NSNumber,
              value.doubleValue.isFinite, value.doubleValue > 0 else { return 20 }
        return value.doubleValue
    }()
    static let interruptionThreshold: TimeInterval = 0.6
    static let previewInterval: TimeInterval = 0.2
    // Leave headroom below JPEG's 16-bit image dimensions for encoder compatibility.
    static let maximumJPEGWidth = 65_500
}

enum SlitScanFrameRate: Int, CaseIterable, Identifiable, Sendable {
    case automatic = 0
    case fps5 = 5
    case fps10 = 10
    case fps15 = 15
    case fps24 = 24
    case fps30 = 30
    case fps60 = 60
    case fps120 = 120

    var id: Self { self }
    var title: String { self == .automatic ? "Авто" : "\(rawValue) кадр/с" }
    var pixelsPerSecond: Int { self == .automatic ? SlitScanConfiguration.pixelsPerSecond : rawValue }
}

enum SlitScanEnd: Equatable, Sendable {
    case stopped, interrupted
}

enum SlitScanPhase: Equatable {
    case idle, waiting, recording, finishing, saving

    var locksCamera: Bool { self != .idle }
    var acceptsShutter: Bool { self == .waiting || self == .recording }
    var allowsSpeedAdjustment: Bool { self == .idle || acceptsShutter }
}

enum CameraCaptureMode: String, CaseIterable, Identifiable {
    case photo, doubleExposure, slitScan, rollingShutter

    init?(persistedValue: String) {
        self.init(rawValue: persistedValue == "waveShutter" ? Self.rollingShutter.rawValue : persistedValue)
    }

    var id: Self { self }
    var usesSlitCapture: Bool { self == .slitScan || self == .rollingShutter }

    var title: String {
        switch self {
        case .photo: "Фото"
        case .doubleExposure: "Двойная экспозиция"
        case .slitScan: "Щелевая съёмка"
        case .rollingShutter: "Rolling Shutter"
        }
    }
}

struct SlitScanImage: Codable, Sendable {
    let height: Int
    // Contiguous BGRA strips. In Rolling Shutter these are rows of the portrait viewfinder.
    let columns: Data
    let colorProfile: Data?
    let rollingOrientation: RollingShutterOrientation?

    init(height: Int, columns: Data, colorProfile: Data? = nil,
         rollingOrientation: RollingShutterOrientation? = nil) {
        self.height = height
        self.columns = columns
        self.colorProfile = colorProfile
        self.rollingOrientation = rollingOrientation
    }

    var width: Int { columns.count / (height * 4) }

    func image(maxDimension: Int? = nil) -> CIImage {
        let scale = maxDimension.map { min(1, Double($0) / Double(max(width, height))) } ?? 1
        let rowMajor = rollingOrientation != nil
        let sourceWidth = rowMajor ? height : width
        let sourceHeight = rowMajor ? width : height
        let outputWidth = max(1, Int(Double(sourceWidth) * scale))
        let outputHeight = max(1, Int(Double(sourceHeight) * scale))
        let pixels = rowMajor && scale == 1 ? columns : rasterizedPixels(
            sourceWidth: sourceWidth, sourceHeight: sourceHeight, outputWidth: outputWidth,
            outputHeight: outputHeight, rowMajor: rowMajor)
        let colorSpace = colorProfile.flatMap { CGColorSpace(iccData: $0 as CFData) }
            ?? CGColorSpace(name: CGColorSpace.sRGB)
        let bitmap = CIImage(bitmapData: pixels, bytesPerRow: outputWidth * 4,
                             size: CGSize(width: outputWidth, height: outputHeight), format: .BGRA8,
                             colorSpace: colorSpace)
        return rollingOrientation.map { bitmap.oriented($0.imageOrientation) } ?? bitmap
    }

    private func rasterizedPixels(sourceWidth: Int, sourceHeight: Int, outputWidth: Int, outputHeight: Int,
                                  rowMajor: Bool) -> Data {
        var pixels = Data(count: outputWidth * outputHeight * 4)
        pixels.withUnsafeMutableBytes { destination in
            columns.withUnsafeBytes { source in
                let from = source.bindMemory(to: UInt32.self)
                let to = destination.bindMemory(to: UInt32.self)
                for y in 0..<outputHeight {
                    let inputY = y * sourceHeight / outputHeight
                    for x in 0..<outputWidth {
                        let inputX = x * sourceWidth / outputWidth
                        let index = rowMajor ? inputY * sourceWidth + inputX : inputX * sourceHeight + inputY
                        to[y * outputWidth + x] = from[index]
                    }
                }
            }
        }
        return pixels
    }

    static func centerColumn(of buffer: CVPixelBuffer) -> Data? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        // Match the preview's .right fallback for a landscape buffer.
        let portrait = width <= height
        let rows = portrait ? height : width
        var column = Data(count: rows * 4)
        column.withUnsafeMutableBytes { destination in
            let pixels = destination.bindMemory(to: UInt32.self)
            for row in 0..<rows {
                let x = portrait ? width / 2 : row
                let y = portrait ? row : (height - 1) / 2
                pixels[row] = base.load(fromByteOffset: y * stride + x * 4, as: UInt32.self)
            }
        }
        return column
    }
}

struct SlitScanAccumulator {
    enum AppendResult: Equatable {
        case accepted, ignored, limit, interrupted
    }

    let pixelsPerSecond: Double
    let maximumDuration: TimeInterval
    let interruptionThreshold: TimeInterval
    private(set) var firstTime: TimeInterval?
    private(set) var lastTime: TimeInterval?
    var colorProfile: Data?
    private var lastColumn: Data?
    private var columns = Data()
    private var columnCount = 0
    private let maximumColumns: Int

    init(pixelsPerSecond: Int = SlitScanConfiguration.pixelsPerSecond,
         maximumDuration: TimeInterval = SlitScanConfiguration.maximumDuration,
         interruptionThreshold: TimeInterval = SlitScanConfiguration.interruptionThreshold) {
        let maximumWidth = Double(SlitScanConfiguration.maximumJPEGWidth)
        self.pixelsPerSecond = min(Double(pixelsPerSecond), maximumWidth / maximumDuration)
        let requestedWidth = (maximumDuration * Double(pixelsPerSecond)).rounded(.up)
        self.maximumColumns = Int(min(maximumWidth, max(1, requestedWidth)))
        self.maximumDuration = maximumDuration
        self.interruptionThreshold = interruptionThreshold
    }

    var image: SlitScanImage? {
        guard let lastColumn else { return nil }
        return SlitScanImage(height: lastColumn.count / 4, columns: columns, colorProfile: colorProfile)
    }

    mutating func append(_ column: Data, at time: TimeInterval) -> AppendResult {
        guard time.isFinite, !column.isEmpty, column.count.isMultiple(of: 4) else { return .ignored }
        guard let firstTime, let lastTime, let lastColumn else {
            columns.append(column)
            self.firstTime = time
            self.lastTime = time
            self.lastColumn = column
            columnCount = 1
            return .accepted
        }
        guard time > lastTime else { return .ignored }
        guard column.count == lastColumn.count, time - lastTime < interruptionThreshold else {
            return .interrupted
        }
        let elapsed = time - firstTime
        let reachedDeadline = elapsed >= maximumDuration
        let nextColumn = reachedDeadline ? maximumColumns :
            Int(min(Double(maximumColumns), elapsed * pixelsPerSecond))
        while columnCount < nextColumn {
            columns.append(lastColumn)
            columnCount += 1
        }
        if nextColumn >= maximumColumns { return .limit }
        self.lastTime = time
        self.lastColumn = column
        if columnCount == nextColumn {
            columns.append(column)
            columnCount += 1
        } else {
            columns.replaceSubrange(columns.count - column.count..<columns.count, with: column)
        }
        return .accepted
    }
}
