import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Observation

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

// The scan line, timer and thumbnail are read by separate views at different rates.
@available(macOS 14.0, *)
@MainActor
@Observable
final class SlitScanDisplay {
    private(set) var progress = 0.0
    private(set) var elapsedSeconds = 0
    private(set) var preview: CGImage?

    func reset() {
        progress = 0
        elapsedSeconds = 0
        preview = nil
    }

    func updateProgress(_ value: Double, elapsed: TimeInterval) {
        progress = value
        updateTime(elapsed)
    }

    func updatePreview(_ image: CGImage?, elapsed: TimeInterval? = nil) {
        preview = image
        // Rolling previews arrive asynchronously, sometimes behind the progress callback.
        if let elapsed { updateTime(elapsed) }
    }

    private func updateTime(_ elapsed: TimeInterval) {
        let seconds = Int(elapsed)
        if seconds > elapsedSeconds { elapsedSeconds = seconds }
    }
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

// Core Image requests only the strips needed for the tile it is rendering.
// The provider owns the read-only mapping even after the draft file is removed.
private final class SlitPixelProvider: NSObject {
    let bytes: Data
    let stride: Int

    init(bytes: Data, stride: Int) {
        self.bytes = bytes
        self.stride = stride
    }

    override func provideImageData(_ data: UnsafeMutableRawPointer, bytesPerRow: Int,
                                   origin x: Int, _ y: Int, size width: Int, _ height: Int, userInfo: Any?) {
        bytes.withUnsafeBytes { source in
            guard let base = source.baseAddress, x >= 0, y >= 0, x + width <= stride / 4,
                  y + height <= bytes.count / stride else { return }
            for row in 0..<height {
                let input = base.advanced(by: (y + row) * stride + x * 4)
                data.advanced(by: row * bytesPerRow).copyMemory(from: input, byteCount: width * 4)
            }
        }
    }
}

// Keep the temporary name alive until the store publishes its own link. Only the
// temporary name belongs to this object, even if the draft outlives the recording.
final class SlitScanFile: Sendable {
    let url: URL

    fileprivate init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: url, options: .withoutOverwriting)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

struct SlitScanImage: Codable, Sendable {
    let height: Int
    // Contiguous BGRA strips. In Rolling Shutter these are rows of the portrait viewfinder.
    let columns: Data
    let colorProfile: Data?
    let rollingOrientation: RollingShutterOrientation?
    fileprivate(set) var backingFile: SlitScanFile?

    // A temporary path is never part of a legacy, embedded draft.
    private enum CodingKeys: CodingKey { case height, columns, colorProfile, rollingOrientation }

    init(height: Int, columns: Data, colorProfile: Data? = nil,
         rollingOrientation: RollingShutterOrientation? = nil) {
        self.height = height
        self.columns = columns
        self.colorProfile = colorProfile
        self.rollingOrientation = rollingOrientation
    }

    var width: Int { columns.count / (height * 4) }

    func image(maxDimension: Int? = nil) -> CIImage {
        let colorSpace = colorProfile.flatMap { CGColorSpace(iccData: $0 as CFData) }
            ?? CGColorSpace(name: CGColorSpace.sRGB)
        if let maxDimension, max(width, height) > maxDimension {
            return thumbnail(maxDimension: maxDimension, prefix: Data(), colorSpace: colorSpace)
        }
        // Each captured strip is already a contiguous bitmap row. Let Core Image transpose
        // the fixed scan lazily instead of allocating another full-size BGRA raster.
        let provider = SlitPixelProvider(bytes: columns, stride: height * 4)
        let bitmap = CIImage(imageProvider: provider, size: height, width, format: .BGRA8,
                             colorSpace: colorSpace, options: [.providerTileSize: 512])
        if let rollingOrientation { return bitmap.oriented(rollingOrientation.imageOrientation) }
        return bitmap.oriented(.leftMirrored)
    }

