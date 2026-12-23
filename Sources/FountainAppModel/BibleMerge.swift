import FountainCore
import Foundation

// Bible merge (plan Q3, step 3b). PURE: the project's current bible and the bibles of the scripts that move into
// it go in, a plan comes out; nothing reads the disk. The plan lists what merged on its own and every conflict the
// author must decide (keep left / keep right / keep both); `apply` produces the merged bible once each is decided.

/// A bible that moves into the project: the one of the companion of `scriptPath`.
public struct BibleIncoming: Sendable, Equatable {
    /// The script's path below the project root (display and identity; not used by the rules).
    public var scriptPath: String
    /// The script's display name ("Static — Ep. 1"): what \"From <script>: …\" says.
    public var scriptName: String
    public var bible: BibleFile
    /// Portrait file name -> fingerprint of its bytes. A portrait missing from the map is unreadable on disk (or
    /// was already moved by an earlier run): the sheet is then merged as if it had no picture.
    public var imageFingerprints: [String: String]

    public init(scriptPath: String, scriptName: String, bible: BibleFile, imageFingerprints: [String: String] = [:]) {
        self.scriptPath = scriptPath
        self.scriptName = scriptName
        self.bible = bible
        self.imageFingerprints = imageFingerprints
    }
}

public enum BibleMergeDecision: String, Sendable, Equatable, CaseIterable {
    case keepLeft, keepRight, keepBoth
}

/// One field two bibles disagree on. `field` is a field key of the sheet's kind, or `BibleMerge.imageField`.
public struct BibleConflict: Sendable, Equatable, Identifiable {
    public struct ID: Hashable, Sendable {
        /// The sheet's id in the RESULT.
        public var sheet: String
        public var field: String
        /// Index of the incoming bible the right side comes from.
        public var source: Int
    }
    public var id: ID
    public var kind: BibleEntryKind
    public var sheetName: String
    public var field: String
    /// What the result holds before any decision: the base's value, else the first incoming bible that has one.
    public var left: String
    /// Nil = the project's own bible; else the script the left value comes from.
    public var leftScript: String?
    public var right: String
    public var rightScript: String
    /// False for the picture: only keep left / keep right.
    public var allowsBoth: Bool { field != BibleMerge.imageField }
}

/// An incoming sheet that matched a sheet of the result only through an alias (\"LA FILLE\" is an alias of MARA).
public struct BibleAliasMatch: Sendable, Equatable, Identifiable {
    public var id: String
    public var incomingName: String
    public var resultName: String
    /// The name both sheets cover.
    public var sharedName: String
    public var scriptName: String
    /// The author asked to keep the incoming sheet as its own sheet.
    public var isSeparate: Bool
}

/// A portrait file to copy into the project's `bible/`.
public struct BiblePortraitCopy: Sendable, Equatable {
    public var fromScript: String
    public var fromName: String
    public var toName: String
}

public struct BibleMergeCounts: Sendable, Equatable {
    /// Matched sheets that brought nothing the result did not have.
    public var identicalSheets = 0
    /// Fields (prose fields and pictures) non-empty on both sides and equal.
    public var identicalFields = 0
    /// Fields empty on one side only: filled from the other.
    public var filledFields = 0
    public var aliasMatches = 0
    public var conflicts = 0
    /// Incoming sheets that matched nothing and were added.
    public var newSheets = 0
    public var resultSheets = 0
}

public enum BibleMergeError: Error, Equatable, Sendable {
    /// `apply` needs a decision for each of these.
    case undecided([BibleConflict.ID])
    /// A decision that does not exist for the conflict (keep both on a picture) or for no conflict at all.
    case invalidDecision(BibleConflict.ID)
    /// The result would hold more sheets than a bible can.
    case overLimit
}

/// The merged bible and the files that go with it.
public struct BibleMerged: Sendable, Equatable {
    public var bible: BibleFile
    /// Portraits to copy into `bible/` of the project.
    public var copies: [BiblePortraitCopy]
    /// Pictures of the base that the result no longer names (a conflict decided for the incoming picture).
    public var removals: [String]
}

