import Foundation

/// `dropZone`: whether dragging files, images, links or text to the top of the screen opens the drop zone's overlay,
/// its targets in order, how its image target converts, and shelf behavior and defaults.
struct DropZoneConfiguration: Decodable, Equatable, Sendable {
    var enabled = false
    var targets: [DropTarget] = DropTarget.BuiltIn.defaults.map(DropTarget.builtIn)
    var image = DropImageSettings()
    var shelf = DropShelfSettings()

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, targets, image, shelf
    }

    init() {}

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        targets = try values.decodeIfPresent([DropTarget].self, forKey: .targets) ?? DropTarget.BuiltIn.defaults.map(DropTarget.builtIn)
        image = try values.decodeIfPresent(DropImageSettings.self, forKey: .image) ?? DropImageSettings()
        shelf = try values.decodeIfPresent(DropShelfSettings.self, forKey: .shelf) ?? DropShelfSettings()
        let ids = targets.map(\.id)
        guard !targets.isEmpty, Set(ids).count == ids.count else {
            throw DecodingError.dataCorruptedError(forKey: .targets, in: values, debugDescription: "Name each drop target once, with at least one.")
        }
    }
}

/// A slot of the drop zone: one StableBar knows, by name, or a script of your own.
enum DropTarget: Decodable, Equatable, Sendable {
    enum BuiltIn: String, CaseIterable, Decodable, Sendable {
        /// Keeps what's dropped on the shelf, to drag out later.
        case shelf
        /// Copies the files' paths, or the text or link.
        case copy
        /// Converts and shrinks images, without their metadata.
        case image
        /// Opens the share menu.
        case share
        case airDrop
        /// Removes the background from dropped images using Vision.
        case removeBackground
        /// Compresses dropped PDFs to a smaller file size.
        case reducePDF
        /// Extracts text from dropped images or PDFs using Vision OCR.
        case extractText
        /// Compresses dropped videos using AVFoundation.
        case compressVideo
        /// Zips dropped files or folders into an archive.
        case zip

        /// The built-in targets offered when `dropZone.targets` is omitted. Only targets that accept the dragged
        /// payload are shown in the overlay.
        static let defaults: [BuiltIn] = [
            .shelf, .removeBackground, .reducePDF, .extractText, .compressVideo, .image, .zip, .copy, .share, .airDrop,
        ]

        /// Original built-in IDs reserved against object-form scripts; newer built-ins allow legacy custom scripts
        /// with matching IDs to keep decoding unless the same target list also includes the built-in name.
        static let reservedScriptIDs: Set<String> = ["shelf", "copy", "image", "share", "airDrop"]
    }

    case builtIn(BuiltIn)
    case script(DropScript)

    var id: String {
        switch self {
        case let .builtIn(builtIn): builtIn.rawValue
        case let .script(script): script.id
        }
    }

    init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            guard let builtIn = BuiltIn(rawValue: name) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Unknown drop target \(name). Use one of \(BuiltIn.allCases.map(\.rawValue).joined(separator: ", ")), or an object with a command."))
            }
            self = .builtIn(builtIn)
        } else {
            self = .script(try DropScript(from: decoder))
        }
    }
}

/// A drop target that runs `command` with the dropped files' paths as its arguments, `"$@"` in the shell, and in
/// `STABLEBAR_DROP_FILES`, one per line; dropped text or links come in `STABLEBAR_DROP_TEXT`.
struct DropScript: Decodable, Equatable, Sendable {
    let id: String
    let title: String
    var symbol: String?
    let command: String
    /// Uniform type identifiers the files must conform to, such as `public.image`, and extensions they may have
    /// instead; with neither, any drop.
    var types: [String] = []
    var extensions: [String] = []

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, title, symbol, command, types, extensions
    }

    init(id: String, title: String, symbol: String? = nil, command: String, types: [String] = [], extensions: [String] = []) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.command = command
        self.types = types
        self.extensions = extensions
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        symbol = try values.decodeIfPresent(String.self, forKey: .symbol)
        command = try values.decode(String.self, forKey: .command)
        types = try values.decodeIfPresent([String].self, forKey: .types) ?? []
        extensions = (try values.decodeIfPresent([String].self, forKey: .extensions) ?? []).map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        if DropTarget.BuiltIn.reservedScriptIDs.contains(id) {
            throw DecodingError.dataCorruptedError(forKey: .id, in: values, debugDescription: "\(id) names a built-in drop target.")
        }
        guard !id.isEmpty, !command.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .command, in: values, debugDescription: "A drop script needs an id and a command.")
        }
    }
}

