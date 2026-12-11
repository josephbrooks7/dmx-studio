import SwiftUI
import HairCore
import AppKit
import Combine

// MARK: - Where each light sits on the simulated stage

struct StagePlacement {
    var x: Double
    var y: Double
    var mount: StageMount
}

extension AppModel {
    /// Saved position, or a sensible default: movers spread across the stage floor, spotlights at front of house.
    func placement(for fx: Fixture) -> StagePlacement {
        let isSpot = fx.colorWheel != nil
        let defaultMount: StageMount = isSpot ? .frontOfHouse : .floor
        if let x = fx.stageX, let y = fx.stageY {
            return StagePlacement(x: x, y: y, mount: fx.stageMount ?? defaultMount)
        }
        if isSpot {
            let spots = fixtures.filter { $0.colorWheel != nil }
            let i = spots.firstIndex { $0.id == fx.id } ?? 0
            let x = spots.count == 1 ? 0.5 : 0.35 + 0.3 * Double(i) / Double(max(1, spots.count - 1))
            return StagePlacement(x: x, y: 0.93, mount: .frontOfHouse)
        }
        let rig = fixtures.filter { $0.colorWheel == nil }
        let i = rig.firstIndex { $0.id == fx.id } ?? 0
        let x = rig.count == 1 ? 0.5 : 0.22 + 0.56 * Double(i) / Double(max(1, rig.count - 1))
        return StagePlacement(x: x, y: 0.74, mount: fx.stageMount ?? .floor)
    }

    func setPlacement(_ id: UUID, x: Double? = nil, y: Double? = nil, mount: StageMount? = nil) {
        guard let i = fixtures.firstIndex(where: { $0.id == id }) else { return }
        let cur = placement(for: fixtures[i])
        fixtures[i].stageX = x ?? cur.x
        fixtures[i].stageY = y ?? cur.y
        fixtures[i].stageMount = mount ?? cur.mount
    }

    func resetStageLayout() {
        for i in fixtures.indices { fixtures[i].stageX = nil; fixtures[i].stageY = nil; fixtures[i].stageMount = nil }
    }
}

// MARK: - Stage screen (3D venue)

struct StageScreen: View {
    @EnvironmentObject var model: AppModel
    @State private var charactersOpen = false
    @State private var assetsOpen = false
    @State private var studioAngle = 0.0
    @State private var studioFace = false
    @AppStorage("diagnosticCharacterCaptureEnabled") private var diagnosticCaptureEnabled = false
    private let diagnosticCaptureTimer = Timer.publish(every: 10, on: .main, in: .common).autoconnect()

