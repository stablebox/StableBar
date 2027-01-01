import AppKit
import os
import SwiftUI

/// The font of a style, the same one wherever its text is measured, drawn by SwiftUI or drawn by Core Text.
enum WidgetFont {
    private struct Key: Hashable {
        let name: String
        let size: Double
        let weight: String
        /// A package's font can be replaced by another with its name.
        let generation: Int
    }

    private static let cache = OSAllocatedUnfairLock(uncheckedState: [Key: NSFont]())

    static func font(name: String, size: Double, weight: String) -> Font {
        if let installed = installed(name: name, size: size, weight: weight) { return Font(installed) }
        return .system(size: size, weight: fontWeights.first { $0.name == weight }?.weight ?? .regular)
    }

    /// The face of `name`'s family with `weight`, as slanted and as wide as `name` itself, which can be a family or one
    /// of its faces. Nil for `system` and for a font that isn't installed, which draw in the system font.
    static func installed(name: String, size: Double, weight: String) -> NSFont? {
        guard name != "system" else { return nil }
        let (size, generation) = PackageFonts.size(size, in: name)
        let key = Key(name: name, size: size, weight: weight, generation: generation)
        if let cached = cache.withLockUnchecked({ $0[key] }) { return cached }
        // A missing font isn't cached, so text takes it once it's installed.
        guard let named = NSFont(name: name, size: size) else { return nil }
        let own = named.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        var traits: [NSFontDescriptor.TraitKey: Any] = [.weight: RollingFontSpec.nsWeight(weight), .slant: own?[.slant] ?? 0]
        traits[.width] = own?[.width]
        // Added to the named face's own descriptor, which names that face, a weight changes nothing.
        let font = named.familyName.flatMap {
            NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: $0, .traits: traits]), size: size)
        } ?? named
        cache.withLockUnchecked {
            if $0.count >= 64 { $0.removeAll(keepingCapacity: true) }
            $0[key] = font
        }
        return font
    }
}
