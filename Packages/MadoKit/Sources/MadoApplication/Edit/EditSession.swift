import CoreGraphics
import Foundation
import MadoCore

/// One source revision shown by one window. `pixelRevision` stays bound to the loaded pixels.
public struct EditSessionImage: Equatable, Sendable {
    public var id: UUID
    public var pixelRevision: UUID
    public var location: URL
    public var isAnimated: Bool

    public init(id: UUID, pixelRevision: UUID, location: URL, isAnimated: Bool = false) {
        self.id = id
        self.pixelRevision = pixelRevision
        self.location = location
        self.isAnimated = isAnimated
    }
}

public enum EditSessionSourceStatus: Equatable, Sendable {
    case current, pixelsChanged, moved, deleted, unmounted
}

public struct EditSessionTransients: Equatable, Sendable {
    public var zoom: Double
    public var selection: String?
    public var tool: String?
    public var focus: String?

    public init(zoom: Double = 1, selection: String? = nil, tool: String? = nil, focus: String? = nil) {
        self.zoom = zoom
        self.selection = selection
        self.tool = tool
        self.focus = focus
    }
}

public enum EditSessionDeparture: Equatable, Sendable {
    case replace(UUID), close, quit
}

public enum EditSessionSourceChange: Equatable, Sendable {
    case pixelsChanged, moved(URL), deleted, unmounted
}

public struct EditSessionSaveToken: Equatable, Sendable {
    public let imageID: UUID
    public let pixelRevision: UUID
    public let editRevision: Int

    public init(imageID: UUID, pixelRevision: UUID, editRevision: Int) {
        self.imageID = imageID
        self.pixelRevision = pixelRevision
        self.editRevision = editRevision
    }
}

public enum EditSessionEvent: Sendable {
    case recipe(EditRecipe)
    case annotations(AnnotationDocument)
    case cropDraft(CGRect?)
    case transients(EditSessionTransients)
    case requestDeparture(EditSessionDeparture)
    case cancelDeparture, discardAndProceed, saveAndProceed
    case beginSaveCopy
    case saveFinished(EditSessionSaveToken, success: Bool)
    case departureCompleted(replacement: EditSessionImage?)
    case departureFailed
    case sourceChanged(EditSessionSourceChange)
    case exported
}

public enum EditSessionDecision: Equatable, Sendable {
    case none, ask, proceed, abort, ignored, save(EditSessionSaveToken)
}

public struct EditSessionSnapshot: Equatable, Sendable {
    public let image: EditSessionImage
    public let recipe: EditRecipe
    public let annotations: AnnotationDocument
    public let cropDraft: CGRect?
    public let transients: EditSessionTransients
    public let sourceStatus: EditSessionSourceStatus
    public let isDirty: Bool
    public let isEditable: Bool
    public let isFrozen: Bool
    public let editRevision: Int
}

public enum EditSessionStubError: Error { case unimplemented }

/// Pure state and decisions for a single window's current image.
public struct EditSession {
    private let initialImage: EditSessionImage
    public init(image: EditSessionImage) { initialImage = image }
    public var snapshot: EditSessionSnapshot { fatalError("Stub-For: P5-07-WI-1") }
    @discardableResult public mutating func send(_ event: EditSessionEvent) throws -> EditSessionDecision {
        throw EditSessionStubError.unimplemented
    }
}