/// `dropZone.image`: what the image target makes of a dropped image.
struct DropImageSettings: Decodable, Equatable, Sendable {
    enum Format: String, CaseIterable, Decodable, Sendable {
        case png, jpeg, webp, heic

        var typeIdentifier: String {
            switch self {
            case .png: "public.png"
            case .jpeg: "public.jpeg"
            case .webp: "org.webmproject.webp"
            case .heic: "public.heic"
            }
        }

        var fileExtension: String { self == .jpeg ? "jpg" : rawValue }

        var displayName: String {
            switch self {
            case .png: "PNG"
            case .jpeg: "JPEG"
            case .webp: "WebP"
            case .heic: "HEIC"
            }
        }
    }

    var format = Format.jpeg
    /// From 0.1 to 1, for JPEG, WebP and HEIC.
    var quality = 0.8
    /// The longest side in pixels; larger images shrink to it.
    var maxSize = 2400

    enum CodingKeys: String, CodingKey, CaseIterable {
        case format, quality, maxSize
    }

    init(format: Format = .jpeg, quality: Double = 0.8, maxSize: Int = 2400) {
        self.format = format
        self.quality = quality
        self.maxSize = maxSize
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        format = try values.decodeIfPresent(Format.self, forKey: .format) ?? .jpeg
        quality = try values.decodeIfPresent(Double.self, forKey: .quality) ?? 0.8
        maxSize = try values.decodeIfPresent(Int.self, forKey: .maxSize) ?? 2400
        guard (0.1...1).contains(quality) else {
            throw DecodingError.dataCorruptedError(forKey: .quality, in: values, debugDescription: "quality is 0.1 to 1.")
        }
        guard (16...20_000).contains(maxSize) else {
            throw DecodingError.dataCorruptedError(forKey: .maxSize, in: values, debugDescription: "maxSize is 16 to 20000 pixels.")
        }
    }
}

/// `dropZone.shelf`: shelf behavior and defaults for built-in PDF and video actions.
struct DropShelfSettings: Decodable, Equatable, Sendable {
    enum PDFQuality: String, CaseIterable, Decodable, Sendable {
        case light, balanced, small

        var displayName: String {
            switch self {
            case .light: "Light"
            case .balanced: "Balanced"
            case .small: "Small"
            }
        }

        /// Target resolution in dots per inch for recompressed PDF pages.
        var dpi: CGFloat {
            switch self {
            case .light: 200
            case .balanced: 150
            case .small: 100
            }
        }

        /// JPEG quality used when recompressing PDF pages.
        var jpegQuality: CGFloat {
            switch self {
            case .light: 0.78
            case .balanced: 0.60
            case .small: 0.42
            }
        }
    }

    enum VideoPreset: String, CaseIterable, Decodable, Sendable {
        case hd1080, hd720, hevc

        var displayName: String {
            switch self {
            case .hd1080: "1080p"
            case .hd720: "720p"
            case .hevc: "HEVC"
            }
        }
    }

    var pdfQuality = PDFQuality.balanced
    var videoPreset = VideoPreset.hd1080
    var autoCatchScreenshots = false
    var persistPinned = true
    var autoRemoveAfterDrag = false

    enum CodingKeys: String, CodingKey, CaseIterable {
        case pdfQuality, videoPreset, autoCatchScreenshots, persistPinned, autoRemoveAfterDrag
    }

    init(pdfQuality: PDFQuality = .balanced, videoPreset: VideoPreset = .hd1080,
         autoCatchScreenshots: Bool = false, persistPinned: Bool = true, autoRemoveAfterDrag: Bool = false) {
        self.pdfQuality = pdfQuality
        self.videoPreset = videoPreset
        self.autoCatchScreenshots = autoCatchScreenshots
        self.persistPinned = persistPinned
        self.autoRemoveAfterDrag = autoRemoveAfterDrag
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        pdfQuality = try values.decodeIfPresent(PDFQuality.self, forKey: .pdfQuality) ?? .balanced
        videoPreset = try values.decodeIfPresent(VideoPreset.self, forKey: .videoPreset) ?? .hd1080
        autoCatchScreenshots = try values.decodeIfPresent(Bool.self, forKey: .autoCatchScreenshots) ?? false
        persistPinned = try values.decodeIfPresent(Bool.self, forKey: .persistPinned) ?? true
        autoRemoveAfterDrag = try values.decodeIfPresent(Bool.self, forKey: .autoRemoveAfterDrag) ?? false
    }
}
