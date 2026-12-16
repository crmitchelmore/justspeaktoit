import Foundation
import SpeakCore

/// Read again from the proxy immediately before editing, submitting or
/// continuing. A text-change notification alone can arrive too late.
struct KeyboardFieldTraits: Equatable {
    let document: UUID
    let offersSend: Bool
    let hasText: Bool

    func addresses(_ other: Self) -> Bool {
        document == other.document && offersSend == other.offersSend
    }
}

/// A tap authorises one boundary, for exactly one field. The host controls
/// what Return does. Never retry it or treat a newline as a sent message.
@MainActor
final class KeyboardPartDelivery {
    enum Step: Equatable {
        case wait, requestSend, resume, stop
    }

    private let target: KeyboardFieldTraits
    private let start: KeyboardDocumentReads
    private var submitted = false
    private var complete = false
    private var task: Task<Void, Never>?

    static func accepts(_ target: KeyboardFieldTraits?, start: KeyboardDocumentReads?) -> Bool {
        guard let target, let start, !start.isSecureField, start.documentIdentifier == target.document,
              start.selected?.isEmpty != false else { return false }
        return !target.offersSend || !target.hasText || !Self.isEmpty(start)
    }

    init?(target: KeyboardFieldTraits, start: KeyboardDocumentReads) {
        guard Self.accepts(target, start: start) else { return nil }
        self.target = target
        self.start = start
    }

    var offersSend: Bool { target.offersSend }

    func cancel() {
        complete = true
        task?.cancel()
        task = nil
    }

    /// A delayed proxy notification must never submit a subsequent field.
    func deliver(
        inserted: String, field: @escaping () -> KeyboardFieldTraits?, reads: @escaping () -> KeyboardDocumentReads?,
        submit: @escaping () -> Void, onFinish: @escaping (Bool) -> Void
    ) {
        guard task == nil, !complete else { return }
        task = Task { [weak self] in
            for _ in 0..<24 {
                guard !Task.isCancelled, let self else { return }
                guard let current = field(), current.addresses(self.target) else { onFinish(false); return }
                switch self.next(inserted: inserted, field: current, reads: reads()) {
                case .wait: break
                case .requestSend: submit()
                case .resume: onFinish(true); return
                case .stop: onFinish(false); return
                }
                try? await Task.sleep(for: .milliseconds(35))
            }
            if !Task.isCancelled { onFinish(false) }
        }
    }

    /// Wait briefly for asynchronous document proxy updates. Resumption after
    /// Send requires a cleared field, even when the app advertises Send.
    func next(
        inserted: String, field: KeyboardFieldTraits?, reads: KeyboardDocumentReads?
    ) -> Step {
        guard !complete, let field, field.addresses(target), let reads, !reads.isSecureField,
              reads.documentIdentifier == target.document, reads.selected?.isEmpty != false,
              !inserted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return finish(.stop)
        }
        if submitted {
            if Self.isEmpty(reads) { return field.hasText ? .wait : finish(.resume) }
            return didInsert(inserted, into: reads) ? .wait : finish(.stop)
        }
        if reads == start { return .wait }
        guard field.hasText, didInsert(inserted, into: reads) else { return finish(.stop) }
        guard offersSend else { return finish(.resume) }
        submitted = true
        return .requestSend
    }

    static func isEmpty(_ reads: KeyboardDocumentReads) -> Bool {
        reads.before?.isEmpty != false && reads.after?.isEmpty != false && reads.selected?.isEmpty != false
    }

    private func didInsert(_ text: String, into reads: KeyboardDocumentReads) -> Bool {
        guard let before = reads.before, !before.isEmpty,
              KeyboardDocumentSession.Snapshot.scalarExact(reads.after, start.after) else { return false }
        let expected = (start.before ?? "") + text
        // Host fields may expose only a suffix of the preceding text. Reject
        // ambiguous matches on a single trailing punctuation character.
        let minimum = max(start.before?.count ?? 0, min(16, expected.count))
        return before.count >= minimum && expected.utf8.suffix(before.utf8.count).elementsEqual(before.utf8)
    }

    private func finish(_ step: Step) -> Step {
        complete = true
        return step
    }
}

/// Use a single snapshot for corrections and the submit check. A password
/// field's text is never inspected.
struct KeyboardProxyReader {
    let before: () -> String?
    let selected: () -> String?
    let after: () -> String?

    func reads(document: UUID?, secure: Bool) -> KeyboardDocumentReads? {
        guard let document else { return nil }
        return KeyboardDocumentReads(
            documentIdentifier: document, isSecureField: secure,
            before: secure ? nil : before(), selected: secure ? nil : selected(), after: secure ? nil : after()
        )
    }
}