    fileprivate func thumbnail(maxDimension: Int, prefix: Data, colorSpace: CGColorSpace?) -> CIImage {
        let count = width + prefix.count / (height * 4)
        let rowMajor = rollingOrientation != nil
        let sourceWidth = rowMajor ? height : count
        let sourceHeight = rowMajor ? count : height
        let scale = min(1, Double(maxDimension) / Double(max(count, height)))
        let outputWidth = max(1, Int(Double(sourceWidth) * scale))
        let outputHeight = max(1, Int(Double(sourceHeight) * scale))
        var pixels = Data(count: outputWidth * outputHeight * 4)
        pixels.withUnsafeMutableBytes { destination in
            prefix.withUnsafeBytes { mapped in
                columns.withUnsafeBytes { source in
                    let head = mapped.bindMemory(to: UInt32.self)
                    let tail = source.bindMemory(to: UInt32.self)
                    let to = destination.bindMemory(to: UInt32.self)
                    for y in 0..<outputHeight {
                        let inputY = y * sourceHeight / outputHeight
                        for x in 0..<outputWidth {
                            let inputX = x * sourceWidth / outputWidth
                            let i = rowMajor ? inputY * sourceWidth + inputX : inputX * sourceHeight + inputY
                            to[y * outputWidth + x] = i < head.count ? head[i] : tail[i - head.count]
                        }
                    }
                }
            }
        }
        let bitmap = CIImage(bitmapData: pixels, bytesPerRow: outputWidth * 4,
                             size: CGSize(width: outputWidth, height: outputHeight), format: .BGRA8,
                             colorSpace: colorSpace)
        return rollingOrientation.map { bitmap.oriented($0.imageOrientation) } ?? bitmap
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

// Only immutable strips are flushed. A failed write leaves the previous mapping valid.
private final class SlitScanSpool {
    private let file: SlitScanFile
    private let handle: FileHandle
    private(set) var pixels = Data()

    init() throws {
        let file = try SlitScanFile()
        handle = try FileHandle(forWritingTo: file.url)
        self.file = file
    }

    func append(_ bytes: Data) throws {
        try handle.write(contentsOf: bytes)
        let mapped = try Data(contentsOf: file.url, options: .alwaysMapped)
        guard mapped.count == pixels.count + bytes.count else { throw CameraError.slitDraftSaveFailed }
        pixels = mapped
    }

    func seal() throws -> SlitScanFile {
        try handle.close()
        return file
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
    private var spool: SlitScanSpool?
    private var canSpool = true
    private static let chunkBytes = 4 * 1024 * 1024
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

    func preview(maxDimension: Int) -> CIImage? {
        guard let lastColumn else { return nil }
        let tail = SlitScanImage(height: lastColumn.count / 4, columns: columns, colorProfile: colorProfile)
        guard let spool else { return tail.image(maxDimension: maxDimension) }
        let space = colorProfile.flatMap { CGColorSpace(iccData: $0 as CFData) } ?? CGColorSpace(name: CGColorSpace.sRGB)
        return tail.thumbnail(maxDimension: maxDimension, prefix: spool.pixels, colorSpace: space)
    }

    mutating func finish() -> SlitScanImage? {
        guard let lastColumn else { return nil }
        var file: SlitScanFile?
        if let spool {
            do {
                try spool.append(columns)
                columns = spool.pixels
                // A close failure still leaves the complete mapping available for a normal write.
                file = try? spool.seal()
            } catch {
                columns = spool.pixels + columns
            }
            self.spool = nil
        }
        var image = SlitScanImage(height: lastColumn.count / 4, columns: columns, colorProfile: colorProfile)
        image.backingFile = file
        return image
    }

    private mutating func flushCompletedStrips() {
        guard canSpool, columns.count >= Self.chunkBytes, let lastColumn else { return }
        do {
            if spool == nil { spool = try SlitScanSpool() }
            try spool?.append(columns.dropLast(lastColumn.count))
            columns = lastColumn
        } catch {
            // Continue in memory on low disk space. The UI can still offer a retry.
            if let spool { columns = spool.pixels + columns }
            spool = nil
            canSpool = false
        }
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
        flushCompletedStrips()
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
