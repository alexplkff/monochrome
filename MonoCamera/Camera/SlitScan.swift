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

enum SlitScanSpeed: Double, CaseIterable, Identifiable, Codable, Sendable {
    case half = 0.5, normal = 1, double = 2, quadruple = 4, eight = 8

    var id: Self { self }
    var title: String { self == .half ? "0,5×" : "\(Int(rawValue))×" }

    func stepped(faster: Bool) -> Self {
        let values = Self.allCases
        guard let index = values.firstIndex(of: self) else { return self }
        let next = index + (faster ? 1 : -1)
        return values.indices.contains(next) ? values[next] : self
    }

    private static let key = "camera.slitScanSpeed"

    static func remembered(in defaults: UserDefaults) -> Self {
        Self(rawValue: defaults.double(forKey: key)) ?? .normal
    }

    func remember(in defaults: UserDefaults) { defaults.set(rawValue, forKey: Self.key) }
}

// Store each time sample once, even at 8×. Speed changes only affect future strips.
// The preview and the JPEG use the same mapping from output pixels to stored strips.
struct SlitScanLayout: Codable, Sendable {
    private struct Run: Codable, Sendable {
        let start: Int
        let speed: SlitScanSpeed
    }

    private var runs: [Run] = []

    mutating func begin(_ speed: SlitScanSpeed, at column: Int) {
        guard runs.last?.speed != speed else { return }
        runs.append(Run(start: column, speed: speed))
    }

    mutating func keepPrefix(_ count: Int) {
        runs.removeAll { $0.start >= count }
    }

    func isValid(for count: Int) -> Bool {
        guard runs.first?.start == 0, runs.count <= count else { return false }
        var previous = -1
        for run in runs {
            guard run.start > previous, run.start < count else { return false }
            previous = run.start
        }
        return true
    }

    private func requestedWidth(_ count: Int) -> Int {
        var total = 0.0
        var end = count
        for run in runs.reversed() {
            total += Double(end - run.start) * run.speed.rawValue
            end = run.start
        }
        return Int(total.rounded(.up))
    }

    func width(for count: Int) -> Int {
        min(requestedWidth(count), SlitScanConfiguration.maximumJPEGWidth)
    }

    func sourceColumns(for count: Int, samples: Int) -> [Int]? {
        let requested = requestedWidth(count)
        let width = min(requested, SlitScanConfiguration.maximumJPEGWidth)
        if runs.count == 1, runs[0].speed == .normal, requested == width { return nil }

        var index = 0
        var origin = 0.0
        return (0..<samples).map { x in
            let pixel = x * width / samples
            // Only an actual overflow compresses the entire pass. Include both ends.
            if requested > width, pixel == width - 1 { return count - 1 }
            let position = requested > width
                ? Double(pixel) * Double(requested - 1) / Double(width - 1) : Double(pixel)
            while index + 1 < runs.count {
                let end = origin + Double(runs[index + 1].start - runs[index].start) * runs[index].speed.rawValue
                guard position >= end else { break }
                origin = end
                index += 1
            }
            let run = runs[index]
            return min(count - 1, run.start + Int((position - origin) / run.speed.rawValue))
        }
    }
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
    let sourceColumns: [Int]?

    init(bytes: Data, stride: Int, sourceColumns: [Int]?) {
        self.bytes = bytes
        self.stride = stride
        self.sourceColumns = sourceColumns
    }

