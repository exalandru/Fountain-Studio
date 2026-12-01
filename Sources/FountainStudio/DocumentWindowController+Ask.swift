import AppKit
import FountainAppModel

/// The ⌘K fallback row (plan step 7): "Ask the universe: <query>" shows the Context tab and runs the ask. It is the author's
/// choice of that row that gets here, never the typing (I7).
extension DocumentWindowController {
    func askUniverse(_ question: String) {
        guard session.isProjectMember else { return }
        session.view = .script
        session.showInspector = true
        session.inspectorTab = .context
        ask.start(question)
    }
}