    private var stageToolbar: some View {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Stage").font(.system(size: 22, weight: .heavy))
                    Text(model.stageEditing ? "Click something to select it, drag it across the floor. Fine-tune on the right."
                                            : "Your venue in 3D. Drag to orbit, scroll, pinch or ⌘+ / ⌘− to zoom. Everything you play shows up here.")
                        .font(.caption).foregroundColor(Theme.subtle).lineLimit(1)
                }
                Spacer()
                Group {
                ForEach(["Overview", "Audience", "Top", "Side", "Close-up"], id: \.self) { v in
                    Button(v) { model.stageCameraRequest = (v, UUID()) }.buttonStyle(PillButtonStyle())
                        .help(v == "Close-up" ? "Zoom in on your lights to see them tilt and move" : "")
                }
                HStack(spacing: 2) {
                    Button { model.stageCameraRequest = ("Zoom Out", UUID()) } label: { Image(systemName: "minus.magnifyingglass") }
                        .keyboardShortcut("-", modifiers: .command)
                        .help("Zoom out (⌘−)")
                    Button { model.stageCameraRequest = ("Zoom In", UUID()) } label: { Image(systemName: "plus.magnifyingglass") }
                        .keyboardShortcut("=", modifiers: .command)
                        .help("Zoom in (⌘+ · you can also scroll or pinch)")
                }
                .background(
                    // ⌘+ typed with Shift, and ⌘0 to go back to the full view
                    ZStack {
                        Button("") { model.stageCameraRequest = ("Zoom In", UUID()) }.keyboardShortcut("+", modifiers: .command)
                        Button("") { model.stageCameraRequest = ("Overview", UUID()) }.keyboardShortcut("0", modifiers: .command)
                    }.opacity(0).allowsHitTesting(false)
                )
                .buttonStyle(PillButtonStyle())
                HStack(spacing: 6) {
                    Image(systemName: "cloud.fog").foregroundColor(Theme.subtle)
                    Slider(value: $model.haze, in: 0.1...1).frame(width: 90)
                }
                .help("Haze: how visible the beams are")
                Toggle("Diagnostic captures", isOn: $diagnosticCaptureEnabled)
                    .toggleStyle(.switch).controlSize(.small)
                    .help("Allow private character-only diagnostic renders while playback and physical DMX output are off.")
                Toggle("HQ", isOn: $model.stageHighQuality)
                    .toggleStyle(.switch).controlSize(.small)
                    .help("High-quality 3D: glow, smoothing, light pools on the floor, 60 fps. Leave off on older Intel MacBooks, where heavy 3D can restart the Mac.")
                Menu {
                    Button("Bars lying flat on the floor") { model.stageScenario(.floor) }
                    Button("Bars upright on truss legs (vertical)") { model.stageScenario(.upright) }
                    Button("Bars hanging from the truss") { model.stageScenario(.hanging) }
                } label: { Label("Mounting", systemImage: "rectangle.portrait.on.rectangle.portrait") }
                .menuStyle(.borderlessButton).fixedSize()
                .help("Show your stage with the bars mounted another way: lying flat (beams go front to back) or upright (beams sweep side to side)")
                }
                Group {
                Menu {
                    Section("Venue") {
                        Button { model.stage = StageLayout.concert(keeping: model.stage, fixtures: model.fixtures) } label: {
                            Label("Concert stage (truss, LED wall, line arrays)", systemImage: "music.mic")
                        }
                        Button {
                            model.stage = StageLayout.lounge(keeping: model.stage)
                            if model.stage.screenContent == nil { model.stage.screenContent = .glow }
                        } label: {
                            Label("Club lounge (curtains, projection, tables)", systemImage: "wineglass")
                        }
                        Button { model.stage = StageLayout.losGlobos(upstairs: false, keeping: model.stage) } label: {
                            Label("Los Globos · Downstairs (16'7\" stage, 10×4 LED wall, DJ booth)", systemImage: "building.2")
                        }
                        Button { model.stage = StageLayout.losGlobos(upstairs: true, keeping: model.stage) } label: {
                            Label("Los Globos · Upstairs (29'7\" stage, 6×3 LED wall, drums)", systemImage: "building.2")
                        }
                    }
                    Section("Drum kit") {
                        Button {
                            if !model.stage.items.contains(where: { $0.prop == .drumKit }) {
                                model.addProp(.drumKit)
                            }
                        } label: {
                            Label("Show drum kit", systemImage: model.stage.items.contains(where: { $0.prop == .drumKit }) ? "checkmark" : "drum")
                        }
                        Button {
                            if let id = model.selectedStageItem, model.stage.items.contains(where: { $0.id == id && $0.prop == .drumKit }) {
                                model.selectedStageItem = nil
                            }
                            model.stage.items.removeAll { $0.prop == .drumKit }
                        } label: {
                            Label("No drum kit", systemImage: model.stage.items.contains(where: { $0.prop == .drumKit }) ? "minus.circle" : "checkmark")
                        }
                    }
                    Section("Backdrop") {
                        ForEach(BackdropStyle.allCases) { st in
                            Button { model.setBackdrop(st) } label: { Label(st.rawValue, systemImage: st.icon) }
                        }
                    }
                    Section("On the screen") {
                        ForEach(ScreenContent.allCases.filter { ![.image, .video, .rays].contains($0) }) { c in
                            Button { model.stage.screenContent = c == .name ? nil : c } label: {
                                Label(c.rawValue, systemImage: (model.stage.screenContent ?? .name) == c ? "checkmark" : "")
                            }
                        }
                        Button { model.pickScreenMedia(video: false) } label: {
                            Label("Your image…", systemImage: model.stage.screenContent == .image ? "checkmark" : "photo")
                        }
                        Button { model.pickScreenMedia(video: true) } label: {
                            Label("Your video…", systemImage: model.stage.screenContent == .video ? "checkmark" : "film")
                        }
                    }
                } label: { Label("Venue", systemImage: "rectangle.inset.filled") }
                .menuStyle(.borderlessButton).fixedSize()
                .help("The venue (concert stage or club lounge), what's behind the band, and what the screen shows")
                Menu {
                    Section("Lights") {
                        ForEach(FixtureProfile.all) { p in Button(p.name) { model.stageEditing = true; model.addStageLight(p) } }
                    }
                    Section("Venue") {
                        ForEach(PropKind.allCases) { k in Button(k.rawValue) { model.stageEditing = true; model.addProp(k) } }
                    }
                } label: { Label("Add", systemImage: "plus") }
                .menuStyle(.borderlessButton).fixedSize()
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.09)))
                Button { model.showVideoExport = true } label: { Image(systemName: "film") }
                    .buttonStyle(PillButtonStyle())
                    .help("Export Stage to Video: an .mp4 of the show on this stage, with the music")
                Button { model.stageEditing.toggle(); if !model.stageEditing { model.selectedStageItem = nil } } label: {
                    Label(model.stageEditing ? "Done" : "Edit Venue", systemImage: model.stageEditing ? "checkmark" : "hammer")
                }
                .buttonStyle(PillButtonStyle(active: model.stageEditing))
                }
            }
    }

    var body: some View {
        VStack(spacing: 12) {
            stageToolbar
            HStack {
                Button {
                    if model.stage.items.first(where: { $0.id == model.selectedStageItem && $0.prop == .performer }) == nil {
                        if let performer = model.stage.items.first(where: { $0.prop == .performer }) {
                            model.selectedStageItem = performer.id
                        } else {
                            model.addProp(.performer)
                            model.selectedStageItem = model.stage.items.last(where: { $0.prop == .performer })?.id
                        }
                    }
                    charactersOpen = true
                } label: { Label("Character Studio", systemImage: "person.crop.rectangle") }
                .buttonStyle(PillButtonStyle(active: true))
                Button { assetsOpen = true } label: { Label("Asset Library", systemImage: "cube.box") }
                    .buttonStyle(PillButtonStyle())
                Text("Choose, create and customize performers").font(.caption).foregroundColor(Theme.subtle)
                Spacer()
            }
            .sheet(isPresented: $assetsOpen) {
                AssetLibraryView { path in
                    if model.stage.items.first(where: { $0.id == model.selectedStageItem && $0.prop == .performer }) == nil {
                        model.addProp(.performer)
                        model.selectedStageItem = model.stage.items.last(where: { $0.prop == .performer })?.id
                    }
                    if let id = model.selectedStageItem {
                        model.updateStageItem(id) {
                            var a = $0.performerAppearance ?? PerformerAppearance()
                            a.modelPath = path
                            $0.performerAppearance = a
                        }
                    }
                }
            }
            .sheet(isPresented: $charactersOpen) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Character Studio").font(.title2.bold())
                        Spacer()
                        Button("Done") { charactersOpen = false }
                    }
                    Picker("Performer", selection: $model.selectedStageItem) {
                        ForEach(model.stage.items.filter { $0.prop == .performer }) { item in
                            Text(item.performerName ?? "Performer").tag(Optional(item.id))
                        }
                    }
                    HStack(alignment: .top, spacing: 16) {
                        if let performer = model.stage.items.first(where: { $0.id == model.selectedStageItem && $0.prop == .performer }) {
                            VStack(alignment: .leading, spacing: 8) {
                                TextField("Character name", text: Binding(get: { performer.performerName ?? "" }, set: { name in model.updateStageItem(performer.id) { $0.performerName = name } }))
                                    .font(.title2.bold())
                                if performer.performerAppearance?.modelPath == nil {
                                    HStack(spacing: 12) {
                                        ForEach(["Masculine", "Feminine", "Androgynous"], id: \.self) { style in
                                            Button {
                                                model.updateStageItem(performer.id) {
                                                    var a = $0.performerAppearance ?? PerformerAppearance()
                                                    a.bodyStyle = style
                                                    $0.performerAppearance = a
                                                }
                                            } label: {
                                                Label(style == "Androgynous" ? "Gender-neutral" : style, systemImage: "person.crop.rectangle")
                                                    .frame(maxWidth: .infinity)
                                            }
                                            .buttonStyle(PillButtonStyle(active: (performer.performerAppearance?.bodyStyle ?? "Masculine") == style))
                                        }
                                    }
                                }
                                CharacterModelPreview(appearance: performer.performerAppearance ?? PerformerAppearance(), faceCloseup: studioFace, rotation: studioAngle)
                                    .frame(minWidth: 340, minHeight: 420)
                                    .overlay(alignment: .bottomTrailing) { CharacterPreviewNavPad() }
                                Picker("View", selection: $studioFace) { Text("Full body").tag(false); Text("Face").tag(true) }.pickerStyle(.segmented)
                                HStack {
                                    Button("Front") { studioAngle = 0 }
                                    Button("Left") { studioAngle = -90 }
                                    Button("Right") { studioAngle = 90 }
                                    Button("Back") { studioAngle = 180 }
                                }.buttonStyle(PillButtonStyle())
                                HStack { Text("Rotate preview"); Slider(value: $studioAngle, in: -180...180); Button("Reset") { studioAngle = 0 } }
                                .onChange(of: studioFace) { isFace in if isFace { studioAngle = 0 } }
                                Text("Drag to turn and tilt · right-drag, Shift-drag or two fingers to move up and down · scroll or pinch to zoom · double-click to reset").font(.caption).foregroundColor(Theme.subtle)
                            }
                        }
                        StageInspector(characterOnly: true).frame(width: 340)
                    }
                }
                .padding(24).frame(minWidth: 900, idealWidth: 980, minHeight: 700, idealHeight: 760)
            }
            HStack(spacing: 12) {
                ZStack(alignment: .topTrailing) {
                    Stage3DView(model: model)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.panelBorder))
                        .overlay(StageSectionBadge().padding(12), alignment: .topLeading)
                    if !model.outputEnabled {
                        Text("PREVIEW ONLY · your lights aren't being controlled").font(.system(size: 11, weight: .heavy)).foregroundColor(.orange)
                            .padding(8).background(Capsule().fill(Color.black.opacity(0.6))).padding(12)
                    }
                }
                if model.stageEditing {
                    StageInspector().frame(width: 270)
                }
            }
            HStack(spacing: 10) {
                Text("Quick looks").font(.caption).foregroundColor(Theme.subtle)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.presets) { p in
                            HStack(spacing: 6) {
                                Circle().fill(LinearGradient(colors: Palette.named(p.palette).colors.prefix(3).map { $0.color },
                                                             startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 14, height: 14)
                                Text(p.name).lineLimit(1)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Capsule().fill(model.activePresetID == p.id ? Theme.accent.opacity(0.45) : Color.white.opacity(0.08)))
                            .overlay(Capsule().stroke(model.activePresetID == p.id ? Color.white : Color.clear, lineWidth: 1.5))
                            .modifier(HoldPresetGesture(presetID: p.id))
                        }
                    }
                }
                HoldPad(title: "FLASH", icon: "sun.max.fill", color: .white, isHeld: $model.flashHeld).frame(width: 64)
                Button { model.blackout.toggle() } label: {
                    Label(model.blackout ? "Blackout ON" : "Blackout", systemImage: "lightbulb.slash.fill")
                }
                .buttonStyle(PillButtonStyle(active: model.blackout))
            }
        }
        .padding(16)
        .onAppear {
            model.ensureStageItems()
            // CI-only character preview selection; never alter normal user sessions.
            let env = ProcessInfo.processInfo.environment
            if let style = env["DMX_DEMO_CHARACTER"], ["Masculine", "Feminine"].contains(style),
               env["DMX_DEMO_OPEN"] == "1" {
                if !model.stage.items.contains(where: { $0.prop == .performer }) { model.addProp(.performer) }
                if let id = model.stage.items.first(where: { $0.prop == .performer })?.id {
                    model.selectedStageItem = id
                    model.updateStageItem(id) {
                        var appearance = PerformerAppearance()
                        appearance.bodyStyle = style
                        appearance.skin = Int(env["DMX_DEMO_SKIN"] ?? "2") ?? 2
                        $0.performerAppearance = appearance
                    }
                    studioFace = env["DMX_DEMO_FACE"] == "1"
                    studioAngle = Double(env["DMX_DEMO_ANGLE"] ?? "0") ?? 0
                    charactersOpen = true
                }
            }
        }
        .onReceive(diagnosticCaptureTimer) { _ in
            guard diagnosticCaptureEnabled, model.playingSongID == nil, !model.outputEnabled else { return }
            _ = try? CharacterCaptureRequests.processOne(enabled: diagnosticCaptureEnabled, playing: model.playingSongID != nil || model.outputEnabled)
        }
        .onChange(of: model.fixtures) { _ in model.ensureStageItems() }
    }
}

/// Fine-tune the selected item: position, height, rotation, size, mounting.
struct StageInspector: View {
    var characterOnly = false
    @EnvironmentObject var model: AppModel
    @AppStorage("stage.savedPerformers.v1") private var savedCharacterData: Data = Data()
    /// Height shown and entered in centimetres or feet and inches (Joseph: "allow choosing height in CM or the other one")
    @AppStorage("characterHeightUnit") private var heightUnit = "ft"
    @State private var characterNotice = ""
    @State private var characterPreviewOpen = false
    @State private var characterFaceCloseup = false
    @State private var characterPreviewAngle: Double = 0
    private var savedCharacters: [SavedPerformer] {
        (try? JSONDecoder().decode([SavedPerformer].self, from: savedCharacterData)) ?? []
    }
    private func storeCharacters(_ entries: [SavedPerformer]) {
        if let data = try? JSONEncoder().encode(entries) { savedCharacterData = data }
    }
    private func applyCharacter(_ character: SavedPerformer, to id: UUID) {
        model.updateStageItem(id) { $0.performerAppearance = character.appearance; $0.performerName = character.name }
        characterNotice = "Loaded " + character.name
    }


