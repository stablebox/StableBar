import Foundation

/// An app on this Mac that a description names. A model may not know it, and then writes for another one.
struct NamedApp: Equatable {
    let name: String
    let bundleID: String
    /// The classes of its AppleScript dictionary with their properties, one a line. Empty when it has none.
    let classes: [String]

    var summary: String {
        "On this Mac, \(name) is an app with the bundle ID \(bundleID). " + (classes.isEmpty ? "It offers nothing to AppleScript."
            : "Its AppleScript dictionary has these classes and properties:\n\(classes.joined(separator: "\n"))")
    }
}

/// The apps in `folders` whose name is in `text`. Those of macOS are left out, since models know them.
func namedApps(in text: String, folders: [URL] = [URL(filePath: "/Applications"), URL.homeDirectory.appending(path: "Applications")]) throws -> [NamedApp] {
    try folders.filter { FileManager.default.fileExists(atPath: $0.path) }.flatMap { folder in
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "app" }
    }.compactMap { app in
        let name = app.deletingPathExtension().lastPathComponent
        let word = #"(?<!\w)\#(NSRegularExpression.escapedPattern(for: name))(?!\w)"#
        guard text.range(of: word, options: [.regularExpression, .caseInsensitive]) != nil,
              let bundle = Bundle(url: app), let id = bundle.bundleIdentifier else { return nil }
        let dictionary = (bundle.object(forInfoDictionaryKey: "OSAScriptingDefinition") as? String)
            .flatMap { bundle.resourceURL?.appending(path: $0) }.flatMap { try? XMLDocument(contentsOf: $0) }
        let classes = try dictionary?.nodes(forXPath: "//class | //class-extension").compactMap { $0 as? XMLElement }.map { node in
            func names(_ kind: String, _ attribute: String) -> [String] {
                node.elements(forName: kind).compactMap { $0.attribute(forName: attribute)?.stringValue }
            }
            let title = (node.attribute(forName: "name") ?? node.attribute(forName: "extends"))?.stringValue ?? ""
            return "\(title): \((names("property", "name") + names("element", "type").map { "elements of \($0)" }).joined(separator: ", "))"
        }
        return NamedApp(name: name, bundleID: id, classes: classes ?? [])
    }
}
