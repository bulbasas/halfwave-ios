import ActivityKit
import Foundation

/// Lock Screen / Dynamic Island card around a workout: which pre-workout ingredient peaks when.
@MainActor
final class DoseLiveActivityController {
    private var activity: Activity<DoseActivityAttributes>?
    private var workoutEnd: Date?
    private var request = UUID()

    /// Picks up an activity started before the app was relaunched, so it can still be updated and ended.
    init() {
        for old in Activity<DoseActivityAttributes>.activities where old.attributes.policyVersion != PresentationBuild.surfaceVersion {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
        if let existing = Activity<DoseActivityAttributes>.activities.first(where: { $0.attributes.policyVersion == PresentationBuild.surfaceVersion }) {
            activity = existing
            workoutEnd = existing.attributes.workoutEnd
        }
    }

    func start(product: Product, workout: Workout, model: AppModel) async {
        let now = Date()
        guard model.journal.policy.allowsProduct(product), ActivityAuthorizationInfo().areActivitiesEnabled,
              workout.activityEnd(now: now) != nil else { return }
        let token = UUID()
        request = token
        let revision = model.revision
        guard let state = await Self.state(model: model, product: product, now: now),
              request == token, revision == model.revision, model.recovery == nil else { return }
        try? workout.replaceActivity(now: Date()) { finish in
            let attributes = DoseActivityAttributes(productId: product.id, policyVersion: PresentationBuild.surfaceVersion,
                workoutStart: Date(epochHours: workout.startH), workoutEnd: finish, productName: product.displayName)
            return try Activity.request(attributes: attributes, content: .init(state: state, staleDate: finish))
        } install: { started, finish in
            end()
            activity = started
            workoutEnd = finish
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, finish.timeIntervalSinceNow + 15 * 60)))
                guard let self, self.activity?.id == started.id else { return }
                self.end()
            }
        }
    }

    func refresh(model: AppModel, now: Date) async {
        let revision = model.revision
        guard let activity else { return }
        if let end = workoutEnd, now > end.addingTimeInterval(15 * 60) {
            self.end()
            return
        }
        guard let id = activity.attributes.productId, let p = model.product(id), model.journal.policy.allowsProduct(p) else { end(); return }
        let state = await Self.state(model: model, product: p, now: now)
        guard revision == model.revision, model.recovery == nil, self.activity?.id == activity.id, !Task.isCancelled else { return }
        guard let state else { end(); return }
        let stale = workoutEnd
        await activity.update(.init(state: state, staleDate: stale))
    }

    func endAll() {
        request = UUID()
        activity = nil
        workoutEnd = nil
        for old in Activity<DoseActivityAttributes>.activities {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func end() {
        guard let activity else { return }
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
        self.activity = nil
        workoutEnd = nil
    }

    private static func state(model: AppModel, product: Product, now: Date) async -> DoseActivityAttributes.ContentState? {
        guard let top = await model.forecasts.activity(model.surfaceJournal, product: product, now: now),
              let percent = SharedSnapshot.percentage(top.value(at: now.epochHours)) else { return nil }
        return .init(ingredientName: top.name, color: top.ingredient.color, peakAt: Date(epochHours: top.line.peak.t),
                     percentNow: percent, levels: top.line.values)
    }
}
