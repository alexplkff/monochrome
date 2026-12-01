import Foundation

enum CapturePriority: String, Codable, Sendable {
    case quality
    case balanced
}

struct ProfileShootingSettings: Codable, Equatable, Sendable {
    static let shutterDelayRange = 50...1_000
    static let initial = Self()

    var capturePriority: CapturePriority = .quality
    var grainPreviewEnabled = false
    var shutterDelayEnabled = false
    var shutterDelayMilliseconds = shutterDelayRange.lowerBound
    var flashEnabled = false

    var safeShutterDelayMilliseconds: Int {
        min(Self.shutterDelayRange.upperBound, max(Self.shutterDelayRange.lowerBound, shutterDelayMilliseconds))
    }
}

struct FilterPreset: Codable, Equatable, Identifiable, Sendable {
    static let maxNameLength = 4

    // 0 is the permanent AA profile; 1...8 are user profiles.
    var number: Int
    var parameters: FilterParameters
    var shootingSettings: ProfileShootingSettings
    private(set) var name: String?
    var id: Int { number }
    var label: String { number == 0 ? "AA" : (name ?? String(number)) }

    init(number: Int, parameters: FilterParameters, shootingSettings: ProfileShootingSettings = .initial) {
        self.number = number
        self.parameters = parameters
        self.shootingSettings = shootingSettings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        number = try container.decode(Int.self, forKey: .number)
        parameters = try container.decode(FilterParameters.self, forKey: .parameters)
        shootingSettings = try container.decodeIfPresent(ProfileShootingSettings.self, forKey: .shootingSettings)
            ?? .initial
        if let storedName = try? container.decode(String.self, forKey: .name) {
            setName(storedName)
        }
    }

    static func normalizedName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard name.count <= maxNameLength, name.allSatisfy(\.isLetter) else { return nil }
        return name
    }

    @discardableResult
    mutating func setName(_ input: String) -> Bool {
        guard number != 0, let normalized = Self.normalizedName(input) else { return false }
        name = normalized.isEmpty ? nil : normalized
        return true
    }
}

struct PresetState: Codable, Sendable {
    static let currentVersion = 2
    var version: Int = currentVersion
    var presets: [FilterPreset] = [FilterPreset(number: 0, parameters: .initialAA)]
    var selectedNumber: Int = 0
}

final class PresetRepository {
    private let url: URL
    private(set) var state: PresetState

    init(url: URL? = nil, legacyShootingSettings: ProfileShootingSettings = .initial) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MonoCamera/presets.json")
        if let data = try? Data(contentsOf: self.url),
           let loaded = try? JSONDecoder().decode(PresetState.self, from: data),
           (1...PresetState.currentVersion).contains(loaded.version),
           loaded.presets.contains(where: { $0.number == 0 }),
           Set(loaded.presets.map(\.number)).count == loaded.presets.count,
           loaded.presets.allSatisfy({ (0...8).contains($0.number) }) {
            var valid = loaded
            if !valid.presets.contains(where: { $0.number == valid.selectedNumber }) {
                valid.selectedNumber = 0
            }
            let needsMigration = valid.version == 1
            if needsMigration {
                valid.version = PresetState.currentVersion
                for index in valid.presets.indices {
                    valid.presets[index].shootingSettings = legacyShootingSettings
                }
            }
            state = valid
            if needsMigration { persist() }
        } else {
            state = PresetState()
            state.presets[0].shootingSettings = legacyShootingSettings
        }
    }

    var selected: FilterPreset {
        state.presets.first(where: { $0.number == state.selectedNumber })!
    }

    @discardableResult
    func select(_ number: Int) -> Bool {
        guard state.presets.contains(where: { $0.number == number }) else { return false }
        state.selectedNumber = number
        persist()
        return true
    }

    @discardableResult
    func create() -> FilterPreset? {
        guard let free = (1...8).first(where: { number in
            !state.presets.contains(where: { $0.number == number })
        }) else { return nil }
        let preset = FilterPreset(number: free, parameters: .initialAA)
        state.presets.append(preset)
        state.selectedNumber = free
        persist()
        return preset
    }

    @discardableResult
    func rename(_ old: Int, to new: Int) -> Bool {
        guard old != 0, (1...8).contains(new),
              !state.presets.contains(where: { $0.number == new }),
              let index = state.presets.firstIndex(where: { $0.number == old }) else { return false }
        state.presets[index].number = new
        if state.selectedNumber == old { state.selectedNumber = new }
        persist()
        return true
    }

    @discardableResult
    func setName(_ name: String, for number: Int) -> Bool {
        guard let index = state.presets.firstIndex(where: { $0.number == number }),
              state.presets[index].setName(name) else { return false }
        persist()
        return true
    }

    @discardableResult
    func delete(_ number: Int) -> Bool {
        guard number != 0, state.presets.contains(where: { $0.number == number }) else { return false }
        state.presets.removeAll(where: { $0.number == number })
        if state.selectedNumber == number { state.selectedNumber = 0 }
        persist()
        return true
    }

    func save(_ parameters: FilterParameters, for number: Int, shootingSettings: ProfileShootingSettings? = nil) {
        guard let index = state.presets.firstIndex(where: { $0.number == number }) else { return }
        state.presets[index].parameters = parameters
        if let shootingSettings { state.presets[index].shootingSettings = shootingSettings }
        persist()
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(state)
            try data.write(to: url, options: .atomic)
        } catch {
            // The UI remains usable; a later successful update can persist the state.
            NSLog("Preset persistence failed: %@", String(describing: error))
        }
    }
}
