import CryptoTokenKit
import Foundation

struct ProvisioningProfile {
    enum Warning: Equatable {
        case soon, urgent
    }

    private static let secondsPerHour: TimeInterval = 3_600

    static let installed: Self? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url), let expiration = expirationDate(in: data) else { return nil }
        return Self(expiration: expiration)
    }()

    let expiration: Date

    func warning(at now: Date) -> Warning? {
        let remaining = expiration.timeIntervalSince(now)
        if remaining > 48 * Self.secondsPerHour { return nil }
        if remaining >= 24 * Self.secondsPerHour { return .soon }
        return .urgent
    }

    func countdown(at now: Date) -> String? {
        let remaining = expiration.timeIntervalSince(now)
        guard remaining > 0 else { return nil }
        let hours = Int(remaining / Self.secondsPerHour)
        guard hours > 0 else { return "Осталось меньше часа" }

        let days = hours / 24
        let remainingHours = hours % 24
        let showsOneUnit = days == 0 || remainingHours == 0
        let count = days == 0 ? remainingHours : days
        let verb = showsOneUnit && count % 10 == 1 && count % 100 != 11 ? "Остался" : "Осталось"

        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "ru")
        let formatter = DateComponentsFormatter()
        formatter.calendar = calendar
        formatter.allowedUnits = [.day, .hour]
        formatter.unitsStyle = .full
        formatter.zeroFormattingBehavior = .dropAll
        return formatter.string(from: DateComponents(day: days, hour: remainingHours))
            .map { "\(verb) \($0)" }
    }

    static func expirationDate(in profile: Data) -> Date? {
        guard let payload = cmsPayload(in: profile),
              let fields = (try? PropertyListSerialization.propertyList(from: payload, format: nil)) as? [String: Any]
        else { return nil }

        // iOS uses the nested DER profile when present. The plist date is for older profiles.
        guard let derProfile = fields["DER-Encoded-Profile"] else { return fields["ExpirationDate"] as? Date }
        guard let derProfile = derProfile as? Data, let derPayload = cmsPayload(in: derProfile),
              let dictionary = TKBERTLVRecord(from: derPayload), dictionary.tag == 0x31,
              let entries = TKBERTLVRecord.sequenceOfRecords(from: dictionary.value) else { return nil }

        for entry in entries where entry.tag == 0x30 {
            guard let pair = TKBERTLVRecord.sequenceOfRecords(from: entry.value), pair.count == 2,
                  pair[0].tag == 0x0C, pair[0].value == Data("ExpirationDate".utf8) else { continue }
            return date(from: pair[1])
        }
        return nil
    }

    private static func cmsPayload(in data: Data) -> Data? {
        // ContentInfo (signedData) -> SignedData -> EncapsulatedContentInfo (data) -> eContent.
        let signedDataOID = Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02])
        let dataOID = Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01])
        guard let root = TKBERTLVRecord(from: data), root.tag == 0x30,
              let content = TKBERTLVRecord.sequenceOfRecords(from: root.value), content.map(\.tag) == [0x06, 0xA0],
              content[0].value == signedDataOID,
              let signedData = TKBERTLVRecord(from: content[1].value), signedData.tag == 0x30,
              let fields = TKBERTLVRecord.sequenceOfRecords(from: signedData.value),
              fields.prefix(3).map(\.tag) == [0x02, 0x31, 0x30],
              let encapsulated = TKBERTLVRecord.sequenceOfRecords(from: fields[2].value),
              encapsulated.map(\.tag) == [0x06, 0xA0], encapsulated[0].value == dataOID,
              let octetString = TKBERTLVRecord(from: encapsulated[1].value), octetString.tag == 0x04 else { return nil }
        return octetString.value
    }

    private static func date(from record: TKTLVRecord) -> Date? {
        guard let value = String(data: record.value, encoding: .ascii), value.hasSuffix("Z") else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        switch record.tag {
        case 0x17 where value.count == 13: // UTCTime uses years 1950–2049.
            formatter.twoDigitStartDate = Date(timeIntervalSince1970: -631_152_000)
            formatter.dateFormat = "yyMMddHHmmss'Z'"
        case 0x18 where value.count == 15:
            formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        default:
            return nil
        }
        return formatter.date(from: value)
    }
}