    var body: some View {
        Panel {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let id = model.selectedStageItem, let item = model.stage.items.first(where: { $0.id == id }) {
                        let fx = item.fixtureID.flatMap { fid in model.fixtures.first { $0.id == fid } }
                        if !characterOnly {
                        HStack {
                            Image(systemName: item.prop?.icon ?? "lightbulb.fill").foregroundColor(Theme.accent)
                            Text(fx?.name ?? item.prop?.rawValue ?? "Item").font(.headline).lineLimit(1)
                            Spacer()
                            if let fx {
                                Toggle("", isOn: Binding(get: { fx.isOn }, set: { model.setLightOn(fx.id, $0) }))
                                    .toggleStyle(.switch).labelsHidden().help("Turn this light on or off")
                            }
                        }
                        if let fx { Text(fx.profileName).font(.caption2).foregroundColor(Theme.subtle).lineLimit(2) }
                        slider("Left / right", item.x, -8...8, "m") { v in model.updateStageItem(id) { $0.x = v } }
                        slider("Front / back", item.z, -6...10, "m") { v in model.updateStageItem(id) { $0.z = v } }
                        slider("Height", item.y, 0...6, "m") { v in model.updateStageItem(id) { $0.y = v } }
                        slider("Rotation", item.rotation, -180...180, "°") { v in model.updateStageItem(id) { $0.rotation = v } }
                        if let k = item.prop, [.stage, .truss, .trussTower, .circleTruss, .lightStand, .trussFrame, .ledWall, .backdrop].contains(k) {
                            slider(k == .truss ? "Length" : (k == .stage ? "Width" : "Size"), item.size,
                                   k == .truss ? 1...12 : (k == .trussTower || k == .lightStand ? 1...6 : 0.5...3),
                                   k == .stage || k == .circleTruss ? "×" : "m") { v in model.updateStageItem(id) { $0.size = v } }
                        }
                        }
                        if !characterOnly && (item.prop == .stage || item.prop == .cabaretTable) {
                            Divider()
                            Text("Materials Library").font(.headline)
                            let surface = item.woodSurface ?? WoodSurface()
                            Picker("Wood finish", selection: Binding<WoodFinish?>(get: { item.woodSurface?.finish ?? (item.prop == .cabaretTable ? .walnut : nil) }, set: { value in
                                model.updateStageItem(id) { entry in
                                    if let value { var settings = entry.woodSurface ?? WoodSurface(); settings.finish = value; entry.woodSurface = settings }
                                    else { entry.woodSurface = nil }
                                }
                            })) {
                                if item.prop == .stage { Text("Original deck").tag(nil as WoodFinish?) }
                                ForEach(WoodFinish.allCases) { finish in Text(finish.rawValue).tag(Optional(finish)) }
                            }
                            if item.woodSurface != nil || item.prop == .cabaretTable {
                                slider("Roughness", surface.roughness, 0.1...1, "") { v in model.updateStageItem(id) { var settings = $0.woodSurface ?? WoodSurface(); settings.roughness = v; $0.woodSurface = settings } }
                                slider("Texture repeat", surface.repeatScale, 0.5...8, "×") { v in model.updateStageItem(id) { var settings = $0.woodSurface ?? WoodSurface(); settings.repeatScale = v; $0.woodSurface = settings } }
                            }
                        }
                        if item.prop == .performer {
                            Divider()
                            Text("Character").font(.headline)
                            if !characterOnly {
                            Button {
                                characterFaceCloseup = false
                                characterPreviewOpen = true
                            } label: { Label("Character Studio", systemImage: "person.crop.rectangle") }
                            .buttonStyle(PillButtonStyle())
                            .sheet(isPresented: $characterPreviewOpen) {
                                if let current = model.stage.items.first(where: { $0.id == id }) {
                                    VStack(alignment: .leading, spacing: 12) {
                                        HStack {
                                            Text(current.performerName ?? "Character Studio").font(.title2.bold())
                                            Spacer()
                                            Picker("View", selection: $characterFaceCloseup) {
                                                Text("Full body").tag(false)
                                                Text("Face").tag(true)
                                            }.pickerStyle(.segmented).frame(width: 200)
                                            Button("Done") { characterPreviewOpen = false }.keyboardShortcut(.defaultAction)
                                        }
                                        HStack(alignment: .top, spacing: 20) {
                                            VStack {
                                                CharacterModelPreview(appearance: current.performerAppearance ?? PerformerAppearance(), faceCloseup: characterFaceCloseup, rotation: characterPreviewAngle)
                                                    .frame(minWidth: 420, minHeight: 420)
                                                    .overlay(alignment: .bottomTrailing) { CharacterPreviewNavPad() }
                                                HStack {
                                                    Button("Front") { characterPreviewAngle = 0 }
                                                    Button("Left") { characterPreviewAngle = -90 }
                                                    Button("Right") { characterPreviewAngle = 90 }
                                                    Button("Back") { characterPreviewAngle = 180 }
                                                }.buttonStyle(PillButtonStyle())
                                                Slider(value: $characterPreviewAngle, in: -180...180)
                                            }
                                            .onChange(of: characterFaceCloseup) { isFace in if isFace { characterPreviewAngle = 0 } }
                                            ScrollView {
                                                VStack(alignment: .leading, spacing: 14) {
                                                    let a = current.performerAppearance ?? PerformerAppearance()
                                                    Text("Appearance").font(.headline)
                                                    TextField("Character name", text: Binding(get: { current.performerName ?? "" }, set: { v in model.updateStageItem(id) { $0.performerName = v } }))
                                                    if a.modelPath == nil {
                                                        Picker("Body style", selection: Binding(get: { a.bodyStyle ?? "Masculine" }, set: { v in model.updateStageItem(id) { var p = $0.performerAppearance ?? PerformerAppearance(); p.bodyStyle = v; $0.performerAppearance = p } })) {
                                                            ForEach(["Masculine", "Feminine", "Androgynous"], id: \.self) { Text($0 == "Androgynous" ? "Gender-neutral" : $0).tag($0) }
                                                        }
                                                        SkinToneGrid(selected: a.skinHex) { hex in model.updateStageItem(id) { var p = $0.performerAppearance ?? PerformerAppearance(); p.skinHex = hex; $0.performerAppearance = p } }
                                                        EyeColorGrid(selected: a.eyeHex) { hex in model.updateStageItem(id) { var p = $0.performerAppearance ?? PerformerAppearance(); p.eyeHex = hex; $0.performerAppearance = p } }
                                                        Text("Body shape, height and build reshape the character; clothes and hair refit automatically.").font(.caption).foregroundColor(Theme.subtle)
                                                        if let credits = Bundle.main.resourceURL?.appendingPathComponent("Characters/MakeHuman/CREDITS.md"),
                                                           FileManager.default.fileExists(atPath: credits.path) {
                                                            Button("Character asset credits") { NSWorkspace.shared.open(credits) }
                                                                .buttonStyle(.link).font(.caption)
                                                        }
                                                    }
                                                    heightSlider(a.height) { v in model.updateStageItem(id) { var p = $0.performerAppearance ?? PerformerAppearance(); p.height = v; $0.performerAppearance = p } }
                                                    slider("Body build", a.build, 0.7...1.4, "×") { v in model.updateStageItem(id) { var p = $0.performerAppearance ?? PerformerAppearance(); p.build = v; $0.performerAppearance = p } }
                                                    Divider()
                                                    Text("Hairstyle, hair color, skin tone and outfit color are set in the panel on the right.").font(.caption).foregroundColor(Theme.subtle)
                                                }
                                                .padding(.trailing, 8)
                                            }
                                            .frame(width: 250)
                                        }
                                        Text("Drag to rotate · scroll to zoom.")
                                            .font(.caption).foregroundColor(Theme.subtle)
                                        HStack {
                                            Menu("Choose starter") {
                                                ForEach(SavedPerformer.starters) { p in Button(p.name) { applyCharacter(p, to: id) } }
                                                if !SavedPerformer.photoLooks.isEmpty {
                                                    Section("From photos") {
                                                        ForEach(SavedPerformer.photoLooks) { p in Button(p.name) { applyCharacter(p, to: id) } }
                                                    }
                                                }
                                            }
                                            Menu("My characters") {
                                                ForEach(savedCharacters) { p in Button(p.name) { applyCharacter(p, to: id) } }
                                            }
                                            Spacer()
                                            let a = current.performerAppearance ?? PerformerAppearance()
                                            Text(a.role.rawValue).foregroundColor(Theme.subtle)
                                        }
                                    }.padding(20).frame(width: 860, height: 590)
                                }
                            }

                            }
                            let appearance = item.performerAppearance ?? PerformerAppearance()
                            Button("Import 3D Character…") {
                                let panel = NSOpenPanel()
                                panel.allowedFileTypes = ["usdz"]
                                panel.allowsMultipleSelection = false
                                panel.canChooseDirectories = false
                                guard panel.runModal() == .OK, let url = panel.url else { return }
                                do {
                                    let fm = FileManager.default
                                    let dir = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                                        .appendingPathComponent("DMX Studio/Character Assets", isDirectory: true)
                                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                                    let copy = dir.appendingPathComponent(UUID().uuidString + ".usdz")
                                    try fm.copyItem(at: url, to: copy)
                                    model.updateStageItem(id) {
                                        var a = $0.performerAppearance ?? PerformerAppearance()
                                        a.modelPath = copy.path; $0.performerAppearance = a
                                        $0.performerName = url.deletingPathExtension().lastPathComponent
                                    }
                                    characterNotice = "Imported 3D model. Save Character to reuse it."
                                } catch { characterNotice = error.localizedDescription }
                            }.buttonStyle(PillButtonStyle())
                            if appearance.modelPath != nil {
                                Text("Imported mesh · appearance is authored in the asset.").font(.caption).foregroundColor(Theme.subtle)
                                Button("Use built-in character instead") {
                                    model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.modelPath = nil; $0.performerAppearance = a }
                                }
                            }
                            Menu("Choose a character") {
                                Section("Starter characters") {
                                    ForEach(SavedPerformer.starters) { p in
                                        Button(p.name) { applyCharacter(p, to: id) }
                                    }
                                }
                                if !SavedPerformer.photoLooks.isEmpty {
                                    Section("From photos") {
                                        ForEach(SavedPerformer.photoLooks) { p in Button(p.name) { applyCharacter(p, to: id) } }
                                    }
                                }
                                Section("My characters") {
                                    if savedCharacters.isEmpty { Text("No saved characters yet") }
                                    ForEach(savedCharacters) { p in
                                        Button(p.name) { applyCharacter(p, to: id) }
                                    }
                                }
                                Divider()
                                Button("Create from scratch") {
                                    model.updateStageItem(id) {
                                        // Truly from scratch: base body in a plain base layer, barefoot, no hair or accessories.
                                        var blank = PerformerAppearance()
                                        blank.clothingStyle = "Base"; blank.hair = .bald; blank.accessory = "None"
                                        $0.performerAppearance = blank; $0.performerName = "New Character"
                                    }
                                    characterNotice = ""
                                }
                            }
                            Button("Move to Center Stage") {
                                guard let deck = model.stage.items.first(where: { $0.prop == .stage }) else {
                                    characterNotice = "No stage platform found."; return
                                }
                                model.updateStageItem(id) {
                                    $0.x = deck.x; $0.z = deck.z
                                    $0.y = deck.y + 0.60; $0.rotation = deck.rotation
                                }
                                characterNotice = "Character moved to center stage."
                            }
                            .buttonStyle(PillButtonStyle())
                            TextField("Character name", text: Binding(get: { item.performerName ?? "" }, set: { v in model.updateStageItem(id) { $0.performerName = v } }))
                            Button {
                                let name = (item.performerName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !name.isEmpty else { characterNotice = "Enter a character name first."; return }
                                var entries = savedCharacters
                                if let index = entries.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                                    entries[index].appearance = appearance
                                } else {
                                    entries.append(SavedPerformer(name: name, appearance: appearance))
                                }
                                storeCharacters(entries)
                                characterNotice = "Saved " + name
                            } label: { Label("Save Character", systemImage: "square.and.arrow.down") }
                            .buttonStyle(PillButtonStyle())
                            if !savedCharacters.isEmpty {
                                Menu("Manage saved characters") {
                                    ForEach(savedCharacters) { p in
                                        Button("Duplicate " + p.name) {
                                            var copy = p; copy.id = UUID()
                                            let existing = Set(savedCharacters.map { $0.name.lowercased() })
                                            var n = 1
                                            repeat { copy.name = p.name + " Copy" + (n == 1 ? "" : " " + String(n)); n += 1 } while existing.contains(copy.name.lowercased())
                                            storeCharacters(savedCharacters + [copy])
                                            applyCharacter(copy, to: id)
                                        }
                                    }
                                }
                            }
                            if !characterNotice.isEmpty { Text(characterNotice).font(.caption).foregroundColor(Theme.subtle) }

                            performanceControls(appearance, id: id)
                            bodyControls(appearance, id: id)
                            wardrobeControls(appearance, id: id)
                            complexionControls(appearance, id: id)
                            measurementControls(appearance, id: id)
                            faceControls(appearance, id: id)
                        }
                        if fx?.colorWheel != nil {
                            Picker("", selection: Binding(get: { item.onStand ?? true }, set: { v in
                                model.updateStageItem(id) { $0.onStand = v; if !v && $0.y == 0 { $0.y = 0.6 } }
                            })) {
                                Text("On its stand").tag(true)
                                Text("Off the stand").tag(false)
                            }
                            .pickerStyle(.segmented).labelsHidden()
                            Text("Off the stand, put it on the stage edge, a table or hang it from a truss.")
                                .font(.caption2).foregroundColor(Theme.subtle)
                            // the iris and focus knobs on the real light: set these to match so the preview shows the same circle
                            HStack {
                                Text("Circle size").frame(width: 80, alignment: .leading)
                                Slider(value: Binding(get: { item.spotIris ?? 1 }, set: { v in model.updateStageItem(id) { $0.spotIris = v } }), in: 0.2...1)
                            }
                            HStack {
                                Text("Focus").frame(width: 80, alignment: .leading)
                                Slider(value: Binding(get: { item.spotFocus ?? 0 }, set: { v in model.updateStageItem(id) { $0.spotFocus = v } }), in: 0...1)
                                Text((item.spotFocus ?? 0) < 0.15 ? "Sharp" : (item.spotFocus ?? 0) > 0.7 ? "Soft" : "Medium").font(.caption).frame(width: 50)
                            }
                            Text("Iris and focus are knobs on the light itself — set these to match them. Colour comes from the show over DMX.")
                                .font(.caption2).foregroundColor(Theme.subtle)
                        }
                        if item.fixtureID != nil {
                            Toggle("Hang upside down (on a truss)", isOn: Binding(get: { item.hanging }, set: { v in model.updateStageItem(id) { $0.hanging = v } }))
                            HStack {
                                Button("On the stage floor") { model.updateStageItem(id) { $0.y = 0.6; $0.hanging = false; $0.upright = nil }; model.syncMount(id) }
                                Button("On the truss") { model.updateStageItem(id) { $0.y = 3.3; $0.hanging = true; $0.upright = nil }; model.syncMount(id) }
                                Button("Upright on a truss leg") { model.updateStageItem(id) { $0.y = 1.2; $0.hanging = false; $0.upright = true }; model.syncMount(id) }
                                    .help("Standing on end with the foot brackets: the tilt sweeps the beams side to side")
                            }
                            .font(.caption)
                        }
                        if !characterOnly {
                        Divider()
                        Button(role: .destructive) { model.deleteStageItem(id) } label: {
                            Label(item.fixtureID != nil ? "Remove light from session" : "Remove from venue", systemImage: "trash")
                        }
                        }
                    } else {
                        Text("Nothing selected").font(.headline)
                        Text("Click a light or a prop in the 3D view to select it, then drag it across the floor. Use Add to put in more lights, truss, stands, a mic stand, speakers, a DJ booth or a performer.")
                            .font(.caption).foregroundColor(Theme.subtle)
                        Divider()
                        Button("Reset to starter venue") {
                            model.stage = StageLayout.starter(for: model.fixtures)
                            model.selectedStageItem = nil
                        }
                        Text("The venue is saved with this session.").font(.caption2).foregroundColor(Theme.subtle)
                    }
                }
            }
        }
    }

    @ViewBuilder private func performanceControls(_ appearance: PerformerAppearance, id: UUID) -> some View {
                            Divider()
                            Text("Performance").font(.headline)
                            Picker("Role", selection: Binding(get: { appearance.role }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.role = v; $0.performerAppearance = a } })) {
                                ForEach(PerformerRole.allCases) { Text($0.rawValue).tag($0) }
                            }

    }

    @ViewBuilder private func bodyControls(_ appearance: PerformerAppearance, id: UUID) -> some View {
                            Divider()
                            Text("Body & proportions").font(.headline)
                            Picker("Body shape", selection: Binding(get: { appearance.bodyStyle ?? "Masculine" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.bodyStyle = v; $0.performerAppearance = a } })) {
                                ForEach(["Masculine","Feminine","Androgynous"], id: \.self) { Text($0 == "Androgynous" ? "Gender-neutral" : $0).tag($0) }
                            }

    }

    @ViewBuilder private func wardrobeControls(_ appearance: PerformerAppearance, id: UUID) -> some View {
                            Divider()
                            Text("Wardrobe & accessories").font(.headline)
                            Picker("Clothing", selection: Binding(get: { appearance.clothingStyle ?? "Casual" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.clothingStyle = v; $0.performerAppearance = a } })) {
                                ForEach(["Base","Casual","Rock Jacket","Punk","Glam","Formal","Fantasy"], id: \.self) { Text($0).tag($0) }
                            }
                            Picker("Dress / suit", selection: Binding(get: { appearance.outfitItem ?? "Auto" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.outfitItem = v == "Auto" ? nil : v; $0.performerAppearance = a } })) {
                                Text("Auto (from the clothing style)").tag("Auto")
                                ForEach(MHLibrary.shared.map { MHCharacter.outfitChoices(lib: $0) } ?? [], id: \.self) { Text(MHCharacter.displayName($0)).tag($0) }
                            }
                            Picker("Accessory", selection: Binding(get: { appearance.accessory ?? "None" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.accessory = v; $0.performerAppearance = a } })) {
                                ForEach(["None","Top Hat","Baseball Cap","Baseball Cap (backwards)","Glasses","Choker","Tattoo Choker","Lace Choker","Layered Chokers","Wings","Clear Fairy Wings"], id: \.self) { Text($0).tag($0) }
                            }
                            Toggle("Dress flowers", isOn: Binding(get: { appearance.dressFlowers ?? false }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.dressFlowers = v ? true : nil; $0.performerAppearance = a } }))
                            Picker("Hair flowers", selection: Binding(get: { appearance.hairFlowers ?? "None" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.hairFlowers = v == "None" ? nil : v; $0.performerAppearance = a } })) {
                                ForEach(MHCharacter.hairFlowerOptions, id: \.self) { Text($0).tag($0) }
                            }
                            if (appearance.accessory ?? "").contains("Choker") {
                                Picker("Charm", selection: Binding(get: { appearance.chokerCharm ?? (appearance.accessory == "Lace Choker" ? "Heart" : "None") }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.chokerCharm = v; $0.performerAppearance = a } })) {
                                    ForEach(["None","Heart","Crystal","Gem"], id: \.self) { Text($0).tag($0) }
                                }
                            }
                            let uw = MHLibrary.shared.map { MHCharacter.underwearChoices(lib: $0) } ?? (bottoms: [], tops: [])
                            Picker("Underwear bottom", selection: Binding(get: { appearance.underwearBottom ?? "None" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.underwearBottom = v == "None" ? nil : v; $0.performerAppearance = a } })) {
                                Text("None").tag("None")
                                ForEach(uw.bottoms, id: \.self) { Text(MHCharacter.displayName($0)).tag($0) }
                            }
                            Picker("Underwear top", selection: Binding(get: { appearance.underwearTop ?? "None" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.underwearTop = v == "None" ? nil : v; $0.performerAppearance = a } })) {
                                Text("None").tag("None")
                                ForEach(uw.tops, id: \.self) { Text(MHCharacter.displayName($0)).tag($0) }
                            }
                            Picker("Facial hair", selection: Binding(get: { appearance.facialHair ?? "None" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.facialHair = v == "None" ? nil : v; $0.performerAppearance = a } })) {
                                Text("None").tag("None")
                                ForEach(MHLibrary.shared.map { MHCharacter.choices("facialhair", lib: $0) } ?? [], id: \.self) { Text(MHCharacter.displayName($0)).tag($0) }
                            }
                            Picker("Nails", selection: Binding(get: { appearance.nails ?? "None" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.nails = v == "None" ? nil : v; $0.performerAppearance = a } })) {
                                Text("None").tag("None")
                                ForEach(MHLibrary.shared.map { MHCharacter.choices("nails", lib: $0) } ?? [], id: \.self) { Text(MHCharacter.displayName($0)).tag($0) }
                            }
                            if appearance.nails != nil {
                                Picker("Nail colour", selection: Binding(get: { appearance.tints?["nails"] ?? "Natural" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); var t = a.tints ?? [:]; t["nails"] = v == "Natural" ? nil : v; a.tints = t; $0.performerAppearance = a } })) {
                                    ForEach([("Natural", "Natural"), ("#0B0B0D", "Black"), ("#9E0B1F", "Red"), ("#5A0F2E", "Burgundy"), ("#E8B4C0", "Pink"), ("#F2EEE8", "White"), ("#2B3A8C", "Blue"), ("#C0C4CC", "Silver"), ("#C9A24B", "Gold")], id: \.0) { Text($0.1).tag($0.0) }
                                }
                            }
                            Picker("Socks", selection: Binding(get: { appearance.socks ?? "None" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.socks = v == "None" ? nil : v; $0.performerAppearance = a } })) {
                                Text("None").tag("None")
                                ForEach(MHLibrary.shared.map { MHCharacter.sockChoices(lib: $0) } ?? [], id: \.self) { Text(MHCharacter.displayName($0)).tag($0) }
                            }
                            if appearance.socks != nil {
                                Picker("Socks and trousers", selection: Binding(get: { appearance.sockLayer ?? "Under" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.sockLayer = v == "Under" ? nil : v; $0.performerAppearance = a } })) {
                                    Text("Socks under trousers").tag("Under"); Text("Socks pulled over trousers").tag("Over")
                                }
                            }
                            Picker("Trouser cuffs", selection: Binding(get: { appearance.trouserCuff ?? "None" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.trouserCuff = v == "None" ? nil : v; $0.performerAppearance = a } })) {
                                ForEach(["None", "Micro cuff", "Single cuff", "Double cuff", "High roll"], id: \.self) { Text($0).tag($0) }
                            }
                            Picker("Trousers & boots", selection: Binding(get: { appearance.trouserHem ?? "Auto" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.trouserHem = v == "Auto" ? nil : v; $0.performerAppearance = a } })) {
                                Text("Auto").tag("Auto"); Text("Tucked into boots").tag("Tucked"); Text("Over the shoes").tag("Over")
                            }
                            ForEach(MHCharacter.fitWarnings(appearance), id: \.self) { w in
                                Label(w, systemImage: "exclamationmark.triangle").font(.caption).foregroundColor(.orange)
                            }
                            Picker("Stance", selection: Binding(get: { appearance.pose ?? "Natural" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.pose = v; $0.performerAppearance = a } })) {
                                ForEach(["Natural","Wide","Performance"], id: \.self) { Text($0).tag($0) }
                            }

    }

    @ViewBuilder private func complexionControls(_ appearance: PerformerAppearance, id: UUID) -> some View {
                            Divider()
                            Text("Hair & complexion").font(.headline)
        // A named cut overrides the general preset. Show that state even on older bald-base saves.
        let customCut = MHCharacter.isCardStyle(appearance.hairItem)
        Picker("Hair", selection: Binding<String>(
            get: { customCut ? "Custom" : appearance.hair.rawValue },
            set: { value in
                guard let preset = PerformerHair(rawValue: value) else { return }
                model.updateStageItem(id) { item in
                    var updated = item.performerAppearance ?? PerformerAppearance()
                    updated.hair = preset
                    updated.hairItem = nil
                    item.performerAppearance = updated
                }
            }
        )) {
            if customCut { Text("Custom hairstyle").tag("Custom") }
            ForEach([PerformerHair.bald] + PerformerHair.allCases.filter { $0 != .bald }) { preset in
                Text(preset == .bald ? "None (bald)" : preset.rawValue).tag(preset.rawValue)
            }
        }
                            Picker("Hairstyle", selection: Binding(get: { appearance.hairItem ?? "Auto" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.hairItem = v == "Auto" ? nil : v; $0.performerAppearance = a } })) {
                                Text("Auto (from Hair)").tag("Auto")
                                ForEach(MHCharacter.cardStyles, id: \.self) { Text($0).tag($0) }
                            }
                            Picker("Hairline", selection: Binding(get: { appearance.hairline ?? "rounded" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.hairline = v == "rounded" ? nil : v; $0.performerAppearance = a } })) {
                                Text("Rounded").tag("rounded")
                                Text("Widow's peak").tag("widowsPeak")
                            }
                            Picker("Hair texture", selection: Binding(get: { appearance.hairTexture ?? "Cut" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.hairTexture = v == "Cut" ? nil : v; $0.performerAppearance = a } })) {
                                Text("As the cut").tag("Cut")
                                ForEach(HairCore.CurlPattern.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                            }
                            Picker("Hair color style", selection: Binding(get: { appearance.hairColorStyle ?? "Natural" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.hairColorStyle = v == "Natural" ? nil : v; $0.performerAppearance = a } })) {
                                ForEach(MHCharacter.hairColorStyles, id: \.self) { Text($0).tag($0) }
                            }
                            DisclosureGroup("Hair details") {
                                HairDetailsView(appearance: appearance) { new in model.updateStageItem(id) { $0.performerAppearance = new } }
                            }
                            Picker("Eyebrows", selection: Binding(get: { appearance.eyebrows ?? ((appearance.bodyStyle ?? "Masculine") == "Feminine" ? "Mind Eyebrows 09" : "Mind Eyebrows 08") }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.eyebrows = v; $0.performerAppearance = a } })) {
                                ForEach(MHLibrary.shared.map { MHCharacter.choices("eyebrows", lib: $0) } ?? [], id: \.self) { Text(MHCharacter.displayName($0)).tag($0) }
                            }
                            DisclosureGroup("Face shape") {
                                ShapeSlidersView(appearance: appearance, face: true) { new in model.updateStageItem(id) { $0.performerAppearance = new } }
                            }
                            DisclosureGroup("Body shape") {
                                ShapeSlidersView(appearance: appearance, face: false) { new in model.updateStageItem(id) { $0.performerAppearance = new } }
                            }
                            Picker("Eyelashes", selection: Binding(get: { appearance.eyelashes ?? "Eyelashes01" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.eyelashes = v; $0.performerAppearance = a } })) {
                                ForEach(MHLibrary.shared.map { MHCharacter.choices("eyelashes", lib: $0) } ?? [], id: \.self) { Text(MHCharacter.displayName($0)).tag($0) }
                            }
                            Picker("Skin texture", selection: Binding(get: { appearance.skinTexture ?? "Auto" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.skinTexture = v == "Auto" ? nil : v; $0.performerAppearance = a } })) {
                                Text("Auto (matches the tone)").tag("Auto")
                                ForEach(MHLibrary.shared.map { $0.skins.filter(\.extra).map(\.name) } ?? [], id: \.self) { Text(MHCharacter.displayName($0)).tag($0) }
                            }
                            SkinToneGrid(selected: appearance.skinHex) { hex in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.skinHex = hex; $0.performerAppearance = a } }
                            EyeColorGrid(selected: appearance.eyeHex) { hex in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.eyeHex = hex; $0.performerAppearance = a } }
                            Picker("Outfit", selection: Binding(get: { appearance.outfit }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.outfit = v; $0.performerAppearance = a } })) {
                                ForEach(Array(["Black", "Red", "Blue", "White", "Purple", "Green", "Butter yellow", "Blush pink"].enumerated()), id: \.offset) { i, name in Text(name).tag(i) }
                            }
                            Picker("Hair color", selection: Binding(get: { appearance.hairColor }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.hairColor = v; $0.performerAppearance = a } })) {
                                ForEach(Array(["Black", "Brown", "Blonde", "Red", "Blue", "Silver"].enumerated()), id: \.offset) { i, name in Text(name).tag(i) }
                            }

    }

    @ViewBuilder private func measurementControls(_ appearance: PerformerAppearance, id: UUID) -> some View {
                            Divider()
                            Text("Measurements").font(.headline)
                            let inches = Int((appearance.height / 0.0254).rounded())
                            let heightFeet = inches / 12
                            let heightInches = inches % 12
                            let heightCentimeters = Int((appearance.height * 100).rounded())
                            let setHeight: (Double) -> Void = { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.height = min(2.1, max(1.4, v)); $0.performerAppearance = a } }
                            HStack {
                                Text("Height").font(.caption)
                                Picker("", selection: $heightUnit) { Text("ft / in").tag("ft"); Text("cm").tag("cm") }
                                    .pickerStyle(.segmented).labelsHidden().frame(width: 110)
                                Spacer()
                                if heightUnit == "cm" {
                                    Stepper("\(heightCentimeters) cm", value: Binding(get: { heightCentimeters }, set: { setHeight(Double($0) / 100) }), in: 140...210)
                                        .font(.caption).monospacedDigit()
                                } else {
                                    Stepper("\(heightFeet) ft", value: Binding(get: { heightFeet }, set: { setHeight(Double($0 * 12 + heightInches) * 0.0254) }), in: 4...6)
                                        .font(.caption).monospacedDigit()
                                    Stepper("\(heightInches) in", value: Binding(get: { heightInches }, set: { v in
                                        // past 11 in rolls into the next foot (and back)
                                        let total = heightFeet * 12 + v; setHeight(Double(total) * 0.0254) }), in: -1...12)
                                        .font(.caption).monospacedDigit()
                                }
                            }
                            Slider(value: Binding(get: { appearance.height }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.height = v; $0.performerAppearance = a } }), in: 1.4...2.1, step: 0.01)
                            let heightRatio: Double = appearance.height / 1.75
                            let baseWeight: Double = 73.0 * heightRatio * heightRatio
                            let estimatedWeight: Double = baseWeight * appearance.build
                            let pounds = Int(estimatedWeight * 2.20462)
                            let kilograms = Int(estimatedWeight)
                            let weightRange: ClosedRange<Double> = (baseWeight * 0.7)...(baseWeight * 1.4)
                            let weightBinding = Binding<Double>(get: { estimatedWeight }, set: { value in
                                model.updateStageItem(id) { item in
                                    var a = item.performerAppearance ?? PerformerAppearance()
                                    let ratio: Double = a.height / 1.75
                                    let baseline: Double = 73.0 * ratio * ratio
                                    a.build = min(1.4, max(0.7, value / baseline))
                                    item.performerAppearance = a
                                }
                            })
                            Text("Estimated weight: \(pounds) lb · \(kilograms) kg").font(.caption)
                            Slider(value: weightBinding, in: weightRange)
                            Text("Weight is an approximate visual build control, not a physical simulation.").font(.caption2).foregroundColor(Theme.subtle)

    }

    @ViewBuilder private func faceControls(_ appearance: PerformerAppearance, id: UUID) -> some View {
                            Divider()
                            Text("Face").font(.headline)
                            // the ear itself (elf ears are a kind of ear, not something worn)
                            Picker("Ears", selection: Binding(get: { (appearance.elfEars ?? false) ? (appearance.elfEarStyle ?? "Subtle") : "Human" }, set: { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.elfEars = v == "Human" ? nil : true; a.elfEarStyle = (v == "Human" || v == "Subtle") ? nil : v; $0.performerAppearance = a } })) {
                                ForEach(MHCharacter.earOptions, id: \.self) { Text($0 == "Human" ? "Human" : "Elf – \($0)").tag($0) }
                            }
                            Text("Independent face meshes are not available for the current bundled models. Use Face view to inspect the authored face.").font(.caption).foregroundColor(Theme.subtle)
                            slider("Body build", appearance.build, 0.7...1.4, "×") { v in model.updateStageItem(id) { var a = $0.performerAppearance ?? PerformerAppearance(); a.build = v; $0.performerAppearance = a } }
    }

    /// Height in the chosen unit (cm, or ft and in), 1 cm steps
    private func heightText(_ m: Double) -> String {
        if heightUnit == "cm" { return "\(Int((m * 100).rounded())) cm" }
        let inches = Int((m / 0.0254).rounded())
        return "\(inches / 12) ft \(inches % 12) in"
    }
    private func heightSlider(_ value: Double, set: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Height").font(.caption)
                Picker("", selection: $heightUnit) { Text("ft / in").tag("ft"); Text("cm").tag("cm") }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 100)
                Spacer()
                Text(heightText(value)).font(.caption).monospacedDigit().foregroundColor(Theme.subtle)
            }
            Slider(value: Binding(get: { value }, set: { set(($0 * 100).rounded() / 100) }), in: 1.4...2.1)
        }
    }

    private func slider(_ label: String, _ value: Double, _ range: ClosedRange<Double>, _ unit: String, set: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).font(.caption)
                Spacer()
                Text(String(format: "%.1f%@", value, unit)).font(.caption).monospacedDigit().foregroundColor(Theme.subtle)
            }
            Slider(value: Binding(get: { value }, set: { set(($0 * 10).rounded() / 10) }), in: range)
        }
    }
}

