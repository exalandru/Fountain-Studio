import Foundation

// Fountain AST: the single source of truth for every consumer (invariant I4).
// Mirrors src/shared/fountain/ast.ts. All offsets are UTF-16 code-unit offsets into the
// source text, identical to JS string indices and to NSString locations.

public enum ElementKind: String, Sendable, CaseIterable {
    case sceneHeading = "scene_heading"
    case action
    case character
    case dialogue
    case parenthetical
    case lyrics
    case transition
    case centered
    case pageBreak = "page_break"
    case section
    case synopsis
    case note
    case boneyard
}

public enum LineKind: String, Sendable, CaseIterable {
    case sceneHeading = "scene_heading"
    case action
    case character
    case dialogue
    case parenthetical
    case lyrics
    case transition
    case centered
    case pageBreak = "page_break"
    case section
    case synopsis
    case note
    case boneyard
    case empty
    case titlePageKey = "title_page_key"
    case titlePageValue = "title_page_value"

    /// The element kind, or nil for the three lexer-only kinds.
    public var elementKind: ElementKind? {
        switch self {
        case .empty, .titlePageKey, .titlePageValue: return nil
        default: return ElementKind(rawValue: rawValue)
        }
    }
}

/// A run of an element's text, with Fountain emphasis resolved.
public struct InlineSpan: Sendable {
    public var text: String
    public var bold: Bool
    public var italic: Bool
    public var underline: Bool
    /// Absolute offset of the span within the source document (UTF-16).
    public var from: Int
    public var to: Int

    public init(text: String, bold: Bool, italic: Bool, underline: Bool, from: Int, to: Int) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.from = from
        self.to = to
    }
}

public struct SourceRange: Sendable, Equatable {
    public var from: Int
    public var to: Int

    public init(from: Int, to: Int) {
        self.from = from
        self.to = to
    }
}

public struct Element: Sendable {
    /// Content-derived deterministic identifier (FNV-1a over kind, text, forced, occurrence).
    public var id: String
    public var kind: ElementKind
    public var range: SourceRange
    public var line: Int
    public var lineCount: Int
    public var text: String
    public var inline: [InlineSpan]
    public var forced: Bool

    public var character: String?
    public var extensions: String?
    public var dual: Bool?
    public var speaker: String?
    public var depth: Int?
    public var sceneNumber: String?
}

public enum IntExt: String, Sendable, CaseIterable {
    case int = "INT"
    case ext = "EXT"
    case est = "EST"
    case intExt = "INT/EXT"
}

public struct Scene: Sendable {
    public var id: String
    public var number: String
    public var declaredNumber: String?
    /// 1-based ordinal position.
    public var index: Int
    public var heading: String
    public var intExt: IntExt?
    public var location: String
    public var timeOfDay: String?
    public var synopsis: String?
    public var sectionPath: [String]
    public var elements: [Element]
    public var range: SourceRange
    public var line: Int
}

public struct SectionNode: Sendable {
    public var id: String
    public var depth: Int
    public var title: String
    public var synopsis: String?
    public var line: Int
    public var range: SourceRange
    public var children: [SectionNode]
    public var sceneIndexes: [Int]
}

public struct CharacterInfo: Sendable {
    public var name: String
    public var speeches: Int
    public var words: Int
    public var cueLines: [Int]
    public var sceneIndexes: [Int]
}

public struct LocationInfo: Sendable {
    public var name: String
    public var count: Int
    public var mixed: Bool
    public var intExt: Set<IntExt>
    public var lines: [Int]
    public var sceneIndexes: [Int]
}

public enum DiagnosticSeverity: String, Sendable {
    case info
    case warning
}

public enum DiagnosticCode: String, Sendable {
    case unterminatedBoneyard
    case unterminatedNote
    case duplicateSceneNumber
}

public enum DiagnosticParam: Sendable, Equatable {
    case string(String)
    case int(Int)
}

public struct Diagnostic: Sendable {
    public var severity: DiagnosticSeverity
    public var code: DiagnosticCode
    public var params: [String: DiagnosticParam]?
    public var line: Int
    public var range: SourceRange
}

public enum AnnotationKind: String, Sendable {
    case note
    case boneyard
}

/// A `[[ ]]` note or a boneyard block, with its exact position.
public struct Annotation: Sendable {
    public var kind: AnnotationKind
    /// Content without the delimiters.
    public var text: String
    public var range: SourceRange
    public var line: Int
    public var unterminated: Bool
}

extension Annotation: Equatable {
    public static func == (a: Annotation, b: Annotation) -> Bool {
        a.kind == b.kind && exactlyEqual(a.text, b.text) && a.range == b.range && a.line == b.line
            && a.unterminated == b.unterminated
    }
}

public struct TitlePage: Sendable {
    /// Keys normalised to lower case, in first-seen order.
    public var fields: OrderedMap<[String]>
    public var range: SourceRange
    public var lineCount: Int
}

public struct Screenplay: Sendable {
    /// The exact source text this AST was produced from.
    public var source: String
    public var titlePage: TitlePage
    public var elements: [Element]
    public var scenes: [Scene]
    public var sections: [SectionNode]
    public var characters: OrderedMap<CharacterInfo>
    public var locations: OrderedMap<LocationInfo>
    public var annotations: [Annotation]
    public var diagnostics: [Diagnostic]
}

/// Fountain content, not interface text: French and English terms are always both listed.
public let timesOfDay: [String] = [
    "JOUR", "NUIT", "AUBE", "CR\u{C9}PUSCULE", "CREPUSCULE", "MATIN", "SOIR", "APR\u{C8}S-MIDI",
    "APRES-MIDI", "PLUS TARD", "CONTINU", "MIDI", "MINUIT", "PETIT MATIN", "NUIT TOMB\u{C9}E",
    "NUIT TOMBEE", "FIN DE JOURN\u{C9}E", "FIN DE JOURNEE", "DAY", "NIGHT", "DAWN", "DUSK",
    "MORNING", "EVENING", "AFTERNOON", "LATER", "CONTINUOUS", "MOMENTS LATER", "SAME TIME", "NOON",
    "MIDNIGHT",
]

public let titlePageKeys: [String] = [
    "title", "credit", "author", "authors", "source", "notes", "draft date", "date", "contact",
    "copyright", "revision", "version",
]
