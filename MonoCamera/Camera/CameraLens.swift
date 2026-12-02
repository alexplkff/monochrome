import Foundation

enum CameraLens: String, Codable, CaseIterable, Sendable {
    case ultraWide
    case wide
    case telephoto

    var name: String {
        switch self {
        case .ultraWide: "Сверхширокая"
        case .wide: "Основная"
        case .telephoto: "Телефото"
        }
    }

    static func zoomFactors(for constituents: [Self?], switchOverFactors: [Double]) -> [Self: Double] {
        guard switchOverFactors.count == constituents.count - 1,
              let wideIndex = constituents.firstIndex(of: .wide) else { return [:] }

        // AVFoundation pairs each switch-over factor with the next constituent.
        let nativeFactors = [1.0] + switchOverFactors
        guard nativeFactors.allSatisfy(\.isFinite),
              zip(nativeFactors, nativeFactors.dropFirst()).allSatisfy({ $0.0 < $0.1 }) else { return [:] }

        let wideFactor = nativeFactors[wideIndex]
        var relativeFactors: [Self: Double] = [:]
        for (lens, factor) in zip(constituents, nativeFactors) {
            if let lens { relativeFactors[lens] = factor / wideFactor }
        }
        return relativeFactors
    }
}

struct CameraLensOption: Identifiable, Sendable {
    let lens: CameraLens
    let zoomFactor: Double?

    static let wide = Self(lens: .wide, zoomFactor: 1)

    var id: CameraLens { lens }

    var zoomLabel: String? {
        zoomFactor.map { "\($0.formatted(.number.precision(.fractionLength(0...1))))×" }
    }

    var buttonLabel: String {
        if let zoomLabel { return zoomLabel }
        switch lens {
        case .ultraWide: return "Ультра"
        case .wide: return "Основная"
        case .telephoto: return "Теле"
        }
    }

    var menuLabel: String {
        zoomLabel.map { "\($0) \(lens.name)" } ?? lens.name
    }
}
