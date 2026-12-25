import CoreData
import Foundation

struct LibreViewInsulinDose: Codable, Equatable {
    enum Kind: String, Codable {
        case rapidActing = "RapidActing"
        case longActing = "LongActing"
    }

    let kind: Kind
    let units: Double
    let givenAt: Date
}

/// A NovoPen dose as it currently is in Treatments. It has no `dose` once the user deletes it or turns it into something else.
struct LibreViewPenRecord: Equatable {
    let identifier: String
    let dose: LibreViewInsulinDose?
}

extension LibreViewPenRecord {
    @MainActor static func recent(in coreDataManager: CoreDataManager, since date: Date) -> [LibreViewPenRecord] {
        let request: NSFetchRequest<TreatmentEntry> = TreatmentEntry.fetchRequest()
        request.predicate = NSPredicate(format: "penDoseIdentifier != nil AND date >= %@", date as NSDate)
        let treatments = (try? coreDataManager.mainManagedObjectContext.fetch(request)) ?? []
        return Dictionary(grouping: treatments, by: { $0.penDoseIdentifier ?? "" }).map { identifier, copies in
            LibreViewPenRecord(identifier: identifier, dose: copies.compactMap(LibreViewInsulinDose.init).first)
        }
    }
}

extension LibreViewInsulinDose {
    init?(_ treatment: TreatmentEntry) {
        guard !treatment.treatmentdeleted, treatment.value > 0 else { return nil }
        switch treatment.treatmentType {
        case .Insulin: kind = .rapidActing
        case .BasalInjection: kind = .longActing
        default: return nil
        }
        units = treatment.value
        // Nightscout can return the same dose with a slightly different fraction of a second.
        givenAt = Date(timeIntervalSinceReferenceDate: treatment.date.timeIntervalSinceReferenceDate.rounded())
    }
}
