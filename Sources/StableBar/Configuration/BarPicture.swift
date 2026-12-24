import Foundation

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
            path.flatMap { try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date }
        }
    }
}

/// `document` with `change` applied to each path in its `bar.picture`, its screens' and its profiles'.
func mappingPicturePaths(in document: [String: ConfigurationValue],
                         _ change: (String) throws -> String) rethrows -> [String: ConfigurationValue] {
    var document = document
    if case var .object(bar)? = document["bar"], case let .object(picture)? = bar["picture"] {
        bar["picture"] = .object(try picture.mapValues { value in
            guard case let .string(path) = value, !path.hasPrefix("@") else { return value }
            return .string(try change(path))
        })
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

/// Checks that `document`, with its tokens and settings filled in, draws only pictures from `paths`, which files wrote
/// out. A path from a token or a setting has lost the file it's relative to, and could take a package out of its folder.
func validatePicturePaths(in document: [String: ConfigurationValue], from paths: Set<String>) throws {
    guard case let .object(bar)? = document["bar"], let picture = bar["picture"], picture != .null else { return }
    let written = if case let .object(parts) = picture {
        parts.values.allSatisfy { value in
            if case let .string(path) = value { paths.contains(path) } else { true }
        }
    } else {
        false
    }
    guard written else {
        throw CommandFailure(message: "Write the paths of image files out in bar.picture. They can't come from a token or a setting.")
    }
}

/// `document`, read from `file`, with its picture paths absolute. They are relative to `file`, as includes are, and a
/// package's stay inside `package`.
func resolvingPicturePaths(in document: [String: ConfigurationValue], of file: URL, package: URL?) throws -> [String: ConfigurationValue] {
    try mappingPicturePaths(in: document) { path in
        if package != nil, path.hasPrefix("/") || path.hasPrefix("~") { throw WidgetPackageError.outsidePackage(path) }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, relativeTo: file.deletingLastPathComponent()).standardizedFileURL
        if let package { try validatePackagePath(url, inside: package) }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw package == nil ? CommandFailure(message: "bar.picture names a file that doesn't exist: \(url.path).") : WidgetPackageError.missingFile(path)
        }
        return url.path
    }
}
