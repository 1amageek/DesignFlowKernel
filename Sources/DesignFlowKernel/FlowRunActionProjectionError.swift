import Foundation

public enum FlowRunActionProjectionError: Error, LocalizedError, Equatable {
    case missingReviewDecisionMetadata(actionID: String, key: String)
    case invalidReviewDecisionMetadata(actionID: String, key: String)

    public var errorDescription: String? {
        switch self {
        case .missingReviewDecisionMetadata(let actionID, let key):
            "Review decision action \(actionID) is missing metadata key \(key)."
        case .invalidReviewDecisionMetadata(let actionID, let key):
            "Review decision action \(actionID) has invalid metadata for key \(key)."
        }
    }
}
