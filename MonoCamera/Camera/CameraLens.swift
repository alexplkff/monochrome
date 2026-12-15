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

struct CameraLensSelection: Hashable, Sendable {
    let lens: CameraLens
    let deviceZoomFactor: Double

    static let wide = Self(lens: .wide)

    init(lens: CameraLens, deviceZoomFactor: Double = 1) {
        self.lens = lens
        self.deviceZoomFactor = deviceZoomFactor
    }
}

struct AutoMacroState {
    enum InputMode {
        case physical
        case mainOnly
        case automatic
    }

    private var enabled = false
    private var allowed = true
    private var requiresRAW = false
    private var skipsNextPhoto = false

    @discardableResult
    mutating func update(enabled: Bool, allowed: Bool, requiresRAW: Bool) -> Bool {
        guard enabled != self.enabled || allowed != self.allowed || requiresRAW != self.requiresRAW else {
            return false
        }
        self.enabled = enabled
        self.allowed = allowed
        self.requiresRAW = requiresRAW
        if !enabled { skipsNextPhoto = false }
        return true
    }

    func canUseMacro(at lens: CameraLensSelection, supportsRAW: Bool?) -> Bool {
        inputMode(at: lens, supportsRAW: supportsRAW) == .automatic
    }

    func inputMode(at lens: CameraLensSelection, supportsRAW: Bool?, usingVirtualCamera: Bool = false) -> InputMode {
        guard allowed, !skipsNextPhoto, lens == .wide else { return .physical }
        if enabled && (!requiresRAW || supportsRAW != false) { return .automatic }
        // Keep an existing virtual input on 1× to preserve exposure, but never open it just for this.
        return usingVirtualCamera && !requiresRAW ? .mainOnly : .physical
    }

    func hasRequiredFormat(supportsRAW: Bool?) -> Bool {
        !requiresRAW || supportsRAW == true
    }

    mutating func skipNextPhoto() {
        skipsNextPhoto = true
    }

    mutating func didFinishPhoto(captured: Bool) {
        if captured { skipsNextPhoto = false }
    }
}

struct CameraLensOption: Identifiable, Sendable {
    let id: CameraLensSelection
    let zoomFactor: Double?

    static let wide = Self(lens: .wide, zoomFactor: 1)

    init(lens: CameraLens, zoomFactor: Double?, deviceZoomFactor: Double = 1) {
        id = CameraLensSelection(lens: lens, deviceZoomFactor: deviceZoomFactor)
        self.zoomFactor = zoomFactor
    }

    // Consider all formats to rule a sensor out. Only the active photo format can prove a crop.
    func couldOfferCrop(factors: [Double], among physical: [Self]) -> Bool {
        Self.available(physical: physical, nativeZoomFactors: [id.lens: factors]).contains {
            $0.id.lens == id.lens && $0.id.deviceZoomFactor > 1
        }
    }

    static func available(physical: [Self], nativeZoomFactors: [CameraLens: [Double]]) -> [Self] {
        var options = physical
        for target in [2.0, 8.0] {
            let matchingPhysical = physical.first { option in
                guard let base = option.zoomFactor else { return false }
                return matches(base, target: target)
            }
            if let matchingPhysical, let index = options.firstIndex(where: { $0.id == matchingPhysical.id }) {
                options[index] = Self(lens: matchingPhysical.id.lens, zoomFactor: target)
                continue
            }

            // Prefer the physical camera that needs the least crop for this field of view.
            let candidates = physical.compactMap { option -> Self? in
                guard let base = option.zoomFactor,
                      let factor = nativeZoomFactors[option.id.lens]?.filter({ factor in
                          factor.isFinite && factor > 1 && matches(base * factor, target: target)
                      }).min(by: { abs(base * $0 - target) < abs(base * $1 - target) }) else { return nil }
                return Self(lens: option.id.lens, zoomFactor: target, deviceZoomFactor: factor)
            }
            if let option = candidates.min(by: { $0.id.deviceZoomFactor < $1.id.deviceZoomFactor }) {
                options.append(option)
            }
        }
        return options.sorted { ($0.zoomFactor ?? .infinity) < ($1.zoomFactor ?? .infinity) }
    }

    private static func matches(_ actual: Double, target: Double) -> Bool {
        // Display labels are nominal. For example, a 100 mm lens is labelled 4× beside a 24 mm main lens.
        abs(actual / target - 1) <= 0.05
    }

    var zoomLabel: String? {
        zoomFactor.map { "\($0.formatted(.number.precision(.fractionLength(0...1))))×" }
    }

    var buttonLabel: String {
        if let zoomLabel { return zoomLabel }
        switch id.lens {
        case .ultraWide: return "Ультра"
        case .wide: return "Основная"
        case .telephoto: return "Теле"
        }
    }

    var menuLabel: String {
        zoomLabel.map { "\($0) \(id.lens.name)" } ?? id.lens.name
    }
}
