import SwiftUI

/// A described widget: how it looks, every change asked for, what it runs, and whether it's on the bar.
struct DescribedWidgetPage: View {
    let editor: ConfigurationEditor
    /// Oldest first; none yet while a new widget is being written.
    let versions: [DescribedWidgets.Version]
    @State private var chosen: String?
    @State private var change = ""
    @State private var readsScript = false
    /// The version to put on the bar once it's loaded.
    @State private var usedOnceShown: String?
    /// What waits for the person's OK to go on the bar, and what it adds.
    @State private var reviewed: PackageDraft?
    @State private var additions: [String] = []
    @State private var deleting: WidgetPackageManifest?
    @State private var deletingVersion: DescribedWidgets.Version?
    /// The shown version with an edit made by hand, until that's a version of its own.
    @State private var edited: PackagePreviewData?
    @State private var previewing: Task<Void, Never>?
    @State private var editError: String?
    @State private var holdsOption = false
    @FocusState private var asksForChange: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var library: PackageLibrary { editor.store.packageLibrary }
    private var described: DescribedWidgets { library.described }
    private var id: String? { versions.last?.manifest.id }
    private var shown: DescribedWidgets.Version? { versions.first { $0.manifest.version == chosen } ?? versions.last }
    private var active: DescribedWidgets.Version? { versions.first { library.isActive($0.manifest) } }
    /// The shown version, or the one shown before while it loads.
    private var draft: PackageDraft? { library.draft.flatMap { $0.inspection.manifest.id == id ? $0 : nil } }
    /// What's being written for this widget, as far as it can be drawn.
    private var building: WidgetPackageInspection? {
        described.machine.request.flatMap { $0.changing?.id == id ? described.building.inspection : nil }
    }
    /// The shown version, or as much of a new widget as is written.
    private var inspection: WidgetPackageInspection? { draft?.inspection ?? building }
    /// The widget on the bar, with what the person set for it.
    private var widget: WidgetConfiguration? { active.flatMap { active in editor.store.configuration?.widgets.first { $0.id == active.manifest.id } } }
    /// The shown version while it's newer than the bar's, which waits for the person to use it.
    private var ready: DescribedWidgets.Version? {
        guard let shown, shown.number > active?.number ?? 0, described.machine.request?.changing?.id != id else { return nil }
        return shown
    }
    private var script: ScriptWidget? { active.flatMap { editor.store.widgetScripts.scripts[$0.manifest.id] } }
    private var text: String { change.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// What the writer said last about the shown version instead of changing it.
    private var answered: (request: DescribeWidgetStateMachine.Request, reply: String)? {
        guard case let .answered(request, reply) = described.machine.mode,
              request.changing == shown.map({ .init(id: $0.manifest.id, version: $0.manifest.version) }) else { return nil }
        return (request, reply)
    }
    /// The version on the bar, while ⌥ shows it in place of another.
    private var compared: DescribedWidgets.Version? {
        holdsOption && !asksForChange && active?.manifest.version != shown?.manifest.version ? active : nil
    }

    var body: some View {
        let motion: Animation = reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.25)
        VStack(spacing: 0) {
            SettingsPageHeader(shown?.manifest.name ?? described.building.name ?? "New widget",
                               parent: (CustomizationSection.describeWidget.rawValue, { editor.describedPage = nil })) {
                if let shown { actions(for: shown).animation(motion, value: active?.manifest.version) }
            }
            Divider()
            VStack(spacing: 0) {
                if let ready { banner(for: ready).transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity)) }
            }
            .clipped()
            .animation(motion, value: ready?.manifest.version)
            SettingsScrollView { width in
                VStack(alignment: .leading, spacing: 0) {
                    if let error = draft?.error ?? draft?.credentialsError ?? described.error ?? library.error {
                        StoreErrorLabel(error).padding(.horizontal, 20).padding(.bottom, 12)
                    }
                    stage
                    settings
                    HStack(alignment: .top, spacing: 16) {
                        SettingsGroup("Changes") { changes }
                        if let request = described.machine.request, request.changing?.id == id, request.writer != .chat {
                            SettingsGroup("Being written") { WidgetFileBeingWritten(described: described) }
                        } else {
                            SettingsGroup("What it runs") { access }
                        }
                    }
                    if readsScript, let shown, !shown.files.script.isEmpty { script(of: shown, width: width).transition(.opacity) }
                }
                .font(.system(size: 13))
                .padding(.top, 20)
                .padding(.bottom, 28)
                .animation(motion, value: versions.count)
                .animation(motion, value: readsScript)
            }
        }
        .modifier(OptionKeyWatch(held: $holdsOption))
        .task(id: shown?.manifest.versionKey) {
            guard let shown else { return }
            await library.selectInstalled(shown.manifest)
            previewing?.cancel()
            edited = nil
            if usedOnceShown == shown.manifest.versionKey {
                usedOnceShown = nil
                use(shown)
            }
        }
        .task(id: active?.manifest.versionKey) { if let active { await library.loadPreview(active.manifest) } }
        .onChange(of: id, initial: true) {
            // One that stopped shows what's on the bar, until it has a fix.
            chosen = script?.error == nil || described.hasFix(for: id!) ? nil : active?.manifest.version
            if case let .answered(request, _) = described.machine.mode, request.changing?.id == id { chosen = request.changing?.version }
            change = ""
            // Read what someone else wrote before it's on the bar.
            readsScript = active == nil && shown?.request.isShared == true
        }
        .onChange(of: described.machine.mode) { _, mode in
            if case let .answered(request, _) = mode, request.changing?.id == id {
                change = ""
                chosen = request.changing?.version
            }
            guard case let .written(request, version) = mode, version.id == id, request.changing != nil else { return }
            change = ""
            chosen = version.version
            if request.error != nil { readsScript = true }
        }
        .confirmationDialog("Review additional access", isPresented: Binding(get: { !additions.isEmpty }, set: { if !$0 { additions = [] } })) {
            Button(versions.first { $0.manifest.version == reviewed?.inspection.manifest.version }.map(putOnBar) ?? "") {
                if let reviewed { Task { await add(reviewed) } }
            }
        } message: {
            Text("This version adds:\n\(additions.joined(separator: "\n"))")
        }
        .confirmsDeleting($deleting, in: library) { editor.describedPage = nil }
        .confirmationDialog(deletingVersion.map { "Delete version \($0.number)?" } ?? "",
                            isPresented: Binding(get: { deletingVersion != nil }, set: { if !$0 { deletingVersion = nil } }),
                            presenting: deletingVersion) { version in
            Button("Delete version", role: .destructive) { Task { await described.deleteVersion(version.manifest) } }
        } message: { _ in
            Text("The widget’s other versions stay. This can’t be undone.")
        }
    }

    // MARK: The preview

    @ViewBuilder private var stage: some View {
        if let look = editor.store.configuration {
            let isIdle = described.machine.request == nil
            StoreStage(content: stageContent, look: look, caption: caption)
                .environment(\.pointedWidget, isIdle && compared == nil ? id : nil)
                .overlayPreferenceValue(PointedBlocks.self) { blocks in
                    if let shown { DescribedWidgetParts(blocks: blocks, files: shown.files, writer: described.choice.writer, preview: preview, finish: { finish($0, of: shown, asking: $1) }) }
                }
        }
    }

    private var stageContent: StoreStage.Content {
        let data = if let compared {
            library.previews[compared.manifest.versionKey].map(onBar)
        } else if let building {
            PackagePreviewData(building)
        } else if let edited {
            edited
        } else if let inspection {
            inspection.manifest.version == active?.manifest.version ? onBar(PackagePreviewData(inspection)) : PackagePreviewData(inspection)
        } else {
            versions.isEmpty ? PackagePreviewData() : nil as PackagePreviewData?
        }
        return data.map { .widgets($0, symbol: "text.bubble") } ?? .loading
    }

    private var caption: StageCaption? {
        if let request = described.machine.request, request.changing?.id == id {
            return StageCaption(text: described.progress, isWorking: request.writer != .chat)
        }
        if compared != nil { return StageCaption(text: "On your bar now") }
        guard described.machine.request == nil else { return nil }
        return StageCaption(text: "Click a part to change it")
    }

    /// The preview with what the widget shows on the bar now, beside its sample.
    private func onBar(_ data: PackagePreviewData) -> PackagePreviewData {
        guard let script, script.diagnostics.lastUpdated != nil, let widget = data.widgets.first else { return data }
        var data = data, outputs = [widget.id: script.output]
        for name in editor.store.configuration!.providerNames(readBy: widget) { outputs[name] = editor.store.widgetScripts.providers[name]?.output }
        data.sample = data.sample?.onBar(outputs)
        return data
    }

    private func preview(_ edit: DescribedWidgetEdit) {
        previewing?.cancel()
        previewing = Task {
            do {
                let next = PackagePreviewData(try await described.inspect(edit.edited()))
                if !Task.isCancelled { edited = next }
            } catch {
                if !Task.isCancelled { editError = errorMessage(error) }
            }
        }
    }

    private func finish(_ edit: DescribedWidgetEdit, of version: DescribedWidgets.Version, asking text: String) {
        let widget = version.manifest.id
        Task {
            do {
                var changing = DescribeWidgetStateMachine.Version(id: widget, version: version.manifest.version)
                if !edit.summary.isEmpty {
                    changing = try await described.install(edit.edited(), id: widget, for: DescribedWidgetRequest(
                        text: edit.summary, changing: changing.version, part: edit.name, writer: version.request.writer))
                    chosen = changing.version
                }
                if !text.isEmpty {
                    described.ask(text, changing: changing, part: .init(name: edit.name, block: .object(edit.block)))
                }
                editError = nil
            } catch {
                editError = errorMessage(error)
            }
        }
    }

    // MARK: Changes

    @ViewBuilder private var changes: some View {
        if let shown {
            if let id, let script, let error = script.error, described.machine.request == nil, !described.hasFix(for: id) {
                let empty = draft.flatMap { draft in draft.savedSecrets.map(draft.inspection.manifest.emptySecrets) } ?? []
                VStack(alignment: .leading, spacing: 8) {
                    Text("It stopped with an error.")
                    Text(error).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
                    if answered == nil {
                        if !empty.isEmpty {
                            Text("“\(empty.formatted(.list(type: .and)))” is still empty, under Settings above.")
                                .foregroundStyle(SettingsPalette.warning).fixedSize(horizontal: false, vertical: true)
                        }
                        Button("Fix with \(described.choice.writer.name)") { Task { await described.fix(id, error: script.report) } }
                            .buttonStyle(.borderedProminent)
                            .disabled(described.choice.isSignedOut)
                    }
                }
                .groupRow()
            }
            VStack(alignment: .leading, spacing: 8) {
                if let request = described.machine.request {
                    if request.changing?.id == id {
                        if !request.text.isEmpty { Text(request.text) }
                        WidgetProgressSteps(described: described)
                    } else {
                        Text("You can ask for a change once the other widget is ready.").foregroundStyle(.secondary)
                    }
                } else {
                    if let answered { WidgetReply(request: answered.request, reply: answered.reply, described: described) }
                    question(shown.number == versions.last!.number ? "Ask for a change…" : "Ask for a change to version \(shown.number)…")
                }
                if case let .failed(request, error) = described.machine.mode, request.changing?.id == id { StoreErrorLabel(error) }
                if let editError { StoreErrorLabel(editError) }
            }
            .groupRow()
            ForEach(versions.reversed(), id: \.manifest.version) { version in
                let isOnBar = version.manifest.version == active?.manifest.version
                let isBeingChanged = described.machine.request?.changing == .init(id: version.manifest.id, version: version.manifest.version)
                DescribedWidgetVersionRow(version: version, base: base(of: version), isShown: version.manifest.version == shown.manifest.version,
                                          isOnBar: isOnBar, error: script?.error, putOnBar: putOnBar(version),
                                          show: { chosen = version.manifest.version }, use: { show(andUse: version) },
                                          delete: versions.count == 1 || isBeingChanged ? nil : { deletingVersion = version })
            }
        } else if let answered {
            Text(answered.request.text).groupRow().background(SettingsPalette.control)
            VStack(alignment: .leading, spacing: 8) {
                WidgetReply(request: answered.request, reply: answered.reply, described: described)
                question("")
            }
            .groupRow()
        } else {
            Text(described.machine.request?.text ?? "").groupRow().background(SettingsPalette.control)
            WidgetProgressSteps(described: described).groupRow()
        }
    }

    /// Where the person asks for something, or answers what the writer said.
    @ViewBuilder private func question(_ prompt: String) -> some View {
        HStack(spacing: 8) {
            TextField(answered == nil ? prompt : "Answer \(described.choice.writer.name)…", text: $change, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .focused($asksForChange)
                .onSubmit(ask)
            Button(action: ask) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 18)) }
                .buttonStyle(.borderless)
                .foregroundStyle(text.isEmpty || described.choice.isSignedOut ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
                .disabled(text.isEmpty || described.choice.isSignedOut)
                .help("Send")
                .accessibilityLabel("Send")
        }
        WidgetWriterButton(choice: described.choice)
    }

    private func show(andUse version: DescribedWidgets.Version) {
        if shown?.manifest.version == version.manifest.version, draft?.inspection.manifest.versionKey == version.manifest.versionKey {
            use(version)
        } else {
            chosen = version.manifest.version
            usedOnceShown = version.manifest.versionKey
        }
    }

    private func ask() {
        guard !text.isEmpty, !described.choice.isSignedOut else { return }
        guard let shown else { return described.ask(text) }
        if let script, script.error != nil, shown.manifest.version == active?.manifest.version {
            Task { await described.fix(shown.manifest.id, error: script.report, saying: text) }
        } else {
            described.ask(text, changing: .init(id: shown.manifest.id, version: shown.manifest.version))
        }
    }

    /// The version `version` changed, when that isn't the one before it.
    private func base(of version: DescribedWidgets.Version) -> DescribedWidgets.Version? {
        let index = versions.firstIndex { $0.manifest.version == version.manifest.version }!
        guard index > 0, versions[index - 1].manifest.version != version.request.changing else { return nil }
        return versions.first { $0.manifest.version == version.request.changing }
    }

    private func putOnBar(_ version: DescribedWidgets.Version) -> String {
        guard let active else { return "Add to bar" }
        return version.number < active.number ? "Go back to this version" : "Use this version"
    }

    // MARK: What it runs

    @ViewBuilder private var access: some View {
        if let inspection {
            let manifest = inspection.manifest, commands = inspection.commands
            let hosts = manifest.hosts.formatted(.list(type: .and)), writer = shown?.request.writer ?? WidgetWriter.claude.name
            if commands.isEmpty {
                // StableBar loads a picture from wherever its block says.
                let showsPictures = shown?.files.config.contains(#""image""#) == true
                fact("checkmark.shield", "Runs no commands")
                if hosts.isEmpty {
                    fact("globe", showsPictures ? "Goes online only to load pictures" : "Doesn’t go online")
                } else {
                    fact("globe", "Connects to \(hosts)", hint: showsPictures ? "Its pictures can come from other websites." : "StableBar lets it reach nothing else.")
                }
            } else {
                fact("exclamationmark.triangle", commands.count == 1 ? "Runs 1 command while it’s on your bar" : "Runs \(commands.count) commands while it’s on your bar",
                     hint: "It can do anything you can on this Mac.", tint: SettingsPalette.warning)
                VStack(alignment: .leading, spacing: 6) {
                    Text(commands.joined(separator: "\n")).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    if let shown, !shown.files.script.isEmpty {
                        let isChanged = scriptLines(of: shown).contains { $0.change != nil }
                        Button(readsScript ? "Close the script" : isChanged ? "Read the script, with this change marked" : "Read the script") {
                            readsScript.toggle()
                        }
                        .buttonStyle(.link)
                    }
                }
                .groupRow()
                fact("globe", hosts.isEmpty ? "Contacts no websites, according to \(writer)" : "Contacts \(hosts), according to \(writer)",
                     hint: "StableBar can’t check what a command contacts.")
            }
            if let interval = interval(of: inspection) {
                let isSlowedDown = script?.diagnostics.slowedDown == true
                fact("arrow.clockwise", "Refreshes every \(Self.duration(interval))",
                     hint: isSlowedDown ? "It works your Mac hard, so StableBar waits longer between runs."
                         : interval == DescribedWidgets.leastInterval || (interval == DescribedWidgets.leastWebInterval && !hosts.isEmpty)
                         ? "StableBar doesn’t let it refresh more often, to keep your Mac fast." : nil,
                     tint: isSlowedDown ? SettingsPalette.warning : .secondary)
            }
            if !manifest.permissions.isEmpty {
                fact("lock", "Uses \(manifest.permissions.map(\.rawValue.capitalized).formatted(.list(type: .and))) access")
            }
            if !manifest.requires.isEmpty {
                let missing = manifest.missingTools(path: shellEnvironment.withLock { $0["PATH", default: ""] })
                fact("wrench.and.screwdriver", "Needs \(manifest.requires.formatted(.list(type: .and)))",
                     hint: missing.isEmpty ? nil : "Not on this Mac: \(missing.formatted(.list(type: .and)))",
                     tint: missing.isEmpty ? .secondary : SettingsPalette.warning)
            }
        } else if versions.isEmpty {
            Text("Nothing it writes runs before you add it to your bar.").foregroundStyle(.secondary).groupRow()
        } else {
            ProgressView().controlSize(.small).groupRow()
        }
    }

    /// How often the busiest of its script and providers runs. Nil when it follows changes on the Mac.
    private func interval(of inspection: WidgetPackageInspection) -> Double? {
        let hosts = inspection.manifest.hosts
        var intervals = inspection.providers.values.filter { editor.store.registry[$0.type]?.continuous == false }
            .map { max($0.interval, DescribedWidgets.leastInterval(of: $0.type, hosts: hosts)) }
        if case let .script(_, interval?)? = (inspection.manifest.version == active?.manifest.version ? widget : inspection.widgets.first)?.content {
            intervals.append(max(interval, DescribedWidgets.leastInterval(of: "script", hosts: hosts)))
        }
        return intervals.min()
    }

    private func fact(_ symbol: String, _ title: String, hint: String? = nil, tint: Color = .secondary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .groupRow()
    }

    /// The script's lines, marked where they differ from the version it changed.
    private func scriptLines(of version: DescribedWidgets.Version) -> [ScriptLine] {
        let previous = versions.first { $0.manifest.version == version.request.changing } ?? version
        return ScriptLine.lines(of: version.files.script, since: previous.files.script)
    }

    private func script(of version: DescribedWidgets.Version, width: CGFloat) -> some View {
        let lines = scriptLines(of: version)
        return SettingsGroup("widget.sh") {
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(lines.indices, id: \.self) { index in
                            let line = lines[index]
                            HStack(spacing: 6) {
                                Text(line.change?.mark ?? " ")
                                Text(line.text.isEmpty ? " " : line.text).textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background((line.change?.tint ?? .clear).opacity(0.2))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(line.change.map { "\($0.name): \(line.text)" } ?? line.text)
                        }
                    }
                    .font(.system(size: 11.5, design: .monospaced))
                    .frame(minWidth: max(0, width - 20))
                    .fixedSize()
                    .padding(10)
                }
                .frame(height: 260)
                .onChange(of: version.manifest.version, initial: true) {
                    if let first = lines.firstIndex(where: { $0.change != nil }) { proxy.scrollTo(first, anchor: .center) }
                }
            }
        }
    }

    @ViewBuilder private var settings: some View {
        let draft = draft.flatMap { $0.inspection.manifest.settings.isEmpty ? nil : $0 }
        if draft != nil || widget != nil {
            SettingsGroup("Settings") {
                if let draft {
                    VStack(alignment: .leading, spacing: 12) {
                        PackageSettingsFields(draft: draft, set: { name, value in library.setSetting(name, value: value, in: draft) })
                            .labeledContentStyle(.automatic)
                        if library.isActive(draft) && !draft.secrets.isEmpty {
                            Button("Save credentials") { Task { await library.saveCredentials(draft) } }
                                .buttonStyle(.borderedProminent)
                                .disabled(draft.working || draft.checking)
                        }
                    }
                    .groupRow()
                }
                if let widget { onBarSettings(widget) }
            }
        }
    }

    private func onBarSettings(_ widget: WidgetConfiguration) -> some View {
        HStack(spacing: 16) {
            if case let .script(_, interval?) = widget.content {
                let least = DescribedWidgets.leastInterval(of: "script", hosts: active!.manifest.hosts), current = max(interval, least)
                Picker("Refresh", selection: Binding(get: { current }, set: { editor.set(["interval": .number($0)], for: widget.id) })) {
                    ForEach(Set([1, 5, 10, 30, 60, 300, 900, 1800, 3600, current]).filter { $0 >= least }.sorted(), id: \.self) {
                        Text("Every \(Self.duration($0))").tag($0)
                    }
                }
                .fixedSize()
            }
            Picker("Place", selection: Binding(get: { widget.position }, set: { move(widget.id, to: $0) })) {
                ForEach(WidgetPlacement.destinations, id: \.self) { Text($0.title).tag($0) }
            }
            .fixedSize()
            Spacer(minLength: 0)
            Button("More settings…") { editor.showWidget(widget.id) }.help("Its colors, clicks and screens, in Layout & widgets")
        }
        .labeledContentStyle(.automatic)
        .groupRow()
    }

    private func move(_ id: String, to position: WidgetPosition) {
        do { try WidgetSetup(store: editor.store).move(id, to: position, on: editor.barScreen) } catch { editError = errorMessage(error) }
    }

    private static func duration(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }

    // MARK: On the bar

    private func actions(for shown: DescribedWidgets.Version) -> some View {
        let isActive = active?.manifest.version == shown.manifest.version
        return HStack(spacing: 8) {
            if draft?.working == true { ProgressView().controlSize(.small) }
            if active == nil || isActive { DescribedWidgetStatus(isOnBar: active != nil, error: script?.error).padding(.trailing, 4) }
            if let active { Button("Remove from bar") { library.removeDescribed(active.manifest) } }
            if !isActive && ready == nil { useButton(shown) }
            DescribedWidgetShareButton(version: shown, library: library)
            Menu {
                Button("Show in Finder") {
                    if let directory = draft?.inspection.directory { NSWorkspace.shared.activateFileViewerSelecting([directory]) }
                }
                Divider()
                Button("Delete…", role: .destructive) { deleting = shown.manifest }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
            .accessibilityLabel("More")
        }
        .fixedSize()
    }

    private func useButton(_ version: DescribedWidgets.Version) -> some View {
        Button(putOnBar(version)) { use(version) }
            .buttonStyle(.borderedProminent)
            .disabled(draft?.inspection.manifest.version != version.manifest.version || draft?.working == true || draft?.checking == true)
    }

    /// Stays under the header while the page scrolls, since a version can be ready while the person reads further down.
    private func banner(for version: DescribedWidgets.Version) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                if let active {
                    Text("Version \(version.number) is ready").fontWeight(.semibold)
                    Text("Your bar still shows version \(active.number). Hold ⌥ to see that one.").font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    Text("“\(version.manifest.name)” is ready").fontWeight(.semibold)
                    Text(version.request.isShared == true ? "Someone shared it with you. Check what it runs before you add it."
                         : "It isn’t on your bar, and nothing in it runs until you add it.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            useButton(version).controlSize(.large)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.14))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func use(_ version: DescribedWidgets.Version) {
        guard let draft, draft.inspection.manifest.versionKey == version.manifest.versionKey else { return }
        draft.working = true
        Task {
            do {
                reviewed = draft
                additions = try await library.accessChanges(draft)
                if additions.isEmpty { await add(draft) }
            } catch {
                draft.error = errorMessage(error)
            }
            draft.working = false
        }
    }

    private func add(_ draft: PackageDraft) async {
        let manifest = draft.inspection.manifest
        let old = active.flatMap { library.previews[$0.manifest.versionKey]?.widgets.first?.content }
        await library.add(draft)
        guard library.isActive(draft) else { return }
        described.send(.used(.init(id: manifest.id, version: manifest.version)))
        // An interval the new version was asked for replaces the one set by hand for the version before.
        if case let .script(_, before)? = old, case let .script(_, after)? = draft.inspection.widgets.first?.content, before != after {
            editor.change(ConfigurationEdit(action: .unset, id: manifest.id, properties: ["interval": .null]))
        }
    }
}

private struct DescribedWidgetVersionRow: View {
    let version: DescribedWidgets.Version
    /// The version it changed, when that isn't the one before.
    let base: DescribedWidgets.Version?
    let isShown: Bool
    let isOnBar: Bool
    let error: String?
    let putOnBar: String
    let show: () -> Void
    let use: () -> Void
    /// Nil for the only version, and for the one that's being changed.
    let delete: (() -> Void)?
    @State private var hovering = false

    private var request: DescribedWidgetRequest { version.request }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button(action: show) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(version.number)").monospacedDigit().foregroundStyle(.secondary).frame(width: 16)
                    if let tag = request.isFix == true ? "Fix" : request.part {
                        Text(tag)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(request.text).lineLimit(2)
                        if let base { Text("From version \(base.number)").font(.caption).foregroundStyle(.secondary) }
                        if isShown, let plan = request.plan {
                            Text(plan).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if isOnBar { DescribedWidgetStatus(isOnBar: true, error: error).fixedSize() }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(request.text)
            .accessibilityAddTraits(isShown ? .isSelected : [])
            Menu { actions } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .opacity(hovering || isShown ? 1 : 0)
                .accessibilityLabel("More for version \(version.number)")
        }
        .groupRow()
        .background(isShown ? SettingsPalette.control : hovering ? SettingsPalette.control.opacity(0.5) : .clear)
        .contextMenu { actions }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    @ViewBuilder private var actions: some View {
        Button(putOnBar, action: use).disabled(isOnBar)
        Button("Delete this version…", role: .destructive) { delete?() }.disabled(isOnBar || delete == nil)
    }
}

/// A line of a script, or one that an earlier version had in its place.
struct ScriptLine: Equatable {
    enum Change { case added, removed }

    let text: String
    var change: Change?

    static func lines(of script: String, since previous: String) -> [ScriptLine] {
        let new = script.components(separatedBy: "\n"), old = previous.components(separatedBy: "\n")
        let difference = new.difference(from: old)
        let removed = Set(difference.removals.map(\.offset)), added = Set(difference.insertions.map(\.offset))
        var lines: [ScriptLine] = [], next = 0
        for index in old.indices {
            while added.contains(next), !removed.contains(index) {
                lines.append(ScriptLine(text: new[next], change: .added))
                next += 1
            }
            if removed.contains(index) {
                lines.append(ScriptLine(text: old[index], change: .removed))
            } else {
                lines.append(ScriptLine(text: new[next]))
                next += 1
            }
        }
        return lines + new[next...].map { ScriptLine(text: $0, change: .added) }
    }
}

private extension CollectionDifference.Change {
    var offset: Int { switch self { case let .insert(offset, _, _), let .remove(offset, _, _): offset } }
}

private extension ScriptLine.Change {
    var mark: String { self == .added ? "+" : "−" }
    var name: String { self == .added ? "Added" : "Removed" }
    var tint: Color { self == .added ? SettingsPalette.success : .red }
}
