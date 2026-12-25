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
    var clippingPreviewEnabled = false

    var safeShutterDelayMilliseconds: Int {
        min(Self.shutterDelayRange.upperBound, max(Self.shutterDelayRange.lowerBound, shutterDelayMilliseconds))
    }
}

extension ProfileShootingSettings {
    init(from decoder: Decoder) throws {
        let settings = try decoder.container(keyedBy: CodingKeys.self)
        capturePriority = try settings.decodeIfPresent(CapturePriority.self, forKey: .capturePriority) ?? .quality
        grainPreviewEnabled = try settings.decodeIfPresent(Bool.self, forKey: .grainPreviewEnabled) ?? false
        shutterDelayEnabled = try settings.decodeIfPresent(Bool.self, forKey: .shutterDelayEnabled) ?? false
        shutterDelayMilliseconds = try settings.decodeIfPresent(Int.self, forKey: .shutterDelayMilliseconds)
            ?? Self.shutterDelayRange.lowerBound
        flashEnabled = try settings.decodeIfPresent(Bool.self, forKey: .flashEnabled) ?? false
        clippingPreviewEnabled = try settings.decodeIfPresent(Bool.self, forKey: .clippingPreviewEnabled) ?? false
    }
}

struct FilterPreset: Codable, Equatable, Identifiable, Sendable {
    static let maxNameLength = 4

    // 0 is the permanent AA profile; 1...8 are user profiles.
    var number: Int
    var parameters: FilterParameters
    var alternateTones: [FilterParameters] = []
    var shootingSettings: ProfileShootingSettings
    private(set) var name: String?
    var id: Int { number }
    var label: String { number == 0 ? "AA" : (name ?? String(number)) }
    var toneDraft: ProfileToneDraft { ProfileToneDraft(active: parameters, alternatives: alternateTones) }

    mutating func removeLUTs(_ ids: Set<CubeLUTReference.ID>) {
        var draft = toneDraft
        draft.removeLUTs(ids)
        parameters = draft.active
        alternateTones = draft.alternatives
    }

