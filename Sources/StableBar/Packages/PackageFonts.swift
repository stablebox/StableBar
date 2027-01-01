import AppKit
import CoreText
import os

/// A font file a package brings, for its styles to name.
struct PackageFont: Codable, Hashable, Sendable {
    /// Its path inside the package, without `..`, so it names the same place in a copy of the package.
    let file: String
    /// Text in the font rounds up to a multiple of this many points, at which the pixels of a pixel font stay sharp.
    let sizeStep: Double?

    enum CodingKeys: String, CodingKey, CaseIterable { case file, sizeStep }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        file = try values.decode(String.self, forKey: .file)
        sizeStep = try values.decodeIfPresent(Double.self, forKey: .sizeStep)
        if file.split(separator: "/").contains("..") { throw WidgetPackageError.outsidePackage(file) }
        if let sizeStep, !(1...40).contains(sizeStep) {
            throw DecodingError.dataCorruptedError(forKey: .sizeStep, in: values, debugDescription: "Use a size from 1 to 40 points.")
        }
    }
}

/// The fonts of the packages in use, which only StableBar sees: nothing is installed on the Mac.
enum PackageFonts {
    /// The fonts one package brings, and its folder.
    struct Source: Hashable, Sendable {
        let fonts: [PackageFont]
        let directory: URL
    }

    /// What a style can call a font file's fonts.
    struct Names: Equatable {
        let families: Set<String>
        /// PostScript names, one per face.
        let faces: Set<String>
        var all: Set<String> { families.union(faces) }
    }

    private struct Registered {
        let directory: String
        let changed: Date?
        let names: Names
        var sizeStep: Double?
        /// The bars that draw in it as it is now; none when only a preview does.
        var bars: Set<ObjectIdentifier> = []
    }

    private struct Lookup {
        var steps: [String: Double] = [:]
        var generation = 0
    }

    /// More than a family's usual faces, and room for a font with Chinese or Japanese characters.
    static let maximumCount = 16, maximumBytes = 32_000_000

    private static let files = OSAllocatedUnfairLock(initialState: [URL: Registered]())
    /// What drawing text needs, apart from `files` so it never waits for a font to register.
    private static let lookup = OSAllocatedUnfairLock(initialState: Lookup())

    /// The names of the fonts in `url`. Throws when macOS can't read a font from it, or when one has the name of a font
    /// that comes with macOS: StableBar's own text would take the package's font too.
    static func names(in url: URL, file: String) throws -> Names {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= maximumBytes else {
            throw WidgetPackageError.invalidFont(file)
        }
        let fonts = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? []
        func names(_ attribute: CFString) -> Set<String> {
            Set(fonts.compactMap { CTFontDescriptorCopyAttribute($0, attribute) as? String })
        }
        let found = Names(families: names(kCTFontFamilyNameAttribute), faces: names(kCTFontNameAttribute))
        guard !found.families.isEmpty, !found.faces.isEmpty else { throw WidgetPackageError.invalidFont(file) }
        // Sorted so the error names the same font each time.
        if let taken = found.all.sorted().first(where: comesWithMacOS) { throw WidgetPackageError.systemFont(taken) }
        return found
    }

    /// Whether macOS has a font with `name` as its family or as a face. A style's `fontName` can be either.
    private static func comesWithMacOS(_ name: String) -> Bool {
        name.hasPrefix(".") || [kCTFontFamilyNameAttribute, kCTFontNameAttribute].contains { attribute in
            let descriptor = CTFontDescriptorCreateWithAttributes([attribute: name] as [CFString: Any] as CFDictionary)
            let matches = CTFontDescriptorCreateMatchingFontDescriptors(descriptor, Set([attribute as String]) as CFSet) as? [CTFontDescriptor] ?? []
            return matches.contains { (CTFontDescriptorCopyAttribute($0, kCTFontURLAttribute) as? URL)?.path.hasPrefix("/System/") == true }
        }
    }

    /// Checks that each font is a font file inside `directory`, without making it available.
    static func validate(_ fonts: [PackageFont], in directory: URL) throws {
        for font in fonts { _ = try names(in: packageFile(font.file, inside: directory), file: font.file) }
    }