public struct BibleMergePlan: Sendable, Equatable {
    public var aliasMatches: [BibleAliasMatch]
    public var conflicts: [BibleConflict]
    public var counts: BibleMergeCounts
    /// Portrait copies that do not depend on a decision (a picture the result did not have).
    public var copies: [BiblePortraitCopy]
    /// More sheets than `maxBibleEntries`: `apply` refuses.
    public var overLimit: Bool

    var slots: [BibleMerge.Slot]
    var incoming: [BibleIncoming]
    var baseExtra: OrderedMap<JSONValue>
    var baseMigrated: [BibleMigrationRecord]
    /// The conflicts without a decision.
    public func undecided(_ decisions: [BibleConflict.ID: BibleMergeDecision]) -> [BibleConflict] {
        conflicts.filter { decisions[$0.id] == nil }
    }

    /// The value the conflict's left side holds once the earlier conflicts of the same field are decided (the
    /// first one's left is the plain left). Undecided earlier conflicts count as keep left.
    public func effectiveLeft(of conflict: BibleConflict, decisions: [BibleConflict.ID: BibleMergeDecision]) -> String {
        guard let slot = slots.first(where: { $0.id == conflict.id.sheet }),
            let chain = slot.chains[conflict.field]
        else { return conflict.left }
        var value = conflict.left
        for candidate in chain.candidates {
            if candidate.source == conflict.id.source { break }
            let id = BibleConflict.ID(sheet: conflict.id.sheet, field: conflict.field, source: candidate.source)
            value = BibleMerge.resolve(value, candidate, decisions[id] ?? .keepLeft, isImage: conflict.field == BibleMerge.imageField)
        }
        return value
    }

    /// What the field holds if `decision` is taken for `conflict` (the mockup's Result line).
    public func preview(of conflict: BibleConflict, _ decision: BibleMergeDecision, decisions: [BibleConflict.ID: BibleMergeDecision]) -> String {
        let candidate = BibleMerge.Candidate(source: conflict.id.source, script: conflict.rightScript, value: conflict.right)
        return BibleMerge.resolve(effectiveLeft(of: conflict, decisions: decisions), candidate, decision, isImage: !conflict.allowsBoth)
    }

    /// The merged bible, once every conflict has a decision.
    public func apply(_ decisions: [BibleConflict.ID: BibleMergeDecision]) -> Result<BibleMerged, BibleMergeError> {
        if overLimit { return .failure(.overLimit) }
        let missing = undecided(decisions).map(\.id)
        if !missing.isEmpty { return .failure(.undecided(missing)) }
        for conflict in conflicts where decisions[conflict.id] == .keepBoth && !conflict.allowsBoth {
            return .failure(.invalidDecision(conflict.id))
        }
        var entries: [BibleEntry] = []
        var copies = copies
        var removals: [String] = []
        for slot in slots {
            var entry = slot.entry
            for field in entry.kind.fields + [BibleMerge.imageField] {
                guard let chain = slot.chains[field], !chain.candidates.isEmpty else { continue }
                var value = chain.first
                for candidate in chain.candidates {
                    let id = BibleConflict.ID(sheet: slot.id, field: field, source: candidate.source)
                    value = BibleMerge.resolve(value, candidate, decisions[id] ?? .keepLeft, isImage: field == BibleMerge.imageField)
                }
                if field == BibleMerge.imageField {
                    let holder = chain.holders[value]
                    entry.image = holder?.name
                    if let holder, let script = holder.script, let from = holder.sourceName, let to = holder.name {
                        copies.append(BiblePortraitCopy(fromScript: script, fromName: from, toName: to))
                    }
                } else if value.isEmpty {
                    entry.fields[field] = nil
                } else {
                    entry.fields[field] = sanitizeBibleField(value)
                }
            }
            if let base = slot.baseImage, base != entry.image { removals.append(base) }
            entries.append(entry)
        }
        return .success(BibleMerged(bible: BibleFile(entries: entries, migrated: baseMigrated, extra: baseExtra), copies: copies, removals: removals))
    }

}

