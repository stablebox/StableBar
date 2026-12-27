import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture behind the bar's widgets, as the paths of its image files. Its halves meet around the notch, around the
/// widgets in the middle of a bar without one, or else in the middle of the bar.
struct BarPicture: Decodable, Hashable, Sendable {
    /// The half left of the middle, whose right edge meets it.
    var left: String?
    /// Repeated between the halves, under the notch or behind the widgets in the middle.
    var middle: String?
    /// The half right of the middle, whose left edge meets it.
    var right: String?
    /// Where the picture ends beside the left widgets, and mirrored beside the right ones. Without it, the picture
    /// runs behind them.
    var bank: String?
    /// When its files last changed, so a reload after one did shows the new image.
    private var changed: [Date?] = []

    enum CodingKeys: String, CodingKey, CaseIterable { case left, middle, right, bank }

    init(left: String? = nil, middle: String? = nil, right: String? = nil, bank: String? = nil) {
        (self.left, self.middle, self.right, self.bank) = (left, middle, right, bank)
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        left = try values.decodeIfPresent(String.self, forKey: .left)
        middle = try values.decodeIfPresent(String.self, forKey: .middle)
        right = try values.decodeIfPresent(String.self, forKey: .right)
        bank = try values.decodeIfPresent(String.self, forKey: .bank)
        changed = [left, middle, right, bank].map { path in
            // A link has a date of its own, which stays when the file it leads to changes.
            path.flatMap { try? FileManager.default.attributesOfItem(atPath: ($0 as NSString).resolvingSymlinksInPath)[.modificationDate] as? Date }
        }
    }
}

extension Configuration {
    /// The picture of the bar on each kind of screen.
    var pictures: [BarPicture?] { ScreenKind.allCases.map { bar(on: $0).picture } }
}

/// `document` with `change` applied to each path in its `bar.picture`, its screens' and its profiles'. Properties this
/// release doesn't know stay as they are, for the decoder to refuse or to skip.
func mappingPicturePaths(in document: [String: ConfigurationValue],
                         _ change: (String) throws -> String) rethrows -> [String: ConfigurationValue] {
    var document = document
    if case var .object(bar)? = document["bar"], case var .object(picture)? = bar["picture"] {
        for part in BarPicture.CodingKeys.allCases {
            guard case let .string(path)? = picture[part.rawValue] else { continue }
            picture[part.rawValue] = .string(try change(path))
        }
        bar["picture"] = .object(picture)
        document["bar"] = .object(bar)
    }
    if case let .object(screens)? = document["screens"] {
        document["screens"] = .object(try screens.mapValues { screen in
            guard case let .object(screen) = screen else { return screen }
            return .object(try mappingPicturePaths(in: screen, change))
        })
    }
    if case let .array(profiles)? = document["profiles"] {
        document["profiles"] = .array(try profiles.map { profile in
            guard case var .object(profile) = profile, case let .object(configuration)? = profile["configuration"] else { return profile }
            profile["configuration"] = .object(try mappingPicturePaths(in: configuration, change))
            return .object(profile)
        })
    }
    return document
}

private let pictureReference = CommandFailure(message: "Write the paths of image files out in bar.picture. They can't come from a token or a setting.")

/// Checks that `document`, which is `written` with its tokens filled in, draws the picture that was written. A path from
/// a token has lost the file it's relative to, and could take a package out of its folder.
func validatePicture(in document: [String: ConfigurationValue], written: [String: ConfigurationValue]) throws {
    func paths(in document: [String: ConfigurationValue]) -> [String: ConfigurationValue] {
        guard case let .object(bar)? = document["bar"], case let .object(picture)? = bar["picture"] else { return [:] }
        return picture.filter { BarPicture.CodingKeys(rawValue: $0.key) != nil }
    }
    guard paths(in: document) == paths(in: written) else { throw pictureReference }
}

/// The types of image macOS can decode, which leave out SVG.
private let imageTypes = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])

/// `document`, read from `file`, with its picture paths absolute. They are relative to `file`, as includes are, and a
/// package's stay inside `package`.
func resolvingPicturePaths(in document: [String: ConfigurationValue], of file: URL, package: URL?) throws -> [String: ConfigurationValue] {
    try mappingPicturePaths(in: document) { path in
        guard !path.hasPrefix("@") else { throw pictureReference }
        if package != nil, path.hasPrefix("/") || path.hasPrefix("~") { throw WidgetPackageError.outsidePackage(path) }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, relativeTo: file.deletingLastPathComponent()).standardizedFileURL
        if let package { try validatePackagePath(url, inside: package) }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw package == nil ? CommandFailure(message: "bar.picture names a file that doesn't exist: \(url.path).") : WidgetPackageError.missingFile(path)
        }
        // Its type comes from its name, so nothing reads the file, which can still be in iCloud.
        let type = try url.resolvingSymlinksInPath().resourceValues(forKeys: [.contentTypeKey]).contentType
        guard let type, imageTypes.contains(type.identifier) else {
            throw CommandFailure(message: "bar.picture names a file that isn't an image StableBar can draw: \(package == nil ? url.path : path).")
        }
        return url.path
    }
}
