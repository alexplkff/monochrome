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

    func biasRange(for exposure: DrawExposure, within range: ClosedRange<Float>) -> ClosedRange<Float> {
        guard (minSeconds...maxSeconds).contains(exposure.seconds),
              (minISO...maxISO).contains(exposure.iso) else { return 0...0 }
        let minimum = log2(minSeconds / exposure.seconds) + log2(Double(minISO) / Double(exposure.iso))
        let maximum = log2(maxSeconds / exposure.seconds) + log2(Double(maxISO) / Double(exposure.iso))
        return max(range.lowerBound, Float(minimum))...min(range.upperBound, Float(maximum))
    }

    func adjusting(_ exposure: DrawExposure, by bias: Float) -> DrawExposure {
        guard bias != 0 else { return exposure }
        // Keep the drawn shutter speed whenever the ISO range can provide the requested EV.
        let targetISO = Double(exposure.iso) * exp2(Double(bias))
        let iso = min(Double(maxISO), max(Double(minISO), targetISO))
        let seconds = min(maxSeconds, max(minSeconds, exposure.seconds * (targetISO / iso)))
        return DrawExposure(seconds: seconds, iso: Float(iso))
    }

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
    private let deviceZoomFactor: Double?
    private(set) var exposureBias: Float?
    private(set) var hasCaptured = false

    var lensSelection: CameraLensSelection {
        CameraLensSelection(lens: lens, deviceZoomFactor: deviceZoomFactor ?? 1)
    }

    init(draw: CameraDraw, lens: CameraLens = .wide, deviceZoomFactor: Double = 1) {
        self.draw = draw
        self.lens = lens
        self.deviceZoomFactor = deviceZoomFactor == 1 ? nil : deviceZoomFactor
    }

    mutating func recordCapture() {
        hasCaptured = true
    }

    mutating func setExposureBias(_ value: Float, within range: ClosedRange<Float>) {
        exposureBias = min(range.upperBound, max(range.lowerBound, value))
    }

    func adjustedDraw(using limits: DrawExposureLimits?) -> CameraDraw {
        guard let exposure = draw.exposure, let exposureBias, let limits else { return draw }
        return CameraDraw(parameters: draw.parameters, exposure: limits.adjusting(exposure, by: exposureBias))
    }
}
