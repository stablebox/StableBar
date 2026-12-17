import Foundation
@testable import StableBar
import Testing

@Test func theFileSearchLooksForEveryWordInTheName() {
    #expect(PaletteFileSearch.predicate("report").predicateFormat == #"kMDItemFSName CONTAINS[cd] "report""#)
    #expect(PaletteFileSearch.predicate(" tax  2026 ").predicateFormat
        == #"kMDItemFSName CONTAINS[cd] "tax" AND kMDItemFSName CONTAINS[cd] "2026""#)
}

@Test func theFileSearchLeavesOutTheLibraryAndHiddenFiles() {
    let home = NSHomeDirectory()
    #expect(PaletteFileSearch.isListed(home + "/Documents/Library/notes.txt"))
    #expect(!PaletteFileSearch.isListed(home + "/Library"))
    #expect(!PaletteFileSearch.isListed(home + "/Library/Mail/message.eml"))
    #expect(!PaletteFileSearch.isListed(home + "/.config/settings.json"))
    #expect(!PaletteFileSearch.isListed(home + "/Code/app/.git/HEAD"))
}

@Test func aFoundFileShowsItsFolderWithATildeForHome() {
    #expect(PaletteFileSearch.folder(of: NSHomeDirectory() + "/Documents/Taxes/2026.pdf") == "~/Documents/Taxes")
    #expect(PaletteFileSearch.folder(of: "/Volumes/Backup/photo.jpg") == "/Volumes/Backup")
}