    init(number: Int, parameters: FilterParameters, shootingSettings: ProfileShootingSettings = .initial) {
        self.number = number
        self.parameters = parameters
        self.shootingSettings = shootingSettings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        number = try container.decode(Int.self, forKey: .number)
        parameters = try container.decode(FilterParameters.self, forKey: .parameters)
        alternateTones = try container.decodeIfPresent([FilterParameters].self, forKey: .alternateTones) ?? []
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

struct ProfileToneDraft: Sendable {
    var active: FilterParameters
    var alternatives: [FilterParameters] = []

    var luts: [CubeLUTReference] {
        (alternatives + [active]).compactMap { $0.lut?.reference }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    mutating func select(_ reference: CubeLUTReference?) {
        let id = reference?.id
        guard active.lut?.reference.id != id else { return }
        let grain = active.grain
        let previous = active
        if let index = alternatives.firstIndex(where: { $0.lut?.reference.id == id }) {
            active = alternatives.remove(at: index)
        } else {
            active = .initialAA
            active.lut = reference.map { LUTAdjustment(reference: $0) }
        }
        alternatives.append(previous)
        active.grain = grain
    }

    mutating func removeLUTs(_ ids: Set<CubeLUTReference.ID>) {
        if let id = active.lut?.reference.id, ids.contains(id) { select(nil) }
        alternatives.removeAll { tone in
            guard let id = tone.lut?.reference.id else { return false }
            return ids.contains(id)
        }
    }
}

struct PresetState: Codable, Sendable {
    static let currentVersion = 3
    var version: Int = currentVersion
    var presets: [FilterPreset] = [FilterPreset(number: 0, parameters: .initialAA)]
    var selectedNumber: Int = 0
    var lutLibrary: [CubeLUTReference] = []

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        presets = try container.decode([FilterPreset].self, forKey: .presets)
        selectedNumber = try container.decode(Int.self, forKey: .selectedNumber)
        lutLibrary = try container.decodeIfPresent([CubeLUTReference].self, forKey: .lutLibrary) ?? []
    }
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
            if valid.version == 1 {
                for index in valid.presets.indices {
                    valid.presets[index].shootingSettings = legacyShootingSettings
                }
            }
            let needsMigration = valid.version < PresetState.currentVersion
            if needsMigration {
                var seen = Set<String>()
                valid.lutLibrary = valid.presets.flatMap { $0.toneDraft.luts }
                    .filter { seen.insert($0.id).inserted }
                valid.version = PresetState.currentVersion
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

    func registerLUT(_ reference: CubeLUTReference) throws -> CubeLUTReference {
        if let existing = state.lutLibrary.first(where: { $0.id == reference.id }) { return existing }
        state.lutLibrary.append(reference)
        guard persist() else {
            state.lutLibrary.removeLast()
            throw CubeLUTError.librarySaveFailed
        }
        return reference
    }

    func removeLUTs(_ ids: Set<CubeLUTReference.ID>) throws {
        guard !ids.isEmpty, state.lutLibrary.contains(where: { ids.contains($0.id) }) else { return }
        let previous = state
        state.lutLibrary.removeAll { ids.contains($0.id) }
        for index in state.presets.indices {
            state.presets[index].removeLUTs(ids)
        }
        // The shared file can still be in use by a capture or a persisted double-exposure job.
        guard persist() else {
            state = previous
            throw CubeLUTError.librarySaveFailed
        }
    }

    @discardableResult
    func select(_ number: Int) -> Bool {
        guard state.presets.contains(where: { $0.number == number }) else { return false }
        let previous = state
        state.selectedNumber = number
        return commit(orRestore: previous)
    }

    @discardableResult
    func create() -> FilterPreset? {
        guard let free = (1...8).first(where: { number in
            !state.presets.contains(where: { $0.number == number })
        }) else { return nil }
        let preset = FilterPreset(number: free, parameters: .initialAA)
        let previous = state
        state.presets.append(preset)
        state.selectedNumber = free
        return commit(orRestore: previous) ? preset : nil
    }

    @discardableResult
    func rename(_ old: Int, to new: Int) -> Bool {
        guard old != 0, (1...8).contains(new),
              !state.presets.contains(where: { $0.number == new }),
              let index = state.presets.firstIndex(where: { $0.number == old }) else { return false }
        let previous = state
        state.presets[index].number = new
        if state.selectedNumber == old { state.selectedNumber = new }
        return commit(orRestore: previous)
    }

    @discardableResult
    func setName(_ name: String, for number: Int) -> Bool {
        let previous = state
        guard let index = state.presets.firstIndex(where: { $0.number == number }),
              state.presets[index].setName(name) else { return false }
        return commit(orRestore: previous)
    }

    @discardableResult
    func delete(_ number: Int) -> Bool {
        guard number != 0, state.presets.contains(where: { $0.number == number }) else { return false }
        let previous = state
        state.presets.removeAll(where: { $0.number == number })
        if state.selectedNumber == number { state.selectedNumber = 0 }
        return commit(orRestore: previous)
    }

    @discardableResult
    func save(_ parameters: FilterParameters, for number: Int, shootingSettings: ProfileShootingSettings? = nil,
              alternateTones: [FilterParameters]? = nil) -> Bool {
        guard let index = state.presets.firstIndex(where: { $0.number == number }) else { return false }
        let previous = state
        state.presets[index].parameters = parameters
        if let shootingSettings { state.presets[index].shootingSettings = shootingSettings }
        if let alternateTones { state.presets[index].alternateTones = alternateTones }
        // The editor and LUT import report their own errors to the caller.
        if persist() { return true }
        state = previous
        return false
    }

    var onSaveFailure: (() -> Void)?

    private func commit(orRestore previous: PresetState) -> Bool {
        if persist() { return true }
        state = previous
        onSaveFailure?()
        return false
    }

    @discardableResult
    private func persist() -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(state)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            // The UI remains usable; a later successful update can persist the state.
            NSLog("Preset persistence failed: %@", String(describing: error))
            return false
        }
    }
}
