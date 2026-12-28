import AppKit

/// Something the shelf can do with what's on it, as its menus and the command palette both list it.
struct DropShelfCommand: Identifiable {
    /// Commands of one group sit together, apart from the next group's.
    enum Group {
        case transform, file, script, share, keep
    }

    struct Submenu: Hashable {
        let title: String
        let symbol: String
    }

    let id: String
    /// Says all it does, also outside `submenu`.
    var title: String
    let symbol: String
    let group: Group
    /// The submenu the shelf's own menus put it in.
    var submenu: Submenu?
    /// Its title in `submenu`, whose own title says the rest.
    var menuTitle: String?
    /// Whether a divider comes before it in `submenu`.
    var startsSection = false
    var isDestructive = false
    /// Whether its progress, the field it asks with or its share menu shows on the shelf, which opens first when the
    /// command is chosen elsewhere.
    var needsShelf = false
    let run: @MainActor () -> Void
}

/// What the shelf can do with one item, or with several at once.
@MainActor
enum DropShelfCommands {
    /// The commands that also change something where they're chosen, such as the check on a copied row.
    enum ID {
        static let quickLook = "quickLook", open = "open", copy = "copy", copyPath = "copyPath", reveal = "reveal"
        static let pin = "pin", remove = "remove", cancel = "cancel", showOnShelf = "showOnShelf"
        static let zip = "zip", mergePDFs = "mergePDFs", imagesToPDF = "imagesToPDF"
    }

    private static var shelf: DropShelfStore { .shared }
    private static var zone: DropZone { .shared }
    private static var runner: DropShelfActionRunner { .shared }

    // MARK: One item

    /// Everything `item` offers, in order; only canceling while an action runs on it.
    static func commands(for item: ShelfItem) -> [DropShelfCommand] {
        if let cancel = canceling(item) { return [cancel] }
        return transforms(of: item) + fileCommands(for: item) + scripts(for: [item], itemID: item.id) + sharing(item) + keeping(item)
    }

    /// The command a row offers on its own while the pointer is over it.
    static func primary(for item: ShelfItem) -> DropShelfCommand? {
        if let url = item.fileURL {
            if item.isImage { return removeBackground(of: item, url) }
            if item.isPDF { return reducePDF(item, url, quality: zone.configuration.shelf.pdfQuality) }
            if item.isVideo { return compressVideo(item, url, preset: zone.configuration.shelf.videoPreset) }
            return item.isZip ? unzip(item, url) : nil
        }
        if let link = item.linkURL { return cleanTracking(of: item, link) }
        return item.textValue.map { saveText($0, of: item, as: "txt", symbol: "doc.text") }
    }

    /// Stops the action running on `item`, if any.
    private static func canceling(_ item: ShelfItem) -> DropShelfCommand? {
        let runner = runner
        guard runner.runningItems[item.id] != nil else { return nil }
        return DropShelfCommand(id: ID.cancel, title: "Cancel Action", symbol: "xmark.circle", group: .transform) {
            runner.cancel(itemID: item.id)
        }
    }

    /// The few the command palette offers for `item`: the one its row does, and what's done with it as it is. The rest
    /// stay on the shelf, which the first one opens at `item`, and aren't made here: the palette lists every item each
    /// time it opens, and finding out what fits a long text or the scripts takes too long for that.
    static func paletteCommands(for item: ShelfItem) -> [DropShelfCommand] {
        let runner = runner
        let show = DropShelfCommand(id: ID.showOnShelf, title: "Show on Shelf", symbol: "tray.full", group: .file, needsShelf: true) {
            runner.shownItem = .init(item.id)
        }
        if let cancel = canceling(item) { return [show, cancel] }
        var main = primary(for: item)
        // The only one of its submenu here, at the quality or size the configuration sets.
        if let title = main?.submenu?.title { main?.title = title }
        let kept: Set = [ID.quickLook, ID.reveal, ID.copy, ID.copyPath, ID.pin, ID.remove]
        return [show] + [main].compactMap(\.self)
            + (fileCommands(for: item) + sharing(item) + keeping(item)).filter { kept.contains($0.id) }
    }