public enum BibleMerge {
    /// The `field` of a conflict about the picture.
    public static let imageField = "image"

    // MARK: Internal model

    struct Candidate: Sendable, Equatable {
        var source: Int
        var script: String
        var value: String
    }

    /// The values of one field of one result sheet, in the order the sources brought them: the first holder's, then
    /// each later value that differs from every earlier one.
    struct Chain: Sendable, Equatable {
        var first: String
        var firstScript: String?
        var candidates: [Candidate] = []
        /// Images only: file name and the script folder it is copied from (nil = already in the project).
        var holders: [String: ImageHolder] = [:]
        var seen: [String] = []
    }

    struct ImageHolder: Sendable, Equatable {
        /// The name the sheet carries when this value wins.
        var name: String?
        /// The incoming script the file comes from; nil when it is already in the project's `bible/`.
        var script: String?
        var sourceName: String?
    }

    struct Slot: Sendable, Equatable {
        var id: String
        var entry: BibleEntry
        /// Index of the incoming bible that added the slot (nil = the base).
        var addedBy: Int?
        var chains: [String: Chain] = [:]
        var baseImage: String?
    }

    static func resolve(_ left: String, _ candidate: Candidate, _ decision: BibleMergeDecision, isImage: Bool) -> String {
        switch decision {
        case .keepLeft: return left
        case .keepRight: return candidate.value
        case .keepBoth:
            if isImage { return left }
            return sanitizeBibleField(left + "\n\n" + "From \(candidate.script): " + candidate.value)
        }
    }

    static func ext(of fileName: String) -> String {
        fileName.split(separator: ".").last.map(String.init) ?? "png"
    }

