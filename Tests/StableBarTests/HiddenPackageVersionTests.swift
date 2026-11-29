import Darwin
import Foundation
import Testing
@testable import StableBar

/// Sets the hidden flag that `ls -lO` shows, as on version folders iCloud Drive brought over (#961).
private func hide(_ url: URL) throws {
    try #require(chflags(url.path, UInt32(UF_HIDDEN)) == 0)
}

/// The Store lists note 2, installed from it beside note 1 and flagged hidden.
@Test @MainActor func aHiddenVersionIsInstalledAndOffersNoUpdate() async throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    let index = LocalPackageIndex(fixture: fixture)
    let empty = #"{"widgets":[]}"#
    _ = try await index.add(id: "note", kind: "widgets", configuration: empty, name: "Note")
    let old = try fixture.packages.install(fixture.directory.appending(path: "sources/note"), record: PackageInstallRecord(PackageSource.store))
    _ = try await index.add(id: "note", kind: "widgets", configuration: empty, version: "2", name: "Note")
    let new = try fixture.packages.install(fixture.directory.appending(path: "sources/note"), record: PackageInstallRecord(PackageSource.store))
    try hide(new.directory)
    #expect(try fixture.packages.list().map(\.version) == ["1", "2"])
    let store = try fixture.store()
    defer { store.stop() }
    let library = PackageLibrary(store: store, client: PackageStoreClient(packages: fixture.packages, indexURL: index.url))
    defer { library.stopUpdateChecks() }
    await library.loadInstalled()
    await library.loadStore()
    #expect(library.update(for: old.manifest) == nil)
    await library.update(old.manifest)
    #expect(library.error == nil)
    #expect(library.updates.isEmpty)
}

@Test func uninstallingTheLastVisibleVersionKeepsAHiddenOne() throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    let source = fixture.directory.appending(path: "sources/note")
    try fixture.write(#"{"widgets":[]}"#, to: source.appending(path: "config.json"))
    for version in ["1", "2"] {
        try fixture.write(#"{"id":"note","name":"Note","version":"\#(version)","kind":"widgets","entry":"config.json"}"#,
                          to: source.appending(path: "package.json"))
        _ = try fixture.packages.install(source, record: PackageInstallRecord(PackageSource.store))
    }
    try hide(fixture.packages.directory(id: "note", version: "2"))
    try FileManager.default.removeItem(at: fixture.packages.directory(id: "note", version: "1"))
    try fixture.packages.releaseVersion(id: "note", version: "1")
    #expect(try fixture.packages.list().map(\.versionKey) == ["note/2"])
    #expect(try fixture.packages.record(id: "note")?.source == PackageSource.storeID)
}

@Test func namesStartingWithADotAreNotVersions() throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    let source = fixture.directory.appending(path: "sources/note")
    try fixture.write(#"{"widgets":[]}"#, to: source.appending(path: "config.json"))
    try fixture.write(#"{"id":"note","name":"Note","version":"1","kind":"widgets","entry":"config.json"}"#,
                      to: source.appending(path: "package.json"))
    _ = try fixture.packages.install(source, record: PackageInstallRecord(PackageSource.store))
    let folder = fixture.packages.directory.appending(path: "note")
    try FileManager.default.copyItem(at: folder.appending(path: "1"), to: folder.appending(path: ".install-leftover"))
    try fixture.write("", to: folder.appending(path: ".DS_Store"))
    try fixture.write("", to: fixture.packages.directory.appending(path: ".DS_Store"))
    #expect(try fixture.packages.list().map(\.versionKey) == ["note/1"])
    #expect(try fixture.packages.records().keys.sorted() == ["note"])
}
