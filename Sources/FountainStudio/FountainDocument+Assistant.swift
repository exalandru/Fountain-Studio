import FountainAppModel
import FountainCore
import Foundation

/// The assistant's memory of this script (findings, voice analyses, structural repetitions, the last rewrite tone)
/// goes through `updateCompanions` like every other companion change (FORMAT.md: `project.json` > `assistant`).
/// Findings are a cache the assistant recomputes: no undo step is registered for them.
extension FountainDocument {
    /// False when the project is read-only (a newer format): the results are shown, not kept.
    var keepsAssistantMemory: Bool { !companions.isReadOnly }

    /// Applies `change` to the assistant state; false (nothing kept) when the project is read-only.
    @discardableResult
    func updateAssistant(_ change: @escaping (inout AssistantState) -> Void) -> Bool {
        do {
            try updateCompanions({ set in
                var next = set.project.assistant
                change(&next)
                guard next != set.project.assistant else { return [] }
                set.project.assistant = next
                return .project
            })
            return true
        } catch {
            return false
        }
    }
}