/// Real lights on/off. Off = simulate only (the real lights stay dark).
struct RealLightsSwitch: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Button { model.outputEnabled.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: model.outputEnabled ? "lightbulb.fill" : "lightbulb.slash")
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.outputEnabled ? "LIVE" : "GO LIVE").font(.system(size: 12, weight: .bold))
                    Text(model.outputEnabled ? "Lights follow the app · click for preview" : "Preview only · lights untouched").font(.system(size: 9)).opacity(0.8)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(model.outputEnabled ? Color.green.opacity(0.25) : Color.orange.opacity(0.3)))
            .overlay(Capsule().stroke(model.outputEnabled ? Color.green.opacity(0.6) : Color.orange.opacity(0.7)))
        }
        .buttonStyle(.plain)
        .help("Live: your lights follow the app. Preview: shows play on screen only and your lights are left alone")
    }
}

// MARK: - The rendered stage

struct StageCanvas: View {
    @EnvironmentObject var model: AppModel
    let editing: Bool
    /// Small corner preview: a close-up where the lights themselves stay visible, with shorter, wider rays
    var compact = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                SwiftUI.TimelineView(.animation(minimumInterval: 1.0 / 30, paused: false)) { tl in
                    Canvas { ctx, size in
                        draw(ctx: ctx, size: size, time: tl.date.timeIntervalSinceReferenceDate)
                    }
                }
                if editing {
                    ForEach(model.fixtures) { fx in
                        let p = model.placement(for: fx)
                        let isBar = fx.headCount > 1
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                            .foregroundColor(Theme.accent)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.accent.opacity(0.12)))
                            .frame(width: isBar ? geo.size.width * 0.17 + 16 : 44, height: 40)
                            .overlay(Text(fx.name).font(.system(size: 10, weight: .bold)).offset(y: 30))
                            .position(x: p.x * geo.size.width, y: p.y * geo.size.height)
                            .gesture(DragGesture().onChanged { v in
                                model.setPlacement(fx.id,
                                                   x: min(0.97, max(0.03, Double(v.location.x / geo.size.width))),
                                                   y: min(0.97, max(0.05, Double(v.location.y / geo.size.height))))
                            })
                            .contextMenu {
                                ForEach(StageMount.allCases) { m in
                                    Button {
                                        model.setPlacement(fx.id, mount: m)
                                    } label: {
                                        Text((p.mount == m ? "✓ " : "") + m.rawValue)
                                    }
                                }
                            }
                    }
                }
            }
        }
        .frame(minHeight: 380)
    }

    // MARK: drawing

    private func draw(ctx: GraphicsContext, size: CGSize, time: Double) {
        let w = size.width, h = size.height
        let horizon = h * 0.62

        // Room: back wall + floor
        ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: horizon)),
                 with: .linearGradient(Gradient(colors: [Color(white: 0.02), Color(red: 0.06, green: 0.06, blue: 0.09)]),
                                       startPoint: .zero, endPoint: CGPoint(x: 0, y: horizon)))
        var floor = Path()
        floor.move(to: CGPoint(x: w * 0.07, y: horizon))
        floor.addLine(to: CGPoint(x: w * 0.93, y: horizon))
        floor.addLine(to: CGPoint(x: w, y: h))
        floor.addLine(to: CGPoint(x: 0, y: h))
        floor.closeSubpath()
        ctx.fill(floor, with: .linearGradient(Gradient(colors: [Color(white: 0.09), Color(white: 0.03)]),
                                              startPoint: CGPoint(x: 0, y: horizon), endPoint: CGPoint(x: 0, y: h)))
        // stage lip
        ctx.fill(Path(CGRect(x: 0, y: h * 0.86, width: w, height: 3)), with: .color(Color.white.opacity(0.06)))
        // truss
        ctx.fill(Path(CGRect(x: w * 0.08, y: h * 0.07, width: w * 0.84, height: 6)), with: .color(Color(white: 0.18)))

        let master = model.blackout ? 0 : model.master
        let haze = model.haze
        let target = CGPoint(x: w * 0.5, y: h * 0.7)

        var glow = ctx
        glow.blendMode = .plusLighter

        // close-up layout: lights spread in a row (floor ones low, hanging ones high), big enough to see
        func sameType(_ f: Fixture) -> Int { model.fixtures.filter { $0.isOn && $0.profileName == f.profileName && $0.layout == f.layout }.count }
        // one light of each type (e.g. one beam bar, one followspot), not two copies of the same light
        let shown: [Int] = {
            var seen = Set<String>(); var out: [Int] = []
            for i in model.fixtures.indices where i < model.preview.count && model.fixtures[i].isOn {
                let f = model.fixtures[i]
                if !compact || seen.insert(f.profileName + "|" + f.layout).inserted { out.append(i) }
            }
            return out
        }()
        func compactOrigin(_ i: Int, _ p: StagePlacement) -> CGPoint {
            let k = shown.firstIndex(of: i) ?? 0
            let x = w * (CGFloat(k) + 0.5) / CGFloat(max(1, shown.count))
            switch p.mount {
            case .hanging: return CGPoint(x: x, y: h * 0.14)
            case .frontOfHouse: return CGPoint(x: x, y: h * 0.88)
            case .upright: return CGPoint(x: x, y: h * 0.55)
            case .floor: return CGPoint(x: x, y: h * 0.80)
            }
        }
        for (i, fx) in model.fixtures.enumerated() {
            guard i < model.preview.count else { continue }
            if compact && !shown.contains(i) { continue }
            let rf = model.preview[i]
            let p = model.placement(for: fx)
            let origin = compact ? compactOrigin(i, p) : CGPoint(x: p.x * w, y: p.y * h)

            // Strobe flicker
            var gate = 1.0
            if rf.strobe > 0 {
                let hz = 6 + 8 * rf.strobe
                gate = Int(time * hz * 2) % 2 == 0 ? 1 : 0
            }

            let n = max(1, rf.heads.count)
            let barWidth = n > 1 ? (compact ? min(w * 0.82 / CGFloat(max(1, shown.count)), w * 0.44) : w * 0.17) : 0
            if compact {
                // the light's body first, so the lenses and rays sit on it
                if n > 1 {
                    let r = p.mount == .upright
                        ? CGRect(x: origin.x - 7, y: origin.y - barWidth / 2 - 5, width: 14, height: barWidth + 10)
                        : CGRect(x: origin.x - barWidth / 2 - 5, y: origin.y - 6, width: barWidth + 10, height: 14)
                    ctx.fill(Path(roundedRect: r, cornerRadius: 4), with: .color(Color(white: 0.2)))
                } else {
                    ctx.fill(Path(roundedRect: CGRect(x: origin.x - 11, y: origin.y - 9, width: 22, height: 22), cornerRadius: 5),
                             with: .color(Color(white: 0.2)))
                }
            }
            for hIdx in 0..<n {
                let st = hIdx < rf.heads.count ? rf.heads[hIdx] : .off
                let level = st.intensity * master * gate
                let along = n > 1 ? -barWidth / 2 + barWidth * (CGFloat(hIdx) + 0.5) / CGFloat(n) : 0
                // upright bars: lenses stacked bottom to top
                let head = p.mount == .upright ? CGPoint(x: origin.x, y: origin.y - along) : CGPoint(x: origin.x + along, y: origin.y)

                // Beam direction
                var angle: Double
                var length: Double
                var spread: Double = n > 1 ? 4.5 : 9          // degrees (SHEHDS lens is 8°)
                // Tilt turns the head front to back (the SHEHDS bar: 180°, no side to side). This view
                // looks at the stage from the front, so a tilt shows as the beam leaning toward you or
                // away: shorter and wider the further it tilts. Only lights with pan swing sideways.
                let hasPan = fx.channels.contains(.role(.pan, head: 0))
                let side = hasPan ? (rf.pan - 0.5) * 120 : 0
                // A rigid beam bar has one tilt axis: all lenses remain parallel.
                // Represent depth using a shared projected length, never per-lens fan angles.
                let a = (rf.tilt - 0.5) * .pi
                let toward = sin(a)                     // + toward the audience, − away
                let up = cos(a)
                let fanX = 0.0
                let downY = toward > 0 ? toward * 0.45 : 0
                let lenK = toward > 0 ? 1 + toward * 0.35 : max(0.22, 1 + toward * 0.75)
                switch p.mount {
                case .floor:
                    angle = atan2(-up + downY, fanX) * 180 / .pi + side
                    length = Double(h) * (compact ? 0.78 : 1.1) * lenK
                case .hanging:
                    angle = atan2(up - downY, fanX) * 180 / .pi + side
                    length = Double(h) * (compact ? 0.7 : 0.9) * lenK
                case .upright:
                    // tilt turns the head around the upright bar: from facing you (short), out to the
                    // left or right (full length) — the crossing sweeps on a truss leg
                    let a = (rf.tilt - 0.5) * .pi
                    let sideways = max(0.14, abs(sin(a)))
                    angle = sin(a) >= 0 ? -8 : 188
                    length = Double(w) * (compact ? 0.62 : 0.5) * sideways
                case .frontOfHouse:
                    angle = atan2(Double(target.y - head.y), Double(target.x - head.x)) * 180 / .pi
                    length = Double(hypot(target.x - head.x, target.y - head.y)) * 1.05
                    spread = 7
                }
                if compact { spread *= 1.8 }
                guard level > 0.01 else {
                    // dark lens
                    ctx.fill(Path(ellipseIn: CGRect(x: head.x - 4, y: head.y - 4, width: 8, height: 8)), with: .color(Color(white: 0.15)))
                    continue
                }
                let col = st.color.color
                let rad = angle * .pi / 180
                let end = CGPoint(x: head.x + CGFloat(cos(rad) * length), y: head.y + CGFloat(sin(rad) * length))
                let halfW = CGFloat(tan(spread / 2 * .pi / 180) * length)
                let nx = CGFloat(-sin(rad)), ny = CGFloat(cos(rad))
                var beam = Path()
                beam.move(to: CGPoint(x: head.x + nx * 3, y: head.y + ny * 3))
                beam.addLine(to: CGPoint(x: end.x + nx * halfW, y: end.y + ny * halfW))
                beam.addLine(to: CGPoint(x: end.x - nx * halfW, y: end.y - ny * halfW))
                beam.addLine(to: CGPoint(x: head.x - nx * 3, y: head.y - ny * 3))
                beam.closeSubpath()
                glow.fill(beam, with: .linearGradient(
                    Gradient(colors: [col.opacity(0.85 * level * haze), col.opacity(0.25 * level * haze), col.opacity(0)]),
                    startPoint: head, endPoint: end))

                // Where the light lands
                if p.mount == .frontOfHouse {
                    let r = CGFloat(tan(spread / 2 * .pi / 180) * length) * 1.4
                    glow.fill(Path(ellipseIn: CGRect(x: target.x - r, y: target.y - r * 1.2, width: r * 2, height: r * 2.4)),
                              with: .radialGradient(Gradient(colors: [col.opacity(0.7 * level), col.opacity(0)]),
                                                    center: target, startRadius: 0, endRadius: r * 1.2))
                } else if p.mount == .hanging, end.y > horizon {
                    let fy = min(end.y, h * 0.95)
                    let fx2 = head.x + (fy - head.y) / max(0.001, CGFloat(sin(rad))) * CGFloat(cos(rad))
                    glow.fill(Path(ellipseIn: CGRect(x: fx2 - halfW * 0.8, y: fy - halfW * 0.25, width: halfW * 1.6, height: halfW * 0.5)),
                              with: .color(col.opacity(0.35 * level)))
                }

                // Lens glow
                // pointed at you, the lens flares (as in a phone video of the bar)
                let lr: CGFloat = (compact ? 5 : 9) * CGFloat(1 + max(0, toward - 0.4) * 2.2)
                glow.fill(Path(ellipseIn: CGRect(x: head.x - lr, y: head.y - lr, width: lr * 2, height: lr * 2)),
                          with: .radialGradient(Gradient(colors: [Color.white.opacity(level), col.opacity(0.8 * level), col.opacity(0)]),
                                                center: head, startRadius: 0, endRadius: lr))
            }

            if compact {
                let deg = Int(((rf.tilt - 0.5) * 180).rounded())
                ctx.draw(Text("\(sameType(fx) > 1 ? "\(fx.profileName) ×\(sameType(fx))" : fx.name) · tilt \(deg > 0 ? "+" : "")\(deg)°").font(.system(size: 9, weight: .semibold).monospacedDigit())
                            .foregroundColor(Color.white.opacity(0.6)),
                         at: CGPoint(x: origin.x, y: origin.y + (p.mount == .hanging ? -16 : p.mount == .upright ? barWidth / 2 + 14 : 18)))
                continue
            }
            // Fixture body + label
            if n > 1 {
                let body = p.mount == .upright
                    ? CGRect(x: origin.x - 5, y: origin.y - barWidth / 2 - 6, width: 10, height: barWidth + 12)
                    : CGRect(x: origin.x - barWidth / 2 - 6, y: origin.y + 6, width: barWidth + 12, height: 10)
                ctx.fill(Path(roundedRect: body, cornerRadius: 3), with: .color(Color(white: 0.16)))
            } else {
                ctx.fill(Path(roundedRect: CGRect(x: origin.x - 9, y: origin.y + 5, width: 18, height: 14), cornerRadius: 3),
                         with: .color(Color(white: 0.16)))
            }
            ctx.draw(Text(fx.name).font(.system(size: 10, weight: .semibold)).foregroundColor(Color.white.opacity(0.55)),
                     at: CGPoint(x: origin.x, y: origin.y + (p.mount == .upright ? barWidth / 2 + 18 : 28)))
        }

        if !model.outputEnabled && !compact {
            ctx.draw(Text("PREVIEW ONLY · your lights aren't being controlled").font(.system(size: 11, weight: .heavy)).foregroundColor(.orange),
                     at: CGPoint(x: w - 12, y: 16), anchor: .trailing)
        }
    }
}


