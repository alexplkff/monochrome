import CryptoKit
import Foundation

struct CubeLUTReference: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let dimension: Int
}

struct LUTAdjustment: Codable, Equatable, Sendable {
    let reference: CubeLUTReference
    var strength: Float
    var preservesColor: Bool

    init(reference: CubeLUTReference, strength: Float = 100, preservesColor: Bool = false) {
        self.reference = reference
        self.strength = strength
        self.preservesColor = preservesColor
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        reference = try container.decode(CubeLUTReference.self, forKey: .reference)
        strength = try container.decode(Float.self, forKey: .strength)
        preservesColor = try container.decodeIfPresent(Bool.self, forKey: .preservesColor) ?? false
    }

    var amount: Float { strength.isFinite ? min(100, max(0, strength)) / 100 : 1 }
}

enum CubeLUTError: LocalizedError {
    case invalidFile, unsupportedFormat, unavailable, exportFailed, librarySaveFailed

    var errorDescription: String? {
        switch self {
        case .invalidFile: "Файл .cube повреждён или слишком велик."
        case .unsupportedFormat: "Нужен 3D LUT в sRGB размером 2–65 с диапазоном 0…1."
        case .unavailable: "Таблица LUT недоступна. Импортируйте её повторно."
        case .exportFailed: "Не удалось экспортировать тон профиля в .cube."
        case .librarySaveFailed: "Не удалось сохранить изменения библиотеки LUT."
        }
    }
}

enum CubeLUT {
    static let dimensions = 2...65
    static let maximumFileSize = 24 * 1024 * 1024

    static func parse(_ file: Data) throws -> (dimension: Int, rgba: Data) {
        guard file.count <= maximumFileSize, let contents = String(data: file, encoding: .utf8) else {
            throw CubeLUTError.invalidFile
        }
        var dimension: Int?
        var values: [Float] = []
        var headers: Set<Substring> = []
        let maximumLines = 65 * 65 * 65 + 1_024
        let lines = contents.split(maxSplits: maximumLines, whereSeparator: \.isNewline)
        guard lines.count <= maximumLines else { throw CubeLUTError.invalidFile }
        for rawLine in lines {
            let line = rawLine.prefix { $0 != "#" }
            let tokens = line.split(maxSplits: 4, whereSeparator: \.isWhitespace)
            guard let first = tokens.first else { continue }
            switch first {
            case "TITLE":
                guard values.isEmpty, headers.insert(first).inserted else { throw CubeLUTError.invalidFile }
            case "LUT_3D_SIZE":
                guard dimension == nil, tokens.count == 2, let size = Int(tokens[1]), dimensions.contains(size) else {
                    throw CubeLUTError.unsupportedFormat
                }
                dimension = size
                values.reserveCapacity(size * size * size * 4)
            case "DOMAIN_MIN", "DOMAIN_MAX", "LUT_3D_INPUT_RANGE":
                let expected: [Float] = switch first {
                case "DOMAIN_MIN": [0, 0, 0]
                case "DOMAIN_MAX": [1, 1, 1]
                default: [0, 1]
                }
                guard values.isEmpty, headers.insert(first).inserted,
                      tokens.dropFirst().map({ Float($0) }) == expected.map(Optional.some) else {
                    throw CubeLUTError.unsupportedFormat
                }
            case "LUT_1D_SIZE", "LUT_1D_INPUT_RANGE":
                throw CubeLUTError.unsupportedFormat
            default:
                guard let dimension, values.count < dimension * dimension * dimension * 4,
                      tokens.count == 3, let red = Float(first), let green = Float(tokens[1]),
                      let blue = Float(tokens[2]) else { throw CubeLUTError.invalidFile }
                guard [red, green, blue].allSatisfy({ (0...1).contains($0) }) else {
                    throw CubeLUTError.unsupportedFormat
                }
                values.append(red == 0 ? 0 : red)
                values.append(green == 0 ? 0 : green)
                values.append(blue == 0 ? 0 : blue)
                values.append(1)
            }
        }
        guard let dimension, values.count == dimension * dimension * dimension * 4 else {
            throw CubeLUTError.invalidFile
        }
        return (dimension, values.withUnsafeBufferPointer { Data(buffer: $0) })
    }

    static func encode(dimension: Int, rgba: [Float]) throws -> Data {
        guard dimensions.contains(dimension), rgba.count == dimension * dimension * dimension * 4 else {
            throw CubeLUTError.exportFailed
        }
        var text = "# MonoCamera · SDR sRGB\nLUT_3D_SIZE \(dimension)\n"
        text.reserveCapacity(rgba.count * 8)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let red = rgba[i], green = rgba[i + 1], blue = rgba[i + 2]
            guard red.isFinite, green.isFinite, blue.isFinite, rgba[i + 3].isFinite, rgba[i + 3] > 0 else {
                throw CubeLUTError.exportFailed
            }
            text += "\(min(1, max(0, red))) \(min(1, max(0, green))) \(min(1, max(0, blue)))\n"
        }
        return Data(text.utf8)
    }
}

struct CubeLUTStore: Sendable {
    let directory: URL

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MonoCamera/luts", isDirectory: true)) {
        self.directory = directory
    }

    func importFile(_ url: URL) throws -> CubeLUTReference {
        guard url.pathExtension.lowercased() == "cube" else { throw CubeLUTError.invalidFile }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let file = try handle.read(upToCount: CubeLUT.maximumFileSize + 1) ?? Data()
        return try store(file, name: url.deletingPathExtension().lastPathComponent)
    }

    func store(_ file: Data, name: String) throws -> CubeLUTReference {
        let (dimension, rgba) = try CubeLUT.parse(file)
        let id = SHA256.hash(data: rgba).map { String(format: "%02x", $0) }.joined()
        let reference = CubeLUTReference(id: id, name: name, dimension: dimension)
        if (try? load(reference)) == rgba { return reference }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Content-addressed files remain available to queued shots and double-exposure retries.
        try rgba.write(to: url(for: reference), options: .atomic)
        return reference
    }

    func load(_ reference: CubeLUTReference) throws -> Data {
        guard CubeLUT.dimensions.contains(reference.dimension), reference.id.utf8.count == 64,
              reference.id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let data = try? Data(contentsOf: url(for: reference), options: .mappedIfSafe),
              data.count == reference.dimension * reference.dimension * reference.dimension * 4 * MemoryLayout<Float>.size
        else { throw CubeLUTError.unavailable }
        return data
    }

    private func url(for reference: CubeLUTReference) -> URL {
        directory.appendingPathComponent(reference.id).appendingPathExtension("rgba")
    }
}
