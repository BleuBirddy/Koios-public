import Foundation

/// A folder in the Koios library.
///
/// Folders exist only in Koios's index (`folders.json`). Book files never move
/// on disk, so moving a book between folders can't touch its file, reading
/// position or settings, which are all keyed by the book's ID.
struct Folder: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    /// The folder this one sits in. Nil = top level of the library.
    var parentID: UUID?
    let createdAt: Date
}