/// On the Stage page: which part of the song is playing (Verse 1, Pre-Chorus, Chorus 2…), what comes next
/// and when, and the look that's on — so you can tell where you are without the timeline.
struct StageSectionBadge: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        CoarseReader(model.coarse) {
            if let id = model.playingSongID, let song = model.song(id), let show = song.activeShow, let t = model.showTimeNow {
                let parts = show.sections.filter { $0.transition == nil && $0.empty != true }
                let cur = parts.last { $0.start <= t + 0.05 }
                let next = parts.first { $0.start > t + 0.05 && base($0.name) != base(cur?.name ?? "") }
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.displayName).font(.system(size: 10)).foregroundColor(Theme.subtle).lineLimit(1)
                        Text(base(cur?.name ?? "—")).font(.system(size: 20, weight: .heavy))
                        if let c = cur {
                            Text("\(c.effect.rawValue) · \(c.level.rawValue)").font(.system(size: 10)).foregroundColor(Theme.subtle)
                        }
                    }
                    if let n = next {
                        Divider().frame(height: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("NEXT").font(.system(size: 9, weight: .heavy)).foregroundColor(Theme.subtle)
                            Text(base(n.name)).font(.system(size: 13, weight: .semibold))
                            Text("in \(Int(max(0, n.start - t).rounded())) s").font(.system(size: 10).monospacedDigit()).foregroundColor(Theme.subtle)
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.6)))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12)))
            }
        }
    }

    /// "Chorus 1 ·2" → "Chorus 1" (a phrase inside a part is still that part)
    private func base(_ n: String) -> String {
        (n.components(separatedBy: "·").first ?? n).trimmingCharacters(in: .whitespaces)
    }
}


