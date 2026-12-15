import CoreGraphics
import Foundation
import MadoCore

/// The parts of one Edit Session that differ from its last saved checkpoint (#1065, P5-07).
public struct EditSessionUnsavedParts: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Rotation, flip or a confirmed crop on the viewer's EditRecipe.
    public static let recipe = EditSessionUnsavedParts(rawValue: 1 << 0)
    /// Annotate Mode marks or its applied crop.
    public static let annotations = EditSessionUnsavedParts(rawValue: 1 << 1)
    /// A valid crop rectangle that was drawn but not confirmed.
    public static let cropDraft = EditSessionUnsavedParts(rawValue: 1 << 2)
}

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
    public let saveSerial: Int

    public init(imageID: UUID, pixelRevision: UUID, editRevision: Int, saveSerial: Int) {
        self.imageID = imageID
        self.pixelRevision = pixelRevision
        self.editRevision = editRevision
        self.saveSerial = saveSerial
    }
}

/// Identifies one approved departure, including a retry to the same destination.
public struct EditSessionDepartureAttempt: Equatable, Sendable {
    public let id: UUID
    public let imageID: UUID
    public let pixelRevision: UUID

    fileprivate init(image: EditSessionImage) {
        id = UUID()
        imageID = image.id
        pixelRevision = image.pixelRevision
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
    case departureCompleted(attempt: EditSessionDepartureAttempt, replacement: EditSessionImage?)
    case departureFailed(attempt: EditSessionDepartureAttempt)
    case sourceChanged(imageID: UUID, pixelRevision: UUID, change: EditSessionSourceChange)
    case exported
}

public enum EditSessionDecision: Equatable, Sendable {
    case none, ask, proceed(EditSessionDepartureAttempt), abort, ignored, save(EditSessionSaveToken)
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

/// Pure state and decisions for a single window's current image.
public struct EditSession {
    private struct Contents: Equatable {
        var recipe: EditRecipe
        var marks: [AnnotationMark]
        var annotationCrop: CGRect?
        var cropDraft: CGRect?
    }

    private enum DeparturePhase { case asking, ready, saving }
    private struct PendingDeparture {
        var destination: EditSessionDeparture
        var phase: DeparturePhase
        var approvedEditRevision: Int?
        var attempt: EditSessionDepartureAttempt?
    }
    private struct ActiveSave {
        var token: EditSessionSaveToken
        var contents: Contents
        var isDepartureSave: Bool
    }

    private var image: EditSessionImage
    private var recipe: EditRecipe = .identity
    private var annotations = AnnotationDocument()
    private var cropDraft: CGRect?
    private var transients = EditSessionTransients()
    private var sourceStatus: EditSessionSourceStatus = .current
    private var checkpoint = Contents(recipe: .identity, marks: [], annotationCrop: nil, cropDraft: nil)
    private var editRevision = 0
    private var saveSerial = 0
    private var activeSave: ActiveSave?
    private var pendingDeparture: PendingDeparture?

    public init(image: EditSessionImage) { self.image = image }

    public var snapshot: EditSessionSnapshot {
        EditSessionSnapshot(image: image, recipe: recipe, annotations: annotations, cropDraft: cropDraft,
                            transients: transients, sourceStatus: sourceStatus, isDirty: contents != checkpoint,
                            isEditable: !image.isAnimated, isFrozen: pendingDeparture?.phase == .saving,
                            editRevision: editRevision)
    }

    /// Which parts differ from the last saved checkpoint (#1065).
    public var unsavedParts: EditSessionUnsavedParts {
        var parts: EditSessionUnsavedParts = []
        if recipe != checkpoint.recipe { parts.insert(.recipe) }
        if annotations.marks != checkpoint.marks || annotations.crop != checkpoint.annotationCrop {
            parts.insert(.annotations)
        }
        if cropDraft != checkpoint.cropDraft { parts.insert(.cropDraft) }
        return parts
    }

    private var contents: Contents {
        Contents(recipe: recipe, marks: annotations.marks, annotationCrop: annotations.crop, cropDraft: cropDraft)
    }

    private static func validDraft(_ rect: CGRect?) -> CGRect? {
        guard let rect else { return nil }
        let normalized = rect.standardized
        guard normalized.width.isFinite, normalized.height.isFinite,
              normalized.width > 0, normalized.height > 0 else { return nil }
        return normalized
    }

