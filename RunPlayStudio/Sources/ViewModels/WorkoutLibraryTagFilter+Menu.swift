import Foundation
import RunPlayCore
import SwiftUI

/// The All Runs Tags filter's Match Any Selected and Match All Selected
/// submenus. Each lists every tag as a checkable row. Tags are multi-select:
/// a submenu checks the tags the filter selects under its match mode, and
/// choosing a row adds or removes that tag.
extension WorkoutLibraryTagFilter {
    /// Whether the `match` submenu checks `tagID`: the filter selects that
    /// tag under that match mode. The other submenu leaves it unchecked.
    func selects(_ tagID: UUID, match: WorkoutLibraryTagMatchMode) -> Bool {
        if case .selected(let ids, let mode) = self {
            return mode == match && ids.contains(tagID)
        }
        return false
    }

    /// The filter after choosing `tagID` in the `match` submenu.
    ///
    /// Under the same match mode the choice adds or removes the tag, and
    /// removing the last one clears the tag restriction. After Any Tags,
    /// Untagged Only, or a selection under the other match mode, the
    /// selection restarts with this tag alone.
    func togglingTag(_ tagID: UUID, match: WorkoutLibraryTagMatchMode) -> WorkoutLibraryTagFilter {
        switch self {
        case .selected(let ids, let mode) where mode == match:
            var next = ids
            if next.contains(tagID) {
                next.remove(tagID)
            } else {
                next.insert(tagID)
            }
            return next.isEmpty ? .anyTags : .selected(tagIDs: next, match: match)
        default:
            return .selected(tagIDs: [tagID], match: match)
        }
    }

    /// The check mark on `tagID`'s row in the `match` submenu, as the binding
    /// of the row's `Toggle`: on while `filter()` selects the tag under that
    /// match mode.
    ///
    /// Both writes take effect. Choosing an unchecked row writes `true`,
    /// which adds the tag; choosing a checked row writes `false`, which
    /// removes it. A write that matches the current mark changes nothing.
    /// The closures are main-actor isolated because `Binding` takes
    /// `@Sendable` accessors.
    static func menuCheck(
        for tagID: UUID,
        match: WorkoutLibraryTagMatchMode,
        filter: @escaping @MainActor () -> WorkoutLibraryTagFilter,
        setFilter: @escaping @MainActor (WorkoutLibraryTagFilter) -> Void
    ) -> Binding<Bool> {
        Binding(
            get: { filter().selects(tagID, match: match) },
            set: { isOn in
                let current = filter()
                guard isOn != current.selects(tagID, match: match) else { return }
                setFilter(current.togglingTag(tagID, match: match))
            }
        )
    }
}

/// The All Runs search field shows the selected tags as search tokens.
extension WorkoutLibraryTagFilter {
    /// The tags to show as tokens: the tags the filter selects, in the
    /// library's tag order. Any Tags and Untagged Only have no token.
    func tokenTags(from tags: [WorkoutTag]) -> [WorkoutTag] {
        guard case .selected(let ids, _) = self else { return [] }
        return tags.filter { ids.contains($0.id) }
    }

    /// The tags the search field offers as new tokens: all that are not
    /// tokens yet.
    func suggestedTokenTags(from tags: [WorkoutTag]) -> [WorkoutTag] {
        guard case .selected(let ids, _) = self else { return tags }
        return tags.filter { !ids.contains($0.id) }
    }

    /// The filter after the search field's tokens became `tokens`.
    ///
    /// Tokens keep the match mode of a tag selection, and start a new
    /// selection with Match Any. Removing the last token ends the tag
    /// selection; without one, Untagged Only stays as it is.
    func settingTokenTags(_ tokens: [WorkoutTag]) -> WorkoutLibraryTagFilter {
        let ids = Set(tokens.map(\.id))
        guard !ids.isEmpty else {
            if case .selected = self { return .anyTags }
            return self
        }
        if case .selected(_, let match) = self {
            return .selected(tagIDs: ids, match: match)
        }
        return .selected(tagIDs: ids, match: .any)
    }
}