/// Skin tone swatches: the 10-tone Monk scale, then a wider set of real tones, light to deep.
struct SkinToneGrid: View {
    var selected: String?
    var pick: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Skin tone").font(.caption).foregroundColor(Theme.subtle)
            row(MHCharacter.monkTones, size: 18)
            Text("More tones").font(.caption2).foregroundColor(Theme.subtle)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(16), spacing: 3), count: 12), alignment: .leading, spacing: 3) {
                ForEach(MHCharacter.moreTones, id: \.self) { swatch($0, size: 16) }
            }
        }
    }
    private func row(_ tones: [String], size: CGFloat) -> some View {
        HStack(spacing: 3) { ForEach(tones, id: \.self) { swatch($0, size: size) } }
    }
    private func swatch(_ hex: String, size: CGFloat) -> some View {
        let c = MHCharacter.color(hex: hex) ?? .gray
        let on = selected?.uppercased() == hex.uppercased()
        return Circle().fill(Color(nsColor: c)).frame(width: size, height: size)
            .overlay(Circle().stroke(on ? Color.accentColor : Color.black.opacity(0.25), lineWidth: on ? 2.5 : 0.5))
            .contentShape(Circle())
            .onTapGesture { pick(hex) }
            .help(hex)
    }
}

/// Iris colour swatches, light blue to near black.
struct EyeColorGrid: View {
    var selected: String?
    var pick: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Eye colour").font(.caption).foregroundColor(Theme.subtle)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(18), spacing: 3), count: 13), alignment: .leading, spacing: 3) {
                ForEach(MHCharacter.eyeColors, id: \.hex) { e in
                    let c = MHCharacter.color(hex: e.hex) ?? .gray
                    let on = (selected ?? MHCharacter.defaultEyeHex).uppercased() == e.hex.uppercased()
                    Circle().fill(Color(nsColor: c)).frame(width: 18, height: 18)
                        .overlay(Circle().fill(Color.black).frame(width: 6, height: 6))
                        .overlay(Circle().stroke(on ? Color.accentColor : Color.black.opacity(0.25), lineWidth: on ? 2.5 : 0.5))
                        .contentShape(Circle())
                        .onTapGesture { pick(e.hex) }
                        .help(e.name)
                }
            }
        }
    }
}