    /// A command that makes something new from `item`, with its progress on the item's row.
    private static func transform(_ id: String, _ title: String, _ symbol: String, of item: ShelfItem, status: String,
                                  copiesText: Bool = false,
                                  operation: @escaping @MainActor () async throws -> ShelfActionOutput) -> DropShelfCommand {
        let runner = runner
        return DropShelfCommand(id: id, title: title, symbol: symbol, group: .transform, needsShelf: true) {
            runner.run(itemID: item.id, status: status, copyTextResult: copiesText, operation: operation)
        }
    }

    private static func transforms(of item: ShelfItem) -> [DropShelfCommand] {
        if let url = item.fileURL {
            if item.isImage { return imageTransforms(of: item, url) }
            if item.isPDF { return pdfTransforms(of: item, url) }
            if item.isVideo { return videoTransforms(of: item, url) }
            return item.isZip ? [unzip(item, url)] : []
        }
        if let link = item.linkURL { return linkTransforms(of: item, link) }
        return item.textValue.map { textTransforms(of: item, $0) } ?? []
    }

    private static func unzip(_ item: ShelfItem, _ url: URL) -> DropShelfCommand {
        let folder = shelf.folder
        return transform("unzip", "Unzip", "archivebox", of: item, status: "Extracting archive…") {
            try await DropShelfActions.unzipFile(url, into: folder)
        }
    }

    private static func removeBackground(of item: ShelfItem, _ url: URL) -> DropShelfCommand {
        let folder = shelf.folder
        return transform("removeBackground", "Remove Background", "wand.and.stars", of: item, status: "Removing background…") {
            try await DropShelfActions.removeBackground(file: url, into: folder)
        }
    }

    private static func imageTransforms(of item: ShelfItem, _ url: URL) -> [DropShelfCommand] {
        let folder = shelf.folder, settings = zone.configuration.image
        let submenu = DropShelfCommand.Submenu(title: "Convert & Resize", symbol: "photo.badge.arrow.down")
        func resize(_ id: String, _ title: String, maxSize: Int? = nil, scale: Double? = nil) -> DropShelfCommand {
            var command = transform("resize:\(id)", title, submenu.symbol, of: item, status: title.replacing("Resize", with: "Resizing") + "…") {
                try await DropShelfActions.convertImage(file: url, format: settings.format, quality: settings.quality,
                                                        maxSize: maxSize, scale: scale, into: folder)
            }
            command.submenu = submenu
            return command
        }
        var commands = [removeBackground(of: item, url), extractText(of: item, url)]
        commands += DropImageSettings.Format.allCases.filter(DropImageConverter.canWrite).map { format in
            var command = transform("convert:\(format.rawValue)", "Convert to \(format.displayName)", submenu.symbol, of: item,
                                    status: "Saving as \(format.displayName)…") {
                try await DropShelfActions.convertImage(file: url, format: format, quality: settings.quality, into: folder)
            }
            command.submenu = submenu
            return command
        }
        var widest = resize("1920", "Resize to 1920 px", maxSize: 1920)
        widest.startsSection = true
        commands += [
            widest,
            resize("1080", "Resize to 1080 px", maxSize: 1080),
            resize("half", "Resize 50%", scale: 0.5),
            transform("stripMetadata", "Strip Metadata (EXIF/GPS)", "eye.slash", of: item, status: "Stripping metadata…") {
                try await DropShelfActions.stripImageMetadata(file: url, into: folder)
            },
            transform("rotate", "Rotate 90° Right", "rotate.right", of: item, status: "Rotating image…") {
                try await DropShelfActions.rotateImage(file: url, clockwise: true, into: folder)
            },
            transform("saveAsPDF", "Save as PDF", "doc.richtext", of: item, status: "Creating PDF…") {
                try await DropShelfActions.imagesToPDF(files: [url], into: folder)
            },
            transform("scanCode", "Scan QR / Barcode", "qrcode.viewfinder", of: item, status: "Scanning QR code…", copiesText: true) {
                try await DropShelfActions.scanBarcodes(file: url)
            },
        ]
        return commands
    }

