import Foundation

/// Tracks the most recent dictation insertion in the active keyboard document
/// so the user can revert it in one tap without risking deletion of unrelated
/// host-app text.
public struct KeyboardUndoTracker: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let documentIdentifier: UUID
        public let insertedText: String

        public init(documentIdentifier: UUID, insertedText: String) {
            self.documentIdentifier = documentIdentifier
            self.insertedText = insertedText
        }
    }

    public private(set) var pending: Entry?

    public init() {}

    /// Records a newly inserted dictation in `documentIdentifier`. Empty or
    /// whitespace-only insertions are ignored.
    public mutating func recordInsertion(_ text: String, in documentIdentifier: UUID?) {
        guard let documentIdentifier,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            pending = nil
            return
        }
        pending = Entry(documentIdentifier: documentIdentifier, insertedText: text)
    }

    /// Returns `true` when the pending insertion belongs to `documentIdentifier`
    /// and the text immediately before the cursor still matches its suffix.
    public func canUndo(in documentIdentifier: UUID?, contextBeforeInput: String?) -> Bool {
        guard let pending,
              let documentIdentifier,
              pending.documentIdentifier == documentIdentifier else {
            return false
        }
        return contextMatchesPending(contextBeforeInput: contextBeforeInput, insertedText: pending.insertedText)
    }

    /// Consumes the pending entry if it is still verifiable before the cursor
    /// and returns the number of backward deletes needed to remove it.
    public mutating func consumeUndoDeleteCount(
        in documentIdentifier: UUID?,
        contextBeforeInput: String?
    ) -> Int? {
        guard canUndo(in: documentIdentifier, contextBeforeInput: contextBeforeInput),
              let insertedText = pending?.insertedText else {
            pending = nil
            return nil
        }
        pending = nil
        return insertedText.count
    }

    /// Drops any pending undo entry when the user switches documents, types
    /// manually, starts a new dictation, or dismisses the keyboard.
    public mutating func clear() {
        pending = nil
    }

    private func contextMatchesPending(contextBeforeInput: String?, insertedText: String) -> Bool {
        guard let before = contextBeforeInput, !before.isEmpty else {
            return false
        }
        if before.count >= insertedText.count {
            return before.hasSuffix(insertedText)
        }
        // Host apps may truncate `documentContextBeforeInput` to a fixed tail;
        // if every visible character matches the end of `insertedText`, it is
        // still our insertion at the caret.
        return insertedText.hasSuffix(before)
    }
}