/// Face / body shape sliders for Character Studio. Each slider changes the character when you let go
/// (rebuilding the fitted clothes on every drag step would stutter).
struct ShapeSlidersView: View {
    let appearance: PerformerAppearance
    let face: Bool
    let commit: (PerformerAppearance) -> Void
    @State private var live: [String: Double] = [:]

    private func value(_ key: String, _ def: Double = 0) -> Double { live[key] ?? appearance.shapeSliders?[key] ?? def }
    private func set(_ key: String, _ v: Double) {
        var a = appearance; var d = a.shapeSliders ?? [:]
        if abs(v) < 0.02 && key != "body-shape-amount" { d[key] = nil } else { d[key] = (v * 100).rounded() / 100 }
        a.shapeSliders = d.isEmpty ? nil : d
        live[key] = nil
        commit(a)
    }
    private func row(_ key: String, _ label: String, _ range: ClosedRange<Double>, _ def: Double = 0) -> some View {
        HStack {
            Text(label).font(.caption).frame(width: 150, alignment: .leading)
            Slider(value: Binding(get: { value(key, def) }, set: { live[key] = $0 }), in: range) { editing in
                if !editing, let v = live[key] { set(key, v) }
            }
            Text(String(format: "%+.0f", value(key, def) * 100)).font(.caption2).monospacedDigit().frame(width: 34)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // only sliders whose shapes are in the installed character pack (a slider without them would do nothing)
            ForEach(MHCharacter.sliders.filter { s in s.face == face && (MHLibrary.shared.map { lib in (s.minus + s.plus).allSatisfy { lib.hasTarget($0) } } ?? true) }, id: \.key) { s in row(s.key, s.label, -1...1) }
            if face {
                ForEach(MHCharacter.cheekShapes, id: \.key) { c in row(c.key, c.label, 0...1) }
                Toggle("Realistic details (nose, ears, arms, hands)", isOn: Binding(get: { appearance.realisticDetails ?? true }, set: { v in
                    var a = appearance; a.realisticDetails = v ? nil : false; commit(a) })).font(.caption)
            } else {
                Picker("Body shape", selection: Binding(get: { appearance.bodyShape ?? "None" }, set: { v in
                    var a = appearance; a.bodyShape = v == "None" ? nil : v; commit(a) })) {
                    Text("None").tag("None")
                    ForEach(MHCharacter.bodyShapes, id: \.key) { Text($0.label).tag($0.key) }
                }.font(.caption)
                if appearance.bodyShape != nil { row("body-shape-amount", "Body shape amount", 0...1, 0.6) }
            }
            Button("Reset \(face ? "face" : "body") shape") {
                var a = appearance; var d = a.shapeSliders ?? [:]
                for s in MHCharacter.sliders where s.face == face { d[s.key] = nil }
                if face { for c in MHCharacter.cheekShapes { d[c.key] = nil } } else { d["body-shape-amount"] = nil; a.bodyShape = nil }
                a.shapeSliders = d.isEmpty ? nil : d; commit(a)
            }.controlSize(.small)
        }
    }
}