    private static func reducePDF(_ item: ShelfItem, _ url: URL, quality: DropShelfSettings.PDFQuality) -> DropShelfCommand {
        let folder = shelf.folder, symbol = "arrow.down.right.and.arrow.up.left"
        var command = transform("reducePDF:\(quality.rawValue)", "Reduce PDF Size (\(quality.displayName))", symbol, of: item,
                                status: "Reducing PDF size…") {
            try await DropShelfActions.reducePDFSize(file: url, quality: quality, into: folder)
        }
        command.submenu = .init(title: "Reduce PDF Size", symbol: symbol)
        command.menuTitle = "\(quality.displayName) (\(Int(quality.dpi)) DPI)"
        return command
    }

    private static func pdfTransforms(of item: ShelfItem, _ url: URL) -> [DropShelfCommand] {
        let folder = shelf.folder
        var commands = DropShelfSettings.PDFQuality.allCases.map { reducePDF(item, url, quality: $0) }
        commands += [
            extractText(of: item, url),
            transform("exportPages", "Export Pages as PNG", "photo.on.rectangle.angled", of: item, status: "Exporting pages…") {
                try await DropShelfActions.exportPDFPagesAsImages(file: url, into: folder)
            },
        ]
        if DropShelfMetadataCache.shared.info(for: url)?.pageCount != 1 {
            commands.append(transform("splitPages", "Split Pages", "rectangle.split.2x1", of: item, status: "Splitting PDF…") {
                try await DropShelfActions.splitPDF(file: url, into: folder)
            })
        }
        let runner = runner
        commands += [
            transform("rotate", "Rotate 90° Right", "rotate.right", of: item, status: "Rotating PDF…") {
                try await DropShelfActions.rotatePDF(file: url, clockwise: true, into: folder)
            },
            transform("stripMetadata", "Strip Metadata", "eye.slash", of: item, status: "Stripping metadata…") {
                try await DropShelfActions.stripPDFMetadata(file: url, into: folder)
            },
            DropShelfCommand(id: "lockPDF", title: "Lock with Password…", symbol: "lock", group: .transform, needsShelf: true) {
                runner.ask(.lockPDF(item.id))
            },
        ]
        return commands
    }

    private static func compressVideo(_ item: ShelfItem, _ url: URL, preset: DropShelfSettings.VideoPreset) -> DropShelfCommand {
        let folder = shelf.folder
        var command = transform("compressVideo:\(preset.rawValue)", "Compress Video (\(preset.displayName))", "film", of: item,
                                status: "Compressing video…") {
            try await DropShelfActions.compressVideo(file: url, preset: preset, into: folder)
        }
        command.submenu = .init(title: "Compress Video", symbol: "film")
        command.menuTitle = "Compress (\(preset.displayName))"
        return command
    }

    private static func videoTransforms(of item: ShelfItem, _ url: URL) -> [DropShelfCommand] {
        let folder = shelf.folder
        return DropShelfSettings.VideoPreset.allCases.map { compressVideo(item, url, preset: $0) } + [
            transform("videoToGIF", "Convert to GIF", "photo.stack", of: item, status: "Creating GIF…") {
                try await DropShelfActions.videoToGIF(file: url, into: folder)
            },
            transform("stripAudio", "Mute (Strip Audio)", "speaker.slash", of: item, status: "Removing audio…") {
                try await DropShelfActions.stripAudio(file: url, into: folder)
            },
            transform("extractAudio", "Extract Audio (M4A)", "waveform", of: item, status: "Extracting audio…") {
                try await DropShelfActions.extractAudio(file: url, into: folder)
            },
        ]
    }

