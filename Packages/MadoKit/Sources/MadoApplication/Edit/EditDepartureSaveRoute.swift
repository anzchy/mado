import Foundation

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

/// Which save the departure alert's 「保存副本」 runs for the unsaved parts (#1065).
public enum EditDepartureSaveRoute: Equatable, Sendable {
    /// Nothing is unsaved: the departure needs no save.
    case nothing
    /// The viewer's ⌘S Save Copy of the EditRecipe (#1061).
    case editedCopy
    /// Annotate Mode's ⌘S annotated copy (#690).
    case annotatedCopy
    /// No single save writes all of these parts together yet; the departure stays and keeps them.
    case unsupported

    public init(unsaved: EditSessionUnsavedParts) {
        switch unsaved {
        case []: self = .nothing
        case .recipe: self = .editedCopy
        case .annotations: self = .annotatedCopy
        default: self = .unsupported
        }
    }
}