/// Hair texture and hairline sliders (docs/hair-texture-reference.pdf): strand thickness, density, grey share,
/// temple recession, nape height, sideburns. Any setting for any body.
struct HairDetailsView: View {
    let appearance: PerformerAppearance
    let onChange: (PerformerAppearance) -> Void
    private func row(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ format: (Double) -> String,
                     _ set: @escaping (inout PerformerAppearance, Double) -> Void) -> some View {
        HStack {
            Text(title).frame(width: 110, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { v in var a = appearance; set(&a, v); onChange(a) }), in: range)
            Text(format(value)).font(.caption.monospacedDigit()).frame(width: 64, alignment: .trailing)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row("Strand thickness", appearance.hairCaliber ?? 70, 25...140, { "\(Int($0)) µm" }) { $0.hairCaliber = $1 }
            row("Density", appearance.hairDensity ?? 180, 50...300, { "\(Int($0))/cm²" }) { $0.hairDensity = $1 }
            row("Grey", appearance.hairGrey ?? 0, 0...1, { "\(Int($0 * 100)) %" }) { $0.hairGrey = $1 }
            row("Temples", appearance.templeRecession ?? 0, 0...1, { $0 < 0.05 ? "Full" : "\(Int($0 * 100)) %" }) { $0.templeRecession = $1 }
            row("Nape", appearance.napeHeight ?? 0, -1...1, { String(format: "%+.1f", $0) }) { $0.napeHeight = $1 }
            row("Sideburns", appearance.sideburns ?? 1, 0...1.5, { String(format: "%.1f", $0) }) { $0.sideburns = $1 }
            row("Nape wisps", appearance.napeWisps ?? 0, 0...1, { $0 < 0.05 ? "Short" : ($0 < 0.6 ? "Some long" : "Long") }) { $0.napeWisps = $1 }
            row("Nape undercut", appearance.napeUndercut ?? 0, 0...1, { $0 < 0.01 ? "None" : String(format: "%.0f cm", $0 * 5) }) { $0.napeUndercut = $1 }
        }
    }
}