    private static func cleanTracking(of item: ShelfItem, _ link: URL) -> DropShelfCommand {
        DropShelfCommand(id: "cleanLink", title: "Clean Tracking Parameters", symbol: "sparkles", group: .transform) {
            cleanLink(item, url: link)
        }
    }

    private static func linkTransforms(of item: ShelfItem, _ link: URL) -> [DropShelfCommand] {
        [
            cleanTracking(of: item, link),
            generateQRCode(for: link.absoluteString, of: item),
            DropShelfCommand(id: "copyMarkdown", title: "Copy Markdown Link", symbol: "link", group: .transform) {
                put("[\(item.title)](\(link.absoluteString))")
                FeedbackToast.shared.show("Copied Markdown link", symbol: "doc.on.clipboard.fill", tone: .positive, bar: zone.shelfToastBar)
            },
            DropShelfCommand(id: ID.open, title: "Open in Browser", symbol: "safari", group: .transform) {
                NSWorkspace.shared.open(link)
            },
        ]
    }

    private static func saveText(_ text: String, of item: ShelfItem, as ext: String, symbol: String) -> DropShelfCommand {
        let folder = shelf.folder
        return transform("saveText:\(ext)", "Save as .\(ext) File", symbol, of: item, status: "Saving .\(ext)…") {
            try await DropShelfActions.saveTextAsFile(text, title: item.title, extension: ext, into: folder)
        }
    }

    private static func textTransforms(of item: ShelfItem, _ text: String) -> [DropShelfCommand] {
        var commands = [saveText(text, of: item, as: "txt", symbol: "doc.text"),
                        saveText(text, of: item, as: "md", symbol: "doc.richtext")]
        commands.append(generateQRCode(for: text, of: item))
        if DropShelfActions.isJSON(text) {
            commands.append(DropShelfCommand(id: "formatJSON", title: "Format JSON", symbol: "curlybraces", group: .transform) {
                formatJSON(item, text: text)
            })
        }
        return commands
    }

    private static func extractText(of item: ShelfItem, _ url: URL) -> DropShelfCommand {
        transform("extractText", "Extract Text (OCR)", "text.viewfinder", of: item, status: "Extracting text…", copiesText: true) {
            try await DropShelfActions.extractText(from: url)
        }
    }

    private static func generateQRCode(for text: String, of item: ShelfItem) -> DropShelfCommand {
        let folder = shelf.folder
        return transform("generateQR", "Generate QR Code", "qrcode", of: item, status: "Generating QR…") {
            try await DropShelfActions.generateQRCode(for: text, label: item.title, into: folder)
        }
    }

