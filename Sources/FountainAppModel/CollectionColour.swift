import Foundation

/// The colour of a collection (plan step 4): a pure function of the collection's place in the project's membership
/// order, over a fixed palette taken from the mockup tokens. Nothing is stored: no manifest field names a colour in this
/// step (a user-chosen colour would be a later decision). This is the ONE function every surface uses (navigator block,
/// project popover, Welcome, migration sheet).
///
/// - Scripts at the root of the project (no collection) use `main` (`--col-main`).
/// - The collections, in the membership order (the order the popover and the Welcome list them: first appearance among
///   the members), take `palette[i % palette.count]`: no two collections share a colour until there are more of them
///   than the palette holds, and then it wraps. A hash over a palette this small collided as soon as a few collections
///   existed, so the colour follows the order instead. (Consequence: a collection that is inserted before another one
///   by the membership order shifts the colours after it.)
public enum CollectionPalette {
    /// `--col-main` of the mockup: the root scripts' colour.
    public static let main: UInt32 = 0xA78BFA
    /// Teal (`--col-spin`) first, then the other mockup tokens (accent, live, warn, the avatar pink, down); the
    /// violet is the root's and is not repeated.
    public static let palette: [UInt32] = [0x2DD4BF, 0x5EB8FF, 0x4ADE80, 0xFBBF24, 0xF472B6, 0xF87171]

    /// The collection folders of a membership, in order of first appearance (the root, nil, is not a collection).
    public static func order(of collections: some Sequence<String?>) -> [String] {
        var seen: [String] = []
        for case let name? in collections where !seen.contains(name) { seen.append(name) }
        return seen
    }

    /// RGB (0xRRGGBB) of `collection` among `order` (see `order(of:)`); nil = the project's root. A collection that is
    /// not in `order` gets the root's colour (it is not part of the membership).
    public static func rgb(of collection: String?, in order: [String]) -> UInt32 {
        guard let collection, let index = order.firstIndex(of: collection) else { return main }
        return rgb(at: index)
    }

    /// RGB of the collection at `index` of the membership order.
    public static func rgb(at index: Int) -> UInt32 {
        palette[((index % palette.count) + palette.count) % palette.count]
    }
}
