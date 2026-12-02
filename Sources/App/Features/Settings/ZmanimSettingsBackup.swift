import Foundation

struct ZmanimSettingsBackup: Codable {
    static let maximumSize = 1_048_576
    private static let formatIdentifier = "zmanim-settings"
    private let format: String
    private let version: Int
    let settings: UserSettings
    let locations: LocationPreferences
    let quickReminderEnabled: Bool

    init(settings: UserSettings, locations: LocationPreferences, quickReminderEnabled: Bool) {
        self.format = Self.formatIdentifier
        self.version = 1
        self.settings = settings
        self.locations = locations
        self.quickReminderEnabled = quickReminderEnabled
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumSize,
              let backup = try? JSONDecoder().decode(Self.self, from: data),
              backup.format == formatIdentifier,
              backup.version == 1,
              backup.locations.schemaVersion == 1,
              backup.locations.savedCities.allSatisfy({ !$0.id.isEmpty && $0.isValid }),
              Set(backup.locations.savedCities.map(\.id)).count == backup.locations.savedCities.count,
              backup.locations.defaultChoice.savedCityID.map({ backup.locations.city(for: $0) != nil }) ?? true,
              backup.settings.rules.allSatisfy({ !$0.id.isEmpty && (-120...120).contains($0.offsetMinutes) }),
              Set(backup.settings.rules.map(\.id)).count == backup.settings.rules.count else {
            throw BackupError.invalidFile
        }
        return backup
    }

    func mergingLocations(into current: LocationPreferences) -> LocationPreferences {
        var merged = current
        var existingIDs = Set(current.savedCities.map(\.id))
        merged.savedCities += locations.savedCities.filter { existingIDs.insert($0.id).inserted }
        for index in merged.savedCities.indices {
            merged.savedCities[index].order = index
        }
        merged.removedCityIDs = Set(current.removedCityIDs + locations.removedCityIDs)
            .subtracting(existingIDs).sorted()
        merged.defaultChoice = locations.defaultChoice
        return merged
    }

    func mergingSettings(into current: UserSettings) -> UserSettings {
        var merged = settings
        let importedRuleIDs = Set(settings.rules.map(\.id))
        merged.rules += current.rules.filter { !importedRuleIDs.contains($0.id) }
        return merged
    }

    enum BackupError: LocalizedError {
        case invalidFile

        var errorDescription: String? {
            NSLocalizedString("settings.backup_invalid", comment: "")
        }
    }
}
