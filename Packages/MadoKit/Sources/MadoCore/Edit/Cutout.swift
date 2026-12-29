import Foundation

/// A whole-pixel band in the top-left coordinates of the oriented image.
public struct Cutout: Hashable, Sendable {
    public let id: UUID
    public let top: Int
    public let bottom: Int

    public init(id: UUID, top: Int, bottom: Int) {
        self.id = id
        self.top = top
        self.bottom = bottom
    }
}

public enum CutoutFailure: Error, Equatable, Sendable {
    case emptyOrInverted
    case noRowsRemaining
    case cropWouldBeEmpty
    case axesWouldSwap
    case unknownIdentity
    case duplicateIdentity
    case unavailable
}

/// The union used for rendering. Entries retain their individual identities in the recipe.
public struct CutoutRun: Hashable, Sendable {
    public let top: Int
    public let bottom: Int
    public let ids: [UUID]

    public init(top: Int, bottom: Int, ids: [UUID]) {
        self.top = top
        self.bottom = bottom
        self.ids = ids
    }
}