    /// Makes the fonts of the packages `bar` shows available to styles until StableBar quits, in place of others with
    /// the same names; of two packages in `sources`, the later one's. Text in one that can't be read, such as a file still
    /// in iCloud, uses the system font. Returns whether text has to be drawn again, as the bar didn't draw in one of them
    /// before this or one changed.
    @discardableResult
    static func use(_ sources: [Source], for bar: AnyObject) -> Bool {
        let bar = ObjectIdentifier(bar)
        return files.withLock { files in
            var used: Set<URL> = [], redraws = false
            for source in sources.reversed() {
                for font in source.fonts {
                    guard let url = register(font, in: source.directory, files: &files, unless: { url, _ in used.contains(url) }) else { continue }
                    used.insert(url)
                    redraws = files[url]!.bars.insert(bar).inserted || redraws
                }
            }
            for url in files.keys where !used.contains(url) { files[url]!.bars.remove(bar) }
            return redraws
        }
    }

    /// Makes the fonts of a package that is only previewed available, except one with the name of a font in use, which
    /// the bar may be drawing.
    static func preview(_ source: Source) {
        files.withLock { files in
            for font in source.fonts {
                _ = register(font, in: source.directory, files: &files,
                             unless: { url, known in !known.bars.isEmpty && FileManager.default.fileExists(atPath: url.path) })
            }
        }
    }

    /// Registers `font` and returns its file, unless that changes a font to keep.
    private static func register(_ font: PackageFont, in directory: URL, files: inout [URL: Registered],
                                 unless keeps: (URL, Registered) -> Bool) -> URL? {
        let directory = directory.standardizedFileURL.resolvingSymlinksInPath().path
        guard let url = try? packageFile(font.file, inside: URL(filePath: directory)).resolvingSymlinksInPath() else { return nil }
        let changed = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if var known = files[url], known.changed == changed {
            guard known.sizeStep != font.sizeStep else { return url }
            guard !keeps(url, known) else { return nil }
            known.sizeStep = font.sizeStep
            known.bars = []
            files[url] = known
            publish(files)
            return url
        }
        guard let names = try? names(in: url, file: font.file) else { return nil }
        // Files of one package share their family, such as its regular and bold faces. Of two packages' files with the
        // same names, such as a theme's old and new versions, macOS could draw either.
        let others = files.filter { other, known in
            other == url || !known.names.faces.isDisjoint(with: names.faces)
                || known.directory != directory && !known.names.all.isDisjoint(with: names.all)
        }
        guard !others.contains(where: { $0.key != url && keeps($0.key, $0.value) }) else { return nil }
        for other in others.keys { CTFontManagerUnregisterFontsForURL(other as CFURL, .process, nil) }
        guard makeAvailable(url) else {
            for other in others.keys where !makeAvailable(other) { files[other] = nil }
            publish(files)
            return nil
        }
        for other in others.keys { files[other] = nil }
        files[url] = Registered(directory: directory, changed: changed, names: names, sizeStep: font.sizeStep)
        publish(files)
        return url
    }

    /// Whether macOS now has the fonts in `url`, also when it already had them.
    private static func makeAvailable(_ url: URL) -> Bool {
        var error: Unmanaged<CFError>?
        if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) { return true }
        return error.map { CFErrorGetCode($0.takeRetainedValue()) } == CTFontManagerError.alreadyRegistered.rawValue
    }

    /// Of a family's files with different steps, the largest one counts for its name.
    private static func publish(_ files: [URL: Registered]) {
        var steps: [String: Double] = [:]
        for file in files.values { for name in file.names.all { steps[name] = [steps[name], file.sizeStep].compactMap(\.self).max() } }
        lookup.withLock { [steps] in
            $0.steps = steps
            $0.generation += 1
        }
    }

    /// Changes with the fonts packages bring, for what keeps text drawn in them.
    static var generation: Int { lookup.withLock { $0.generation } }

    /// `size` as text in the font `name` draws it, and the `generation` it's for.
    static func size(_ size: Double, in name: String) -> (size: Double, generation: Int) {
        let (step, generation) = lookup.withLock { ($0.steps[name], $0.generation) }
        return (step.map { max((size / $0).rounded(.up), 1) * $0 } ?? size, generation)
    }
}