    private mutating func beginSave(isDepartureSave: Bool) -> EditSessionDecision {
        guard activeSave == nil else { return .ignored }
        saveSerial += 1
        let token = EditSessionSaveToken(imageID: image.id, pixelRevision: image.pixelRevision,
                                         editRevision: editRevision, saveSerial: saveSerial)
        activeSave = ActiveSave(token: token, contents: contents, isDepartureSave: isDepartureSave)
        if isDepartureSave { pendingDeparture?.phase = .saving }
        return .save(token)
    }

    private mutating func proceedWithPendingDeparture() -> EditSessionDecision {
        var pending = pendingDeparture!
        let attempt = EditSessionDepartureAttempt(image: image)
        pending.phase = .ready
        pending.approvedEditRevision = editRevision
        pending.attempt = attempt
        pendingDeparture = pending
        return .proceed(attempt)
    }

    @discardableResult public mutating func send(_ event: EditSessionEvent) throws -> EditSessionDecision {
        switch event {
        case .recipe(let newRecipe):
            guard !snapshot.isFrozen, snapshot.isEditable else { return .ignored }
            guard recipe != newRecipe else { return .none }
            recipe = newRecipe
            editRevision += 1
            return .none
        case .annotations(let newAnnotations):
            guard !snapshot.isFrozen, snapshot.isEditable else { return .ignored }
            guard annotations != newAnnotations else { return .none }
            let previous = contents
            annotations = newAnnotations
            if contents != previous { editRevision += 1 }
            return .none
        case .cropDraft(let rect):
            guard !snapshot.isFrozen, snapshot.isEditable else { return .ignored }
            let normalized = Self.validDraft(rect)
            guard cropDraft != normalized else { return .none }
            cropDraft = normalized
            editRevision += 1
            return .none
        case .transients(let newTransients):
            guard !snapshot.isFrozen else { return .ignored }
            transients = newTransients
            return .none
        case .requestDeparture(let destination):
            guard pendingDeparture == nil else { return .ignored }
            if case .replace(let target) = destination, target == image.id { return .none }
            let dirty = snapshot.isDirty
            pendingDeparture = PendingDeparture(destination: destination, phase: .asking,
                                                approvedEditRevision: nil, attempt: nil)
            return dirty ? .ask : proceedWithPendingDeparture()
        case .cancelDeparture:
            guard let pendingDeparture, pendingDeparture.phase != .saving else { return .ignored }
            self.pendingDeparture = nil
            return .abort
        case .discardAndProceed:
            guard pendingDeparture?.phase == .asking else { return .ignored }
            return proceedWithPendingDeparture()
        case .saveAndProceed:
            guard pendingDeparture?.phase == .asking else { return .ignored }
            return beginSave(isDepartureSave: true)
        case .beginSaveCopy:
            guard !snapshot.isFrozen, snapshot.isEditable else { return .ignored }
            return beginSave(isDepartureSave: false)
        case .saveFinished(let token, let success):
            guard let activeSave, activeSave.token == token,
                  token.imageID == image.id, token.pixelRevision == image.pixelRevision else { return .ignored }
            self.activeSave = nil
            if success { checkpoint = activeSave.contents }
            if activeSave.isDepartureSave {
                guard success else {
                    pendingDeparture = nil
                    return .abort
                }
                return proceedWithPendingDeparture()
            }
            return .none
        case .departureCompleted(let attempt, let replacement):
            guard let pendingDeparture, pendingDeparture.phase == .ready,
                  pendingDeparture.attempt == attempt else { return .ignored }
            guard pendingDeparture.approvedEditRevision == editRevision else {
                self.pendingDeparture?.phase = .asking
                self.pendingDeparture?.approvedEditRevision = nil
                self.pendingDeparture?.attempt = nil
                return .ask
            }
            switch pendingDeparture.destination {
            case .replace(let target):
                guard let replacement, replacement.id == target else { return .ignored }
                self = EditSession(image: replacement)
            case .close, .quit:
                guard replacement == nil else { return .ignored }
                self.pendingDeparture = nil
            }
            return .none
        case .departureFailed(let attempt):
            guard pendingDeparture?.phase == .ready, pendingDeparture?.attempt == attempt else { return .ignored }
            pendingDeparture = nil
            return .abort
        case .sourceChanged(let imageID, let pixelRevision, let change):
            guard image.id == imageID, image.pixelRevision == pixelRevision else { return .ignored }
            switch change {
            case .pixelsChanged: sourceStatus = .pixelsChanged
            case .moved(let location):
                image.location = location
                sourceStatus = .moved
            case .deleted: sourceStatus = .deleted
            case .unmounted: sourceStatus = .unmounted
            }
            return .none
        case .exported:
            return .none
        }
    }
}
