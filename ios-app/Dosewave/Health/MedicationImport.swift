// Health app Medications → intakes. Needs the iOS 26 SDK (Xcode 26+); older compilers skip this file entirely.
// Third-party apps can only READ medications; writing doses into Health is not allowed (Apple DTS, forums #803954).
#if compiler(>=6.2)
import Foundation
import HealthKit

@available(iOS 26.0, *)
enum MedicationImport {
    /// Per-object authorization: the person picks which medications the app may see (dose events come with them).
    static func requestAccess(store: HKHealthStore) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            store.requestPerObjectReadAuthorization(for: HKObjectType.userAnnotatedMedicationType(), predicate: nil) { _, error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            }
        }
    }

    static func medications(store: HKHealthStore) async throws -> [HKUserAnnotatedMedication] {
        let descriptor = HKUserAnnotatedMedicationQueryDescriptor(predicate: nil, limit: nil)
        return try await descriptor.result(for: store)
    }

    /// The name shown (nickname or database name — the key doses are imported by) and the database name.
    static func names(store: HKHealthStore) async throws -> [HealthMedication] {
        let meds = try await medications(store: store)
        let all = Set(meds.map { HealthMedication(shownName: $0.nickname ?? $0.medication.displayText, databaseName: $0.medication.displayText) })
        return all.sorted { $0.shownName < $1.shownName }
    }

    /// Doses marked "taken" since `since`, with the medication's display name (or nickname) attached.
    static func takenDoses(store: HKHealthStore, since: Date) async throws -> [MedicationDose] {
        let meds = try await medications(store: store)
        let predicate = HKQuery.predicateForSamples(withStart: since, end: nil)
        let samples: [HKSample] = try await withCheckedThrowingContinuation { cont in
            let query = HKSampleQuery(sampleType: HKObjectType.medicationDoseEventType(), predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, results, error in
                if let error { cont.resume(throwing: error) } else { cont.resume(returning: results ?? []) }
            }
            store.execute(query)
        }
        return samples.compactMap { s in
            guard let e = s as? HKMedicationDoseEvent, e.logStatus == .taken else { return nil }
            guard let med = meds.first(where: { $0.medication.identifier.isEqual(e.medicationConceptIdentifier) }) else { return nil }
            return MedicationDose(uuid: e.uuid.uuidString, date: e.startDate,
                                  medicationName: med.nickname ?? med.medication.displayText, quantity: e.doseQuantity,
                                  unit: e.unit.unitString, isCount: e.unit.isEqual(HKUnit.count()),
                                  form: med.medication.generalForm.rawValue)
        }
    }
}
#endif