    private static func fileCommands(for item: ShelfItem) -> [DropShelfCommand] {
        guard let url = item.fileURL else { return [] }
        let folder = shelf.folder, runner = runner
        var commands = [DropShelfCommand(id: ID.quickLook, title: "Quick Look", symbol: "eye", group: .file, needsShelf: true) {
            zone.toggleQuickLook(for: url)
        }]
        if !item.isZip {
            commands.append(DropShelfCommand(id: ID.zip, title: "Compress (Zip)", symbol: "doc.zipper", group: .file, needsShelf: true) {
                runner.run(itemID: item.id, status: "Compressing…") { try await DropShelfActions.zipFiles([url], into: folder) }
            })
        }
        if item.canSaveBesideOriginal, let source = item.sourceURL {
            commands.append(DropShelfCommand(id: "saveBeside", title: "Save Beside Original", symbol: "square.and.arrow.down", group: .file) {
                saveBesideOriginal(file: url, source: source)
            })
        }
        if shelf.isOwned(url) {
            commands.append(DropShelfCommand(id: "rename", title: "Rename…", symbol: "pencil", group: .file, needsShelf: true) {
                runner.ask(.rename(item.id), input: url.lastPathComponent)
            })
        }
        return commands + [
            DropShelfCommand(id: ID.reveal, title: "Reveal in Finder", symbol: "folder", group: .file) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            },
            DropShelfCommand(id: ID.open, title: "Open", symbol: "arrow.up.forward.app", group: .file) {
                PaletteFileSearch.open(url)
            },
        ]
    }

    private static func sharing(_ item: ShelfItem) -> [DropShelfCommand] {
        let shelf = shelf, isFile = item.fileURL != nil
        var commands = [share([item])]
        if item.textValue == nil { commands.append(airDrop([item])) }
        commands.append(DropShelfCommand(id: ID.copy, title: isFile ? "Copy File" : "Copy", symbol: "doc.on.doc", group: .share) {
            shelf.copy(item)
        })
        if isFile {
            commands.append(DropShelfCommand(id: ID.copyPath, title: "Copy Path", symbol: "link", group: .share) {
                shelf.copyPaths([item])
                FeedbackToast.shared.show("Copied path", symbol: "doc.on.clipboard.fill", tone: .positive, bar: zone.shelfToastBar)
            })
        }
        return commands
    }

    private static func keeping(_ item: ShelfItem) -> [DropShelfCommand] {
        let shelf = shelf
        return [
            DropShelfCommand(id: ID.pin, title: item.isPinned ? "Unpin" : "Pin to Top", symbol: item.isPinned ? "pin.slash" : "pin", group: .keep) {
                shelf.togglePin(item.id)
            },
            DropShelfCommand(id: ID.remove, title: "Remove", symbol: "trash", group: .keep, isDestructive: true) {
                shelf.remove(item.id, allowUndo: true)
            },
        ]
    }

    // MARK: Several items

    /// Everything `items` offer together: what fits their files, the scripts that take them, and sharing them all.
    static func commands(forAll items: [ShelfItem]) -> [DropShelfCommand] {
        let shelf = shelf, folder = shelf.folder
        let files = items.compactMap(\.fileURL)
        let images = shelf.orderedByAddition(items.filter(\.isImage)).compactMap(\.fileURL)
        let pdfs = shelf.orderedByAddition(items.filter(\.isPDF)).compactMap(\.fileURL)
        var commands: [DropShelfCommand] = []
        if !files.isEmpty {
            commands.append(batch(ID.zip, "Zip \(files.count) File\(files.count == 1 ? "" : "s")", "doc.zipper", files,
                                  status: "Zipping \(files.count) item\(files.count == 1 ? "" : "s")…") { files in
                try await DropShelfActions.zipFiles(files.resolved(), into: folder)
            })
        }
        if pdfs.count >= 2 {
            commands.append(batch(ID.mergePDFs, "Merge \(pdfs.count) PDFs", "doc.on.doc", pdfs, status: "Merging \(pdfs.count) PDFs…") { files in
                try await DropShelfActions.mergePDFs(files: files.resolved(), into: folder)
            })
        }
        if !pdfs.isEmpty {
            let quality = zone.configuration.shelf.pdfQuality, count = "\(pdfs.count) PDF\(pdfs.count == 1 ? "" : "s")"
            commands.append(batch("reducePDFs", "Reduce \(count)", "arrow.down.right.and.arrow.up.left", pdfs, status: "Reducing \(count)…") { files in
                try await DropShelfActionRunner.collectPerFile(
                    files,
                    toastTitle: { "Reduced \($0) PDF\($0 == 1 ? "" : "s")" },
                    keptTitle: { "\($0) PDF\($0 == 1 ? "" : "s") already compact" },
                    toastSymbol: "arrow.down.right.and.arrow.up.left"
                ) { url in
                    try await DropShelfActions.reducePDFSize(file: url, quality: quality, into: folder)
                }
            })
        }
        if !images.isEmpty {
            let settings = zone.configuration.image, count = "\(images.count) Image\(images.count == 1 ? "" : "s")"
            commands.append(batch("removeBackgrounds", "Remove Background (\(count))", "wand.and.stars", images,
                                  status: "Removing background (\(images.count))…") { files in
                try await DropShelfActionRunner.collectPerFile(
                    files,
                    toastTitle: { "Removed \($0) background\($0 == 1 ? "" : "s")" },
                    toastSymbol: "wand.and.stars"
                ) { url in
                    try await DropShelfActions.removeBackground(file: url, into: folder)
                }
            })
            if images.count >= 2 {
                commands.append(batch(ID.imagesToPDF, "Combine Images to PDF", "doc.richtext", images,
                                      status: "Combining \(images.count) images…") { files in
                    try await DropShelfActions.imagesToPDF(files: files.resolved(), into: folder)
                })
            }
            commands.append(batch("optimizeImages", "Optimize \(count) (\(settings.format.displayName))", "photo.badge.arrow.down", images,
                                  status: "Optimizing \(images.count) image\(images.count == 1 ? "" : "s")…") { files in
                try await DropShelfActionRunner.collectPerFile(
                    files,
                    toastTitle: { "Optimized \($0) image\($0 == 1 ? "" : "s")" },
                    toastSymbol: "photo.badge.arrow.down"
                ) { url in
                    try await DropShelfActions.convertImage(file: url, format: settings.format,
                                                            quality: settings.quality, maxSize: settings.maxSize, into: folder)
                }
            })
        }
        commands += scripts(for: items, itemID: nil)
        commands.append(share(items))
        if items.contains(where: { $0.textValue == nil }) { commands.append(airDrop(items)) }
        commands.append(DropShelfCommand(id: ID.copyPath, title: "Copy Paths", symbol: "doc.on.clipboard", group: .share) {
            shelf.copyPaths(items)
            FeedbackToast.shared.show("Copied \(items.count) path\(items.count == 1 ? "" : "s")", symbol: "doc.on.clipboard.fill",
                                      tone: .positive, bar: zone.shelfToastBar)
        })
        return commands
    }

    /// A command that waits its turn behind other work on several files, with its progress in the shelf's footer.
    private static func batch(_ id: String, _ title: String, _ symbol: String, _ files: [URL], status: String,
                              operation: @escaping @MainActor ([DropFileReference]) async throws -> ShelfActionOutput) -> DropShelfCommand {
        let runner = runner
        return DropShelfCommand(id: id, title: title, symbol: symbol, group: .transform, needsShelf: true) {
            runner.runBatch(status: status, files: files, operation: operation)
        }
    }

    // MARK: Any items

    private static func share(_ items: [ShelfItem]) -> DropShelfCommand {
        DropShelfCommand(id: "share", title: "Share…", symbol: "square.and.arrow.up", group: .share, needsShelf: true) {
            zone.shareShelfItems(items)
        }
    }

    private static func airDrop(_ items: [ShelfItem]) -> DropShelfCommand {
        DropShelfCommand(id: "airDrop", title: "AirDrop", symbol: "dot.radiowaves.up.forward", group: .share) {
            if DropPipes.airDrop(DropShelfView.payload(for: items)) {
                FeedbackToast.shared.show("Opened AirDrop", symbol: "dot.radiowaves.up.forward", tone: .positive, bar: zone.shelfToastBar)
            } else {
                warn("AirDrop unavailable")
            }
        }
    }

    /// The scripts of `dropZone.targets` that take something of `items`. With `itemID`, their progress shows on that row.
    private static func scripts(for items: [ShelfItem], itemID: UUID?) -> [DropShelfCommand] {
        let whole = DropShelfView.payload(for: items), runner = runner
        return zone.configuration.targets.compactMap { target in
            guard case let .script(script) = target, whole.accepts(target) else { return nil }
            return DropShelfCommand(id: "script:\(script.id)", title: script.title, symbol: script.symbol ?? "terminal", group: .script,
                                    needsShelf: true) {
                let payload = whole.limited(to: script)
                let work: @MainActor ([DropFileReference]) async throws -> ShelfActionOutput = { files in
                    try await DropPipes.runWhenDue(script, payload: payload, files: files, targets: zone.configuration.targets)
                    return ShelfActionOutput(toastTitle: "Ran \(script.title)", toastSymbol: script.symbol ?? "terminal.fill")
                }
                if let itemID {
                    let files = payload.files.map(DropFileReference.init)
                    runner.run(itemID: itemID, status: "Running \(script.title)…") { try await work(files) }
                } else {
                    runner.runBatch(status: "Running \(script.title)…", files: payload.files, operation: work)
                }
            }
        }
    }

    /// Puts what's on the clipboard on the shelf, then opens the shelf when `opening`, unless there was nothing new.
    static func paste(opening: Bool = false) {
        let bar = zone.shelfToastBar
        Task { @MainActor in
            do {
                if try await shelf.paste() == 0 {
                    FeedbackToast.shared.show("Nothing new on clipboard", symbol: "doc.on.clipboard", tone: .neutral, bar: bar)
                } else if opening, !zone.openShelf() {
                    // A drag or a drop keeps it closed, so nothing else shows that the paste worked.
                    FeedbackToast.shared.show("Pasted to Shelf", symbol: "tray.and.arrow.down", tone: .positive, bar: bar)
                }
            } catch {
                warn("Paste failed", errorMessage(error), bar: bar)
            }
        }
    }

    // MARK: What some of them do

    private static func put(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func warn(_ title: String, _ detail: String? = nil, bar: NSWindow? = nil) {
        NSSound.beep()
        FeedbackToast.shared.show(title, detail: detail, symbol: "exclamationmark.triangle.fill", tone: .warning,
                                  duration: detail == nil ? 1.9 : 2.8, bar: bar ?? zone.shelfToastBar)
    }

    private static func cleanLink(_ item: ShelfItem, url: URL) {
        let cleaned = DropShelfActions.cleanLink(url)
        put(cleaned.url.absoluteString)
        guard cleaned.removed > 0 else {
            FeedbackToast.shared.show("Link already clean", detail: "Copied to clipboard",
                                      symbol: "checkmark.circle.fill", tone: .positive, bar: zone.shelfToastBar)
            return
        }
        shelf.replace(item.id, with: ShelfItem(.link(cleaned.url), id: item.id, isPinned: item.isPinned,
                                               badge: "-\(cleaned.removed) tracking", detail: cleaned.url.absoluteString))
        FeedbackToast.shared.show("Cleaned link", detail: "Removed \(cleaned.removed) tracking parameter\(cleaned.removed == 1 ? "" : "s")",
                                  symbol: "sparkles", tone: .positive, bar: zone.shelfToastBar)
    }

    private static func formatJSON(_ item: ShelfItem, text: String) {
        do {
            let formatted = try DropShelfActions.formatJSON(text)
            shelf.replace(item.id, with: ShelfItem(.text(formatted), id: item.id, isPinned: item.isPinned,
                                                   badge: "JSON", detail: "Formatted · copied"))
            put(formatted)
            FeedbackToast.shared.show("Formatted JSON", detail: "Copied to clipboard", symbol: "curlybraces", tone: .positive,
                                      bar: zone.shelfToastBar)
        } catch {
            warn("Invalid JSON", errorMessage(error))
        }
    }

    private static func saveBesideOriginal(file: URL, source: URL) {
        let bar = zone.shelfToastBar
        Task { @MainActor in
            do {
                let saved = try await DropShelfActions.saveBesideOriginal(file: file, source: source)
                FeedbackToast.shared.show("Saved beside original", detail: saved.lastPathComponent,
                                          symbol: "square.and.arrow.down", tone: .positive, bar: bar)
            } catch {
                warn("Couldn't save", errorMessage(error), bar: bar)
            }
        }
    }
}