    /// The comparison of two texts of a field: surrounding whitespace dropped, runs of spaces and tabs inside a
    /// line collapsed to one space (the sanitiser's collapsing, kept per line so paragraphs stay paragraphs).
    public static func normalised(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{A0}" || $0 == "\r" }).joined(separator: " ")
            }
            .joined(separator: "\n")
    }

    /// A valid id (`[A-Za-z0-9_-]{1,80}`) not in `taken`, derived from `id` (deterministic: a plan recomputed after the
    /// author flips a switch must name the same sheets the same way).
    static func freshID(from id: String, avoiding taken: Set<String>) -> String {
        var n = 2
        while true {
            let suffix = "-\(n)"
            let candidate = String(id.prefix(80 - suffix.count)) + suffix
            if !taken.contains(candidate) { return candidate }
            n += 1
        }
    }

    // MARK: Plan

    /// `base`: the project's current bible (may be empty) and the fingerprints of its pictures. `incoming`: the
    /// bibles that move in, in this order. `separate`: alias matches (`BibleAliasMatch.id`) the author keeps as
    /// their own sheets.
    public static func plan(
        base: BibleFile, baseImageFingerprints: [String: String] = [:], incoming: [BibleIncoming],
        separate: Set<String> = []
    ) -> BibleMergePlan {
        var slots: [Slot] = base.entries.map { entry in
            var s = Slot(id: entry.id, entry: entry, addedBy: nil)
            if let image = entry.image, let fingerprint = baseImageFingerprints[image] {
                s.chains[imageField] = Chain(first: fingerprint, firstScript: nil, holders: [fingerprint: ImageHolder(name: image, script: nil, sourceName: nil)], seen: [fingerprint])
                s.baseImage = image
            } else if entry.image != nil {
                // A picture that cannot be read counts as none; the next filled one replaces the reference.
                s.baseImage = entry.image
                s.entry.image = nil
            }
            return s
        }
        var counts = BibleMergeCounts()
        var aliasMatches: [BibleAliasMatch] = []
        var conflicts: [BibleConflict] = []
        var copies: [BiblePortraitCopy] = []

        for (index, source) in incoming.enumerated() {
            var idMap: [String: String] = [:]
            var matched: [(entry: BibleEntry, slot: Int)] = []
            let visible = slots.count
            // Pass 1: which slot each incoming sheet merges into, or the new slot it becomes.
            for entry in source.bible.entries {
                let target = match(entry, in: slots, limit: visible, notBy: index)
                if let target, target.isName || !separate.contains("\(index):\(entry.id)") {
                    idMap[entry.id] = slots[target.slot].id
                    matched.append((entry, target.slot))
                    if !target.isName {
                        counts.aliasMatches += 1
                        aliasMatches.append(BibleAliasMatch(
                            id: "\(index):\(entry.id)", incomingName: entry.name, resultName: slots[target.slot].entry.name,
                            sharedName: target.shared, scriptName: source.scriptName, isSeparate: false))
                    }
                    continue
                }
                if let target {
                    aliasMatches.append(BibleAliasMatch(
                        id: "\(index):\(entry.id)", incomingName: entry.name, resultName: slots[target.slot].entry.name,
                        sharedName: target.shared, scriptName: source.scriptName, isSeparate: true))
                    counts.aliasMatches += 1
                }
                var added = entry
                let taken = Set(slots.map(\.id))
                if taken.contains(entry.id) { added.id = freshID(from: entry.id, avoiding: taken) }
                idMap[entry.id] = added.id
                added.relations = []
                var slot = Slot(id: added.id, entry: added, addedBy: index)
                slot.entry.image = nil
                if let image = entry.image, let fingerprint = source.imageFingerprints[image] {
                    let to = bibleImageName(id: added.id, ext: ext(of: image))
                    slot.entry.image = to
                    copies.append(BiblePortraitCopy(fromScript: source.scriptPath, fromName: image, toName: to))
                    // The picture of a new sheet is its first holder: a later bible's other picture is a conflict.
                    slot.chains[imageField] = Chain(
                        first: fingerprint, firstScript: source.scriptName,
                        holders: [fingerprint: ImageHolder(name: to, script: nil, sourceName: nil)], seen: [fingerprint])
                }
                slots.append(slot)
                counts.newSheets += 1
            }
            // Pass 2: each incoming sheet into its slot (field by field), with its relations' targets remapped.
            for entry in source.bible.entries {
                guard let resultID = idMap[entry.id], let i = slots.firstIndex(where: { $0.id == resultID }) else { continue }
                var changed = slots[i].addedBy == index
                if let hit = matched.first(where: { $0.entry.id == entry.id }) {
                    changed = false
                    mergeSheet(hit.entry, from: source, index: index, into: &slots[hit.slot], counts: &counts, changed: &changed, copies: &copies)
                }
                for relation in entry.relations {
                    let target = idMap[relation.target] ?? relation.target
                    guard target != resultID, !slots[i].entry.relations.contains(where: { $0.target == target }),
                        slots[i].entry.relations.count < maxBibleRelations
                    else { continue }
                    var mapped = relation
                    mapped.target = target
                    slots[i].entry.relations.append(mapped)
                    if slots[i].addedBy != index { changed = true }
                }
                if !changed && slots[i].addedBy != index { counts.identicalSheets += 1 }
            }
        }
        // The conflicts, in the order of the result's sheets.
        for slot in slots {
            for field in slot.entry.kind.fields + [imageField] {
                guard let chain = slot.chains[field] else { continue }
                for candidate in chain.candidates {
                    conflicts.append(BibleConflict(
                        id: .init(sheet: slot.id, field: field, source: candidate.source), kind: slot.entry.kind,
                        sheetName: slot.entry.name, field: field, left: chain.first,
                        leftScript: chain.firstScript ?? slot.addedBy.map { incoming[$0].scriptName },
                        right: candidate.value, rightScript: candidate.script))
                }
            }
        }
        counts.conflicts = conflicts.count
        counts.resultSheets = slots.count
        let plan = BibleMergePlan(
            aliasMatches: aliasMatches, conflicts: conflicts, counts: counts, copies: copies,
            overLimit: slots.count > maxBibleEntries, slots: slots, incoming: incoming, baseExtra: base.extra, baseMigrated: base.migrated)
        return plan
    }

    /// The slot an incoming sheet merges into: the same kind and the same folded name first, else a name or alias both
    /// cover. Slots added by this same incoming bible never match it (two sheets of one bible stay two sheets).
    static func match(_ entry: BibleEntry, in slots: [Slot], limit: Int, notBy index: Int) -> (slot: Int, isName: Bool, shared: String)? {
        let mine = [entry.name] + entry.aliases
        var viaAlias: (Int, String)?
        for i in 0..<limit where slots[i].entry.kind == entry.kind && slots[i].addedBy != index {
            let theirs = [slots[i].entry.name] + slots[i].entry.aliases
            if foldedEquals(entry.name, slots[i].entry.name) { return (i, true, entry.name) }
            if viaAlias == nil, let shared = mine.first(where: { m in theirs.contains { foldedEquals(m, $0) } }) { viaAlias = (i, shared) }
        }
        return viaAlias.map { ($0.0, false, $0.1) }
    }

    static func mergeSheet(
        _ entry: BibleEntry, from source: BibleIncoming, index: Int, into slot: inout Slot, counts: inout BibleMergeCounts,
        changed: inout Bool, copies: inout [BiblePortraitCopy]
    ) {
        for key in slot.entry.kind.fields {
            let incomingText = entry.fields[key] ?? ""
            let current = slot.entry.fields[key] ?? ""
            let l = normalised(current), r = normalised(incomingText)
            if l.isEmpty && r.isEmpty { continue }
            if l.isEmpty {
                slot.entry.fields[key] = sanitizeBibleField(incomingText)
                counts.filledFields += 1
                changed = true
                var chain = slot.chains[key] ?? Chain(first: slot.entry.fields[key] ?? "", firstScript: source.scriptName)
                chain.first = slot.entry.fields[key] ?? ""
                chain.firstScript = source.scriptName
                chain.seen = [r]
                slot.chains[key] = chain
                continue
            }
            var chain = slot.chains[key] ?? Chain(first: current, firstScript: nil, seen: [l])
            // Nothing to bring: the result keeps what it has (not counted: it gained nothing).
            if r.isEmpty { slot.chains[key] = chain; continue }
            // Equal (after the sanitiser's whitespace normalisation) to a value the result already carries: nothing to decide.
            if chain.seen.contains(r) {
                counts.identicalFields += 1
            } else {
                chain.seen.append(r)
                chain.candidates.append(Candidate(source: index, script: source.scriptName, value: incomingText))
                changed = true
            }
            slot.chains[key] = chain
        }

        // Names: every name the incoming sheet covers that the result does not yet is an alias; at most 50.
        for name in [entry.name] + entry.aliases {
            let covered = [slot.entry.name] + slot.entry.aliases
            if covered.contains(where: { foldedEquals($0, name) }) { continue }
            guard slot.entry.aliases.count < maxBibleAliases else { break }
            slot.entry.aliases.append(name)
            changed = true
        }

        // Reading voices: what the result lacks is filled; a voice it already has stays.
        for (provider, voice) in entry.readingVoices.entries where slot.entry.readingVoices[provider] == nil {
            slot.entry.readingVoices[provider] = voice
            changed = true
        }

        // The picture.
        if let image = entry.image, let fingerprint = source.imageFingerprints[image] {
            let to = bibleImageName(id: slot.id, ext: ext(of: image))
            if var chain = slot.chains[imageField] {
                if chain.seen.contains(fingerprint) { counts.identicalFields += 1 } else {
                    chain.seen.append(fingerprint)
                    chain.holders[fingerprint] = ImageHolder(name: to, script: source.scriptPath, sourceName: image)
                    chain.candidates.append(Candidate(source: index, script: source.scriptName, value: fingerprint))
                    changed = true
                }
                slot.chains[imageField] = chain
            } else {
                slot.entry.image = to
                copies.append(BiblePortraitCopy(fromScript: source.scriptPath, fromName: image, toName: to))
                slot.chains[imageField] = Chain(
                    first: fingerprint, firstScript: source.scriptName,
                    holders: [fingerprint: ImageHolder(name: to, script: nil, sourceName: nil)], seen: [fingerprint])
                counts.filledFields += 1
                changed = true
            }
        }
        slot.entry.updatedAt = max(slot.entry.updatedAt, entry.updatedAt)
    }
}
