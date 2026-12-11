import ActivityKit
import Foundation

/// Live Activity shown around a workout: what is about to peak.
struct DoseActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var ingredientName: String
        var color: String
        var peakAt: Date
        var percentNow: Int
        /// Mini curve (levels every 10 min across the activity window).
        var levels: [Double]
    }
    var productId: String?
    var policyVersion: Int?
    var workoutStart: Date
    var workoutEnd: Date
    var productName: String
}