    override func provideImageData(_ data: UnsafeMutableRawPointer, bytesPerRow: Int,
                                   origin x: Int, _ y: Int, size width: Int, _ height: Int, userInfo: Any?) {
        bytes.withUnsafeBytes { source in
            guard let base = source.baseAddress, x >= 0, y >= 0, x + width <= stride / 4,
                  y + height <= (sourceColumns?.count ?? bytes.count / stride) else { return }
            for row in 0..<height {
                let column = sourceColumns?[y + row] ?? (y + row)
                let input = base.advanced(by: column * stride + x * 4)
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
    let layout: SlitScanLayout?
    fileprivate(set) var backingFile: SlitScanFile?

    // A temporary path is never part of a legacy, embedded draft.
    private enum CodingKeys: CodingKey { case height, columns, colorProfile, rollingOrientation, layout }

    init(height: Int, columns: Data, colorProfile: Data? = nil,
         rollingOrientation: RollingShutterOrientation? = nil, layout: SlitScanLayout? = nil) {
        self.height = height
        self.columns = columns
        self.colorProfile = colorProfile
        self.rollingOrientation = rollingOrientation
        self.layout = layout
    }

    var storedCount: Int { columns.count / (height * 4) }
    var width: Int { layout?.width(for: storedCount) ?? storedCount }

    func image(maxDimension: Int? = nil) -> CIImage {
        let colorSpace = colorProfile.flatMap { CGColorSpace(iccData: $0 as CFData) }
            ?? CGColorSpace(name: CGColorSpace.sRGB)
        if let maxDimension, max(width, height) > maxDimension {
            return thumbnail(maxDimension: maxDimension, prefix: Data(), colorSpace: colorSpace)
        }
        // Each captured strip is already a contiguous bitmap row. Let Core Image transpose
        // the fixed scan lazily instead of allocating another full-size BGRA raster.
        let provider = SlitPixelProvider(bytes: columns, stride: height * 4,
                                         sourceColumns: layout?.sourceColumns(for: storedCount, samples: width))
        let bitmap = CIImage(imageProvider: provider, size: height, width, format: .BGRA8,
                             colorSpace: colorSpace, options: [.providerTileSize: 512])
        if let rollingOrientation { return bitmap.oriented(rollingOrientation.imageOrientation) }
        return bitmap.oriented(.leftMirrored)
    }

    fileprivate func thumbnail(maxDimension: Int, prefix: Data, colorSpace: CGColorSpace?) -> CIImage {
        let stored = storedCount + prefix.count / (height * 4)
        let count = layout?.width(for: stored) ?? stored
        let rowMajor = rollingOrientation != nil
        let sourceWidth = rowMajor ? height : count
        let sourceHeight = rowMajor ? count : height
        let scale = min(1, Double(maxDimension) / Double(max(count, height)))
        let outputWidth = max(1, Int(Double(sourceWidth) * scale))
        let outputHeight = max(1, Int(Double(sourceHeight) * scale))
        let indices = layout?.sourceColumns(for: stored, samples: outputWidth)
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
                            let inputX = indices?[x] ?? (x * sourceWidth / outputWidth)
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

    func append(_ bytes: Data, write: (FileHandle, Data) throws -> Void) throws {
        try write(handle, bytes)
        let mapped = try Data(contentsOf: file.url, options: .alwaysMapped)
        guard mapped.count == pixels.count + bytes.count else { throw CameraError.slitDraftSaveFailed }
        pixels = mapped
    }

    func seal(rollback: Bool) throws -> SlitScanFile {
        // A failed write can leave an incomplete column after the last good mapping.
        if rollback { try handle.truncate(atOffset: UInt64(pixels.count)) }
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
    private(set) var storageFailed = false
    private let write: (FileHandle, Data) throws -> Void
    private static let chunkBytes = 4 * 1024 * 1024
    private var columnCount = 0
    private let maximumColumns: Int
    private var layout = SlitScanLayout()
    private var speed: SlitScanSpeed

    init(pixelsPerSecond: Int = SlitScanConfiguration.pixelsPerSecond, speed: SlitScanSpeed = .normal,
         maximumDuration: TimeInterval = SlitScanConfiguration.maximumDuration,
         interruptionThreshold: TimeInterval = SlitScanConfiguration.interruptionThreshold,
         write: @escaping (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }) {
        self.write = write
        self.speed = speed
        self.pixelsPerSecond = Double(pixelsPerSecond)
        self.maximumColumns = max(1, Int((maximumDuration * Double(pixelsPerSecond)).rounded(.up)))
        self.maximumDuration = maximumDuration
        self.interruptionThreshold = interruptionThreshold
    }

    mutating func setSpeed(_ speed: SlitScanSpeed) { self.speed = speed }

    func preview(maxDimension: Int) -> CIImage? {
        guard let lastColumn else { return nil }
        let tail = SlitScanImage(height: lastColumn.count / 4, columns: columns, colorProfile: colorProfile,
                                 layout: layout)
        guard let spool else { return tail.image(maxDimension: maxDimension) }
        let space = colorProfile.flatMap { CGColorSpace(iccData: $0 as CFData) } ?? CGColorSpace(name: CGColorSpace.sRGB)
        return tail.thumbnail(maxDimension: maxDimension, prefix: spool.pixels, colorSpace: space)
    }

    mutating func finish() -> SlitScanImage? {
        guard let lastColumn else { return nil }
        var file: SlitScanFile?
        if let spool {
            if !storageFailed {
                do { try spool.append(columns, write: write) }
                catch { storageFailed = true }
            }
            // Retain the mapped prefix or, if even the first write failed, the small RAM tail.
            // Never concatenate a potentially huge mapping with the tail on the heap.
            if !spool.pixels.isEmpty {
                columns = spool.pixels
                layout.keepPrefix(columns.count / lastColumn.count)
                file = try? spool.seal(rollback: storageFailed)
            }
            self.spool = nil
        }
        var image = SlitScanImage(height: lastColumn.count / 4, columns: columns, colorProfile: colorProfile,
                                  layout: layout)
        image.backingFile = file
        return image
    }

    private mutating func flushCompletedStrips() {
        guard columns.count >= Self.chunkBytes, let lastColumn else { return }
        do {
            if spool == nil { spool = try SlitScanSpool() }
            try spool?.append(columns.dropLast(lastColumn.count), write: write)
            columns = lastColumn
        } catch {
            storageFailed = true
        }
    }

    mutating func append(_ column: Data, at time: TimeInterval) -> AppendResult {
        guard time.isFinite, !column.isEmpty, column.count.isMultiple(of: 4) else { return .ignored }
        guard let firstTime, let lastTime, let lastColumn else {
            layout.begin(speed, at: 0)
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
        if storageFailed { return .interrupted }
        flushCompletedStrips()
        guard !storageFailed else { return .interrupted }
        let elapsed = time - firstTime
        let reachedDeadline = elapsed >= maximumDuration
        // Subtracting large capture timestamps can put an exact sample just below an integer.
        let nextColumn = reachedDeadline ? maximumColumns :
            min(maximumColumns - 1, Int(elapsed * pixelsPerSecond + 0.000_001))
        while columnCount < nextColumn {
            columns.append(lastColumn)
            columnCount += 1
        }
        if nextColumn >= maximumColumns { return .limit }
        self.lastTime = time
        self.lastColumn = column
        if columnCount == nextColumn {
            layout.begin(speed, at: nextColumn)
            columns.append(column)
            columnCount += 1
        } else {
            columns.replaceSubrange(columns.count - column.count..<columns.count, with: column)
        }
        return .accepted
    }
}
