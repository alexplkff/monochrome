import Foundation

struct DrawExposure: Codable, Equatable, Sendable {
    let seconds: Double
    let iso: Float
}

struct DrawExposureLimits: Equatable, Sendable {
    let minSeconds: Double
    let maxSeconds: Double
    let minISO: Float
    let maxISO: Float

    fileprivate func draw() -> DrawExposure? {
        guard minSeconds.isFinite, maxSeconds.isFinite, minSeconds > 0, minSeconds <= maxSeconds,
              minISO.isFinite, maxISO.isFinite, minISO > 0, minISO <= maxISO else { return nil }

        let durations: [Double] = [1/32000, 1/16000, 1/8000, 1/4000, 1/2000, 1/1000,
                                   1/500, 1/250, 1/125, 1/60, 1/30, 1/15, 1/8, 1/4, 1/2,
                                   1, 2, 4, 8, 15, 30]
        let sensitivities: [Float] = [25, 50, 100, 200, 400, 800, 1600, 3200, 6400, 12800, 25600]
        let durationRange = minSeconds...maxSeconds
        let isoRange = minISO...maxISO
        let seconds = durations.filter(durationRange.contains).randomElement() ?? .random(in: durationRange)
        let iso = sensitivities.filter(isoRange.contains).randomElement() ?? .random(in: isoRange)
        return DrawExposure(seconds: seconds, iso: iso)
    }
}

struct CameraDraw: Codable, Equatable, Sendable {
    let parameters: FilterParameters
    let exposure: DrawExposure?

    static func random(base: FilterParameters, limits: DrawExposureLimits?, supportsGrain: Bool) -> Self {
        var parameters = base
        // At -100 the filter produces a single shade of gray for every subject.
        parameters.contrast = Float(Int.random(in: -99...100))
        let strength = supportsGrain ? Int.random(in: 0...100) : 0
        if strength > 0 {
            parameters.grain = GrainSettings(brand: GrainBrand.allCases.randomElement()!,
                                             iso: Float(50 << Int.random(in: 0...6)),
                                             strength: Float(strength))
        } else {
            parameters.grain = .initial
        }
        return Self(parameters: parameters, exposure: limits?.draw())
    }

    var summary: String {
        var parts = [String]()
        if let exposure {
            let number = FloatingPointFormatStyle<Double>.number.grouping(.never).precision(.significantDigits(1...5))
            let reciprocal = 1 / exposure.seconds
            if exposure.seconds < 1, reciprocal.isFinite, abs(reciprocal - reciprocal.rounded()) < 0.00001 {
                parts.append("1/\(reciprocal.rounded().formatted(number)) с")
            } else {
                parts.append("\(exposure.seconds.formatted(number)) с")
            }
            parts.append("ISO \(Double(exposure.iso).formatted(number))")
        }
        let contrast = Int(parameters.safeContrast)
        parts.append("Контраст \(contrast > 0 ? "+" : "")\(contrast)")
        let grain = parameters.grain
        if grain.safeStrength > 0 {
            parts.append("Зерно \(grain.brand.label) ISO \(Int(grain.safeISO)) · \(Int(grain.safeStrength))%")
        } else {
            parts.append("Без зерна")
        }
        return parts.joined(separator: " · ")
    }
}

struct CameraDrawRound: Codable, Equatable, Sendable {
    let draw: CameraDraw
    let lens: CameraLens
    private(set) var hasCaptured = false

    init(draw: CameraDraw, lens: CameraLens = .wide) {
        self.draw = draw
        self.lens = lens
    }

    mutating func recordCapture() {
        hasCaptured = true
    }
}
