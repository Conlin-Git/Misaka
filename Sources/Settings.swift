import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ServiceManagement

final class Studio:ObservableObject {
    let library:Library
    private let character:Character
    @Published private(set) var preview:PetView?
    // The editing surface starts in the source uniform. Mount its Metal
    // layer only once the selected character's first outfit is attached.
    @Published private(set) var presentedPreview:PetView?
    @Published private(set) var loading=false
    private var selection=UUID()
    @Published private var profile:Profile
    private var previewYaw:Float
    var hasUnsavedChanges: Bool { !untouched.isEmpty || draft != library.profile(library.active) }
    @Published private(set) var previewPaused = false
    private var pausedAt = 0.0, pauseDuration = 0.0
    func togglePreview() {
        let now = ProcessInfo.processInfo.systemUptime
        if previewPaused { pauseDuration += now - pausedAt } else { pausedAt = now }
        previewPaused.toggle()
    }
    func tickPreview(_ now: Double) {
        if !previewPaused { presentedPreview?.tick(now - pauseDuration) }
    }
    func syncDesktopYaw(_ yaw: Float) {
        previewYaw = yaw
        preview?.setCameraYaw(yaw)
    }
    func revert() { choose(library.profile(library.active)) }
    func resetOutfit() { draft.outfit = nil; dressPreview() }
    var draft:Profile {
        get {
            var result=profile
            result.yaw=previewYaw
            return result
        }
        set {
            previewYaw=newValue.yaw
            profile=newValue
        }
    }
    @Published var action="Waving"
    /// 0 shows the action library, 1 the wardrobe.
    @Published var pane=0
    @Published var generalPage: GeneralPage = .startup
    @Published var taskPage: TaskPage = .pending
    @Published var selectedTool: OtohaTool = .snip
    @Published private(set) var wardrobe:[WardrobeItem]=[]
    /// Edited pieces of `wardrobe` as they are saved on disk, by id. Like the outfit, edits belong to the draft
    /// until they are applied.
    private var untouched:[String:WardrobeItem]=[:]
    /// How the preview fitted each worn garment.
    @Published private(set) var garmentStatus:[String:String]=[:]
    @Published var tab:Int {didSet {if tab==0 {openPreview()}}}
    var onApply:((Profile,ImportedModel?)->Void)?
    var onActiveProfileRemoved:((Profile)->Void)?
    /// Stills of the actions for the library list, made as rows come into view.
    private(set) lazy var thumbnails=ActionThumbnails(directory:library.directory,character:character)
    init(library:Library,character:Character,tab:Int) {
        self.library=library;self.character=character;self.tab=tab
        let active=library.profile(library.active)
        profile=active;previewYaw=active.yaw
        if tab==0 {openPreview()}
    }
    private func openPreview() {
        guard preview==nil else {return}
        let view=PetView(character:Character(sharing:character))
        view.preview=true
        view.horizontalOnly = { [weak self] in self?.library.horizontalRotation ?? true }
        view.onCamera={ [weak self] yaw in
            guard let self else { return }
            let changed = self.hasUnsavedChanges
            self.previewYaw = yaw
            if changed != self.hasUnsavedChanges {
                DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }
            }
        }
        view.onAction={ [weak self] a in self?.play(a.rawValue) }
        view.onDressed={ [weak self,weak view] in
            guard let self,let view,self.preview === view,view.outfitSettled else {return}
            self.garmentStatus=view.garmentStatus
            if self.presentedPreview == nil {self.presentedPreview=view}
        }
        preview=view
        choose(draft)
    }
    private func display(_ profile:Profile,model:ImportedModel?) {
        // Ordinary edits leave the last complete outfit on screen. A new
        // character has no complete outfit until its own dress job finishes.
        presentedPreview=nil
        garmentStatus=[:]
        previewPaused = false; pauseDuration = 0
        preview?.show(model,profile:profile)
        draft=profile;loading=false
        untouched=[:]
        wardrobe=library.wardrobe(profile.id)
        dressPreview()
        // Re-selecting the same outfit skips the dress job and its completion callback.
        if let preview, preview.outfitSettled {
            garmentStatus = preview.garmentStatus
            presentedPreview = preview
        }
    }
    // MARK: Wardrobe
    private func dressPreview() {preview?.dress(draft.outfit,items:wardrobe)}
    func worn(_ slot:WardrobeSlot)->String? {
        guard let id = draft.outfit?.worn[slot.rawValue] else { return nil }
        return wardrobe.contains { $0.id == id && $0.spec.slot == slot } ? id : nil
    }
    func wear(_ id:String?,in slot:WardrobeSlot) {
        var outfit=draft.outfit ?? Outfit()
        outfit.worn[slot.rawValue]=id
        draft.outfit=outfit
        dressPreview()
    }
    func wearDenimSet() {
        guard draft.id == "original" else { return }
        var outfit = draft.outfit ?? Outfit()
        for item in BuiltinClothing.denimSet { outfit.worn[item.spec.slot.rawValue] = item.id }
        outfit.worn[WardrobeSlot.legwear.rawValue] = nil
        draft.outfit = outfit
        dressPreview()
    }
    func wearing(_ id:String)->Bool {draft.outfit?.accessories.contains(id) ?? false}
    func setAccessory(_ id:String,on:Bool) {
        var outfit=draft.outfit ?? Outfit()
        outfit.accessories.removeAll {$0==id}
        if on {
            outfit.accessories.removeAll { BuiltinAccessory.conflicts(id, $0) }
            outfit.accessories.append(id)
        }
        draft.outfit=outfit
        dressPreview()
    }
    /// Shows an edited item on the preview; `apply` saves it.
    func update(_ item:WardrobeItem) {
        guard !item.isBuiltin,let index=wardrobe.firstIndex(where:{$0.id==item.id}),wardrobe[index].spec != item.spec else {return}
        let saved=untouched[item.id] ?? wardrobe[index]
        untouched[item.id] = saved.spec == item.spec ? nil : saved
        wardrobe[index]=item
        dressPreview()
    }
    func reloadWardrobe() {
        let edited=wardrobe.filter {untouched[$0.id] != nil}
        wardrobe = library.wardrobe(draft.id).map { saved in edited.first {$0.id==saved.id} ?? saved }
        dressPreview()
    }
    func applyPreset(_ preset: OutfitPreset) {
        draft.outfit = preset.outfit
        dressPreview()
    }
    func saveCurrentAsPreset(name: String) {
        _ = library.saveOutfitPreset(name: name, outfit: draft.outfit ?? Outfit(), profile: draft.id)
    }
    func deletePreset(_ preset: OutfitPreset) {
        library.deleteOutfitPreset(id: preset.id, profile: draft.id)
    }
    func exportOutfitPackage(_ item: WardrobeItem) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "otoha-outfit") ?? .zip]
        panel.nameFieldStringValue = "\(item.spec.name).otoha-outfit"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try library.exportOutfitPackage(item, to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            library.error = "导出服饰分享包失败。" + error.localizedDescription
        }
    }
    func importWardrobe(_ kind:WardrobeImport) {
        let picker=NSOpenPanel();picker.allowsMultipleSelection=false
        switch kind {
        case .folder:
            picker.canChooseDirectories=true;picker.canChooseFiles=false;picker.prompt="导入服饰"
            picker.message="选择包含 item.json 的服饰文件夹"
        case .package:
            picker.allowedContentTypes=[UTType(filenameExtension:"otoha-outfit") ?? .zip];picker.prompt="导入服饰包"
            picker.message="选择 .otoha-outfit 单文件服饰分享包（也可直接拖放到桌宠身上）"
        case .overlay,.mask:
            picker.allowedContentTypes=[.png,.tiff,.jpeg];picker.prompt="导入"
            picker.message="图片要按当前角色的 UV 布局绘制，可先导出 UV 模板"
        case .garment:
            picker.allowedContentTypes=GarmentMesh.fileTypes.compactMap {UTType(filenameExtension:$0)};picker.prompt="导入服装"
            picker.message="服装要围着导出的身体模型建模，单位为米、Y 轴朝上"
        case .model:
            picker.allowedContentTypes=["usdz","usda","usdc","usd","scn","dae","obj"].compactMap {UTType(filenameExtension:$0)}
            picker.prompt="导入饰品"
        }
        guard picker.runModal() == .OK,let url=picker.url else {return}
        do {
            let item=try library.importWardrobe(url,as:kind,profile:draft.id)
            wardrobe.append(item)
            if item.isAccessory {setAccessory(item.id,on:true)} else {wear(item.id,in:item.spec.slot)}
        } catch {library.error="导入服饰失败。"+error.localizedDescription}
    }
    func removeWardrobe(_ item:WardrobeItem) {
        do {try library.trashWardrobe(item)} catch {library.error="无法移除服饰。"+error.localizedDescription;return}
        untouched[item.id]=nil
        wardrobe.removeAll {$0.id==item.id}
        if var outfit=draft.outfit {
            outfit.worn=outfit.worn.filter {$0.value != item.id}
            outfit.accessories.removeAll {$0==item.id}
            draft.outfit=outfit
        }
        dressPreview()
    }
    func exportTemplate(part:String?) {
        guard let preview,let image=preview.uvTemplate(part:part) else {library.error="当前角色没有可绘制的贴图。";return}
        let panel=NSSavePanel();panel.allowedContentTypes=[.png]
        panel.nameFieldStringValue="\(draft.name)\(part.map {"-"+$0} ?? "")-UV模板.png"
        guard panel.runModal() == .OK,let url=panel.url else {return}
        do {try OutfitPainter.writePNG(image,to:url)} catch {library.error=error.localizedDescription}
    }
    /// The body in its bind pose, for modelling garments around it.
    func exportBody() {
        guard let preview,!preview.bodyParts.isEmpty else {library.error="当前角色没有可导出的蒙皮身体。";return}
        let panel=NSSavePanel();panel.allowedContentTypes=[UTType(filenameExtension:"obj") ?? .data]
        panel.nameFieldStringValue="\(draft.name)-身体.obj"
        guard panel.runModal() == .OK,let url=panel.url else {return}
        if preview.imported == nil, let master = BodyMaster.bundled {
            do { try master.obj().write(to:url,atomically:true,encoding:.utf8) }
            catch { library.error=error.localizedDescription }
            return
        }
        var text="# Shiomi Otoha body in bind pose. Metres, Y up, facing +Z. Model garments around it.\n"
        var offset=1
        for part in preview.bodyParts {
            guard let p=part.geometry.sources(for:.vertex).first,let element=part.geometry.elements.first else {continue}
            let points=MeshReader.vectors(p)
            let normals=part.geometry.sources(for:.normal).first.map(MeshReader.vectors) ?? []
            let uvs=part.geometry.sources(for:.texcoord).first.map(MeshReader.vectors) ?? []
            text+="o \(part.name)\n"
            for v in points {text+="v \(v.x) \(v.y) \(v.z)\n"}
            for v in uvs {text+="vt \(v.x) \(v.y)\n"}
            for v in normals {text+="vn \(v.x) \(v.y) \(v.z)\n"}
            let indices=MeshReader.indices(element)
            for t in 0..<indices.count/3 {
                let c=(0..<3).map {Int(indices[t*3+$0])+offset}
                text+="f "+c.map {i in uvs.isEmpty ? "\(i)//\(i)":"\(i)/\(i)/\(i)"}.joined(separator:" ")+"\n"
            }
            offset+=points.count
        }
        do {try text.write(to:url,atomically:true,encoding:.utf8)} catch {library.error=error.localizedDescription}
    }
    func revealWardrobe() {
        let folder=library.wardrobeFolder(draft.id)
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
    func choose(_ profile:Profile) {
        let request=UUID()
        selection=request
        guard profile.id != "original" else {display(profile,model:nil);return}
        loading=true
        let folder=library.folder(profile.id)
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result=Result {try ImportedModel(directory:folder)}
            DispatchQueue.main.async { [weak self] in
                guard let self,self.selection==request else {return}
                guard self.library.profiles.contains(where:{$0.id==profile.id}) else {
                    self.choose(self.library.profile("original"))
                    return
                }
                switch result {
                case .success(let model):self.display(profile,model:model)
                case .failure(let error):
                    self.loading=false
                    if self.preview?.imported==nil {self.display(self.library.profile("original"),model:nil)}
                    self.library.error=error.localizedDescription
                }
            }
        }
    }
    func removeImportedProfile(_ profile:Profile) {
        let wasActive=library.active==profile.id
        guard library.removeImportedProfile(profile.id) else {return}
        let original=library.profile("original")
        if draft.id==profile.id {choose(original)}
        if wasActive {onActiveProfileRemoved?(original)}
    }
    func play(_ id:String) {
        guard !loading,let preview,preview.animated,let a=PetAction(rawValue:id) else{return}
        if action != id {action=id}
        library.noteRecent(id)
        if previewPaused { togglePreview() }
        preview.play(a,at:ProcessInfo.processInfo.systemUptime - pauseDuration)
    }
    func importModel(){
        let picker=NSOpenPanel();picker.allowedContentTypes=[UTType(filenameExtension:"fbx") ?? .data]
        picker.prompt="导入角色";picker.allowsMultipleSelection=false
        if picker.runModal() == .OK,let url=picker.url {
            let request=UUID()
            selection=request
            loading=false
            library.importFile(url){[weak self] p,model in
                guard let self,self.selection==request else {return}
                self.display(p,model:model)
            }
        }
    }
    func applyMapping(_ choices:[String:Int]) {
        guard let preview,let model=preview.imported else {return}
        model.bind(to:preview.player.character,overrides:choices)
        model.apply(source:preview.player.character)
        draft.mapping=choices
        preview.needsDisplay=true
    }
    func addToRotation(_ key:String) {
        guard !draft.slots.contains(key),let free=draft.slots.firstIndex(of:"") else {return}
        draft.slots[free]=key
    }
    func removeFromRotation(_ key:String) {
        if let index=draft.slots.firstIndex(of:key) {removeFromRotation(at:index)}
    }
    /// Removes a slot and closes the gap.
    func removeFromRotation(at index:Int) {
        guard draft.slots.indices.contains(index) else {return}
        var next=draft
        next.slots.remove(at:index)
        next.slots.append("")
        draft=next
    }
    func apply(){
        guard !loading,let preview else{return}
        do {
            for item in wardrobe where untouched[item.id] != nil {
                try library.save(item)
                untouched[item.id]=nil
            }
        } catch {library.error="无法保存服饰。"+error.localizedDescription;return}
        onApply?(draft,preview.imported)
    }
}
struct DraftControls: View {
    @ObservedObject var studio: Studio
    @State private var feedback: UUID?
    var body: some View {
        let changed = studio.hasUnsavedChanges
        HStack(spacing:8) {
            if changed {
                Text("尚未应用").font(.caption).foregroundStyle(.orange)
                Button("还原") { studio.revert() }
            } else if feedback != nil {
                Label("已应用到桌面",systemImage:"checkmark").font(.caption).foregroundStyle(.green)
            }
            Button(changed ? "应用到桌面" : "已同步") {
                studio.apply()
                if !studio.hasUnsavedChanges { feedback = UUID() }
            }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!changed || studio.loading)
        }.task(id:feedback) {
            guard feedback != nil else { return }
            do { try await Task.sleep(nanoseconds:1_500_000_000); feedback = nil } catch {}
        }
    }
}

private struct PreviewSurface:NSViewRepresentable {
    let surface:PetView
    func makeNSView(context:Context)->PetView {surface}
    func updateNSView(_ nsView:PetView,context:Context){}
}
enum GeneralPage: String, CaseIterable {
    case startup = "启动与快捷键", display = "大小与画面", quiet = "勿扰模式"
    case interaction = "陪伴与互动", life = "音羽的日常", music = "音乐伴舞"
    case milestones = "陪伴里程碑", codex = "智能伙伴"
}

private struct SettingsLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
                .font(.system(size: 15, weight: .medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.primary)
                .opacity(0.8)
                .frame(width: 22, height: 22)
            configuration.title.foregroundStyle(.primary)
        }
    }
}

struct SettingsSplit<Page: Hashable, Sidebar: View, Detail: View, Actions: View>: View {
    @Binding var selection: Page
    let title: String
    let sidebar: Sidebar
    let detail: Detail
    let actions: Actions

    init(selection: Binding<Page>, title: String, @ViewBuilder sidebar: () -> Sidebar,
         @ViewBuilder detail: () -> Detail, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        _selection = selection
        self.title = title
        self.sidebar = sidebar()
        self.detail = detail()
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding<Page?>(get: { selection }, set: { if let page = $0 { selection = page } })) {
                sidebar
            }
            .listStyle(.sidebar)
            .labelStyle(SettingsLabelStyle())
            .scrollContentBackground(.hidden)
            .frame(width: 184)
            .background(Color.primary.opacity(0.035))
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(title).font(.title2.bold())
                    Spacer()
                    actions
                }.padding(.horizontal, 20).frame(height: 52)
                Divider()
                detail
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

struct SettingsView:View {
    @ObservedObject var studio:Studio
    @ObservedObject var library:Library
    let notify:()->Void,update:()->Void
    var automaticUpdates:Binding<Bool> = .constant(true)
    @State private var showMap=false
    @State private var removingProfile:Profile?
    @State private var login=SMAppService.mainApp.status
    var body:some View {
        TabView(selection:$studio.tab){
            Group {
                if let preview=studio.preview {
                    HStack(alignment:.top,spacing:16){
                        characterColumn(preview).frame(width:250)
                        Divider()
                        VStack(alignment:.leading,spacing:10) {
                            Picker("",selection:$studio.pane) {Text("动作").tag(0);Text("服装").tag(1)}
                                .pickerStyle(.segmented).labelsHidden().frame(width:180)
                            if studio.pane==0 {ActionStudio(studio:studio,animated:preview.animated)}
                            else {WardrobeStudio(studio:studio,bones:preview.accessoryBones,parts:preview.paintableParts,hasSkirt:preview.hasSkirt)}
                        }
                    }.disabled(studio.loading).overlay {if studio.loading {ProgressView("正在载入角色…")}}
                } else {Color.clear}
            }.padding(18).tabItem{Label("角色与动作",systemImage:"figure.stand")}.tag(0)
            TasksView(library:library,selection:$studio.taskPage,notify:notify).tabItem{Label("待办提醒",systemImage:"checklist")}.tag(1)
            generalForm.tabItem{Label("通用",systemImage:"gearshape")}.tag(2)
            ToolSettings(center:library.tools,selection:$studio.selectedTool).tabItem{Label("工具",systemImage:"wrench.and.screwdriver")}.tag(4)
            AboutView(library:library,update:update,automaticUpdates:automaticUpdates).tabItem{Label("关于",systemImage:"info.circle")}.tag(3)
        }.frame(minWidth:720,minHeight:540)
        .sheet(isPresented:$showMap){MappingView(studio:studio)}
        .confirmationDialog("移除导入角色？",isPresented:Binding(get:{removingProfile != nil},set:{if !$0 {removingProfile=nil}}),
                            titleVisibility:.visible,presenting:removingProfile) {profile in
            Button("移除角色",role:.destructive){studio.removeImportedProfile(profile)}
            Button("取消",role:.cancel){}
        } message: {profile in
            Text("「\(profile.name)」的导入副本将移到废纸篓。")
        }
        .alert("汐见音羽",isPresented:Binding(get:{!library.error.isEmpty},set:{if !$0{library.error=""}})){Button("好"){library.error=""}} message:{Text(library.error)}
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)){_ in login=SMAppService.mainApp.status}
    }

    private func confirmDraftSwitch() -> Bool {
        guard studio.hasUnsavedChanges else { return true }
        let alert = NSAlert()
        alert.messageText = "切换角色前要应用当前更改吗？"
        alert.addButton(withTitle:"应用并切换")
        alert.addButton(withTitle:"放弃更改")
        alert.addButton(withTitle:"取消").keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: studio.apply(); return !studio.hasUnsavedChanges
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    private func characterColumn(_ preview:PetView)->some View {
        VStack(alignment:.leading,spacing:10){
            HStack(spacing:6) {
                Picker("角色",selection:Binding(get:{studio.draft.id},set:{if confirmDraftSwitch() { studio.choose(library.profile($0)) }})) {
                    ForEach(library.profiles){Text($0.name).tag($0.id)}
                }.labelsHidden()
                // Import, bone mapping and removal share one menu instead of three buttons.
                Menu {
                    Button(library.importing ? "导入中…" : "导入 FBX 角色…"){if confirmDraftSwitch() { studio.importModel() }}.disabled(library.importing)
                    if preview.imported?.joints.isEmpty == false {Button("骨骼映射…"){showMap=true}}
                    let imported=library.profiles.filter {$0.id != "original"}
                    if !imported.isEmpty {
                        Divider()
                        Menu("移除导入角色") {
                            ForEach(imported) {profile in Button(profile.name,role:.destructive){removingProfile=profile}}
                        }
                    }
                } label: {Image(systemName:"ellipsis.circle")}
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("角色操作").help("导入、映射或移除角色")
            }
            ZStack {
                RoundedRectangle(cornerRadius:14).fill(Color(nsColor:.controlBackgroundColor))
                if let surface=studio.presentedPreview {
                    PreviewSurface(surface:surface)
                        .overlay(alignment:.bottom) {
                            HStack(spacing:14) {
                                Button { surface.resetView() } label: { Image(systemName:"arrow.counterclockwise") }
                                    .help("恢复正面视角").accessibilityLabel("恢复正面视角")
                                Button { studio.togglePreview() } label: {
                                    Image(systemName:studio.previewPaused ? "play.fill" : "pause.fill")
                                }.help(studio.previewPaused ? "继续预览" : "暂停预览")
                                    .accessibilityLabel(studio.previewPaused ? "继续预览" : "暂停预览")
                            }.buttonStyle(.plain).padding(.horizontal,14).padding(.vertical,7)
                                .background(.regularMaterial,in:Capsule()).padding(.bottom,8)
                        }
                } else if !studio.loading {
                    ProgressView().controlSize(.small).accessibilityLabel("正在准备服装")
                }
            }
            Text(preview.animated ? "点动作预览 · 横滑或 ⌥ 滚动旋转" : "当前为静态展示。播放动作需要已蒙皮的人形骨架和完整映射。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var generalForm: some View {
        SettingsSplit(selection: $studio.generalPage, title: studio.generalPage.rawValue) {
            Section("基础设置") {
                generalLink(.startup, "power")
                generalLink(.display, "display")
                generalLink(.quiet, "moon")
            }
            Section("桌宠陪伴") {
                generalLink(.interaction, "hand.tap")
                generalLink(.life, "sun.max")
                generalLink(.music, "music.note")
                generalLink(.milestones, "medal")
            }
            Section("应用联动") {
                generalLink(.codex, "terminal")
            }
        } detail: {
            Form {
                switch studio.generalPage {
                case .startup: startupSettings
                case .display: displaySettings
                case .quiet: quietSettings
                case .interaction: interactionSettings
                case .life: LifeSettings(life: library.life)
                case .music: musicSettings
                case .milestones: milestoneSettings
                case .codex: CodexSettings(codex: library.codex)
                }
            }.formStyle(.grouped).id(studio.generalPage)
        }
    }

    private func generalLink(_ page: GeneralPage, _ icon: String) -> some View {
        Label(page.rawValue, systemImage: icon).tag(page)
    }

    @ViewBuilder private var startupSettings: some View {
        Section("启动") {
            Toggle("登录 Mac 时启动汐见音羽",isOn:Binding(get:{login == .enabled || login == .requiresApproval},set:{on in
                do{if on {try SMAppService.mainApp.register()} else {try SMAppService.mainApp.unregister()}}catch{library.error=error.localizedDescription}
                login=SMAppService.mainApp.status
            }))
            if login == .requiresApproval {Button("打开系统登录项设置"){SMAppService.openSystemSettingsLoginItems()}}
        }
        Section("快捷键") {
            Toggle("启用全局快捷键", isOn:$library.hotKeys)
            ForEach(HotKeyAction.allCases) {action in
                LabeledContent(action.title) {ShortcutRecorder(library:library,action:action)}
                if library.hotKeys,let problem=library.hotKeyProblems[action] {
                    Label(problem,systemImage:"exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                }
            }.disabled(!library.hotKeys)
            Text("点按右侧按钮后按下新的组合键，需包含 ⌘、⌃ 或 ⌥；按 Esc 取消。").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var displaySettings: some View {
        Section("桌宠大小") {
            Slider(value:Binding(get:{ library.desktopSize },set:library.setDesktopSize),
                   in:DesktopSize.minimum...DesktopSize.maximum) {
                Text("屏高占比 · \(library.desktopSize.formatted(.percent.precision(.fractionLength(1))))")
                    .monospacedDigit()
            } minimumValueLabel: {
                Text("10%")
            } maximumValueLabel: {
                Text("1/3 屏高")
            }
        }
        Section("画面") {
            Picker("帧率", selection:$library.frameRate.fixed) {
                Text("自适应").tag(false)
                Text("固定").tag(true)
            }.pickerStyle(.segmented)
            Picker(library.frameRate.fixed ? "固定为" : "动作时最高", selection:$library.frameRate.top) {
                ForEach(FrameRatePolicy.choices, id:\.self) { Text("\($0) 帧").tag($0) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(library.frameRate.fixed
                     ? "显示时保持固定帧率，耗电量较高。"
                     : "动作时使用最高帧率，仅视线跟随时为 30 帧，静止时为 15 帧。")
                Text("帧率受显示器刷新率限制。低电量模式或设备过热时，动作最高 30 帧。")
            }.font(.caption).foregroundStyle(.secondary)
        }
        Section("光影与氛围") {
            Picker("场景光影", selection: $library.lightingMode) {
                ForEach(LightingMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Toggle("脚底柔和接触阴影", isOn: $library.footShadow)
            Text("「跟随昼夜与外观」会在清晨呈暖光、白天呈自然光、黄昏呈暖橙、深夜切为柔和台灯光，并随 macOS 深浅色微调明暗。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var quietSettings: some View {
        Section("自动隐藏") {
            Toggle("全屏应用时隐藏", isOn:$library.hideInFullScreen)
            Toggle("通话或开会时隐藏并保持安静", isOn:$library.quietInCalls)
            Toggle("外接显示器时不自动隐藏", isOn:$library.keepVisibleOnExternalDisplay)
            Text("任何应用全屏、检测到摄像头或麦克风正在使用时会自动隐藏；人物位于外接显示器时不隐藏，通话期间保持站立待机。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("应用规则") {
            AppRulesEditor(library:library)
        }
    }

    @ViewBuilder private var interactionSettings: some View {
        Section("陪伴") {
            Toggle("开机登录和解锁时欢迎我", isOn:$library.greetings)
            Toggle("每 15 分钟聊一句", isOn:$library.chatter)
            Toggle("点击时回应", isOn:$library.clickReplies)
        }
        Section("互动") {
            Toggle("仅横向滚动旋转视角（按住 ⌥ 可纵向滚动）",isOn:$library.horizontalRotation)
            Toggle("摸头、握手、拖动时有反应", isOn:$library.touchReactions)
            Toggle("偶尔跳到当前窗口上坐一会儿", isOn:$library.perch)
            Text("把文字拖到人物身上，每行会记成一条待办。").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var musicSettings: some View {
        Section("自动伴舞") {
            Toggle("音乐播放时自动伴舞", isOn:$library.musicDance)
            if library.musicDance {
                Picker("音频来源", selection: $library.musicSourceMode) {
                    ForEach(MusicSourceMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Picker("舞风锁定", selection: $library.danceStyleFilter) {
                    ForEach(DanceStyleFilter.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                Toggle("跟随音乐节奏卡点与选舞", isOn:$library.musicBeatSync)
                Toggle("显示节拍光环与音符特效", isOn:$library.musicEffects)
                Toggle("听歌时自动戴上耳机", isOn:$library.musicAutoHeadphones)
                Toggle("切歌时气泡提示歌名", isOn:$library.musicTrackBubble)
                Picker("伴舞自动换装", selection: $library.musicOutfitPresetID) {
                    Text("保持当前穿搭").tag("")
                    ForEach(library.outfitPresets(for: library.active)) { preset in
                        Text(preset.name).tag(preset.id)
                    }
                }
                if !library.musicStatusText.isEmpty {
                    Label(library.musicStatusText, systemImage:"music.note")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if library.musicSourceMode == .auto {
                    Text("网页音乐需开启「跟随音乐节奏卡点与选舞」并允许音频访问。检测到持续节拍后才会伴舞。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("节奏分析仅在本机实时完成，不录音、不保存。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var milestoneSettings: some View {
        let stats = library.companionStats
        Section("累计记录") {
            HStack(spacing: 18) {
                VStack(alignment: .leading) {
                    Text("\(stats.dayCount) 天").font(.headline).monospacedDigit()
                    Text("陪伴天数").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    Text("\(stats.musicMinutes) 分钟").font(.headline).monospacedDigit()
                    Text("听歌伴舞").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    Text("\(stats.completedTasks) 条").font(.headline).monospacedDigit()
                    Text("完成待办").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    Text("\(stats.totalPhotosTaken) 张").font(.headline).monospacedDigit()
                    Text("4K 明信片").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        Section("成就进度") {
            ForEach(CompanionMilestone.evaluate(stats) + stats.longTermMilestones) { m in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: m.unlocked ? "checkmark.seal.fill" : "lock.fill")
                            .foregroundStyle(m.unlocked ? Color.accentColor : Color.secondary)
                        Text(m.title).fontWeight(.medium)
                        Spacer()
                        Text(m.currentText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    ProgressView(value: m.progress)
                    Text("\(m.detail) · \(m.rewardTitle)")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 2)
            }
        }
    }
}

/// The action library, the desktop rotation and the reminder action of one profile.
private struct ActionStudio:View {
    @ObservedObject var studio:Studio
    let animated:Bool
    @State private var search=""
    @State private var category:String?

    @ObservedObject private var library:Library
    init(studio:Studio,animated:Bool) {
        self.studio=studio;self.animated=animated;library=studio.library
    }

    var body:some View {
        let rotation=studio.draft.slots.enumerated().filter {!$0.element.isEmpty}
        let inRotation=Set(rotation.map(\.element))
        let profile=studio.draft.id
        let favorites=(library.favorites[profile] ?? []).compactMap(PetAction.init(rawValue:))
        let recent=library.recentActions.compactMap(PetAction.init(rawValue:))
        let subject=ActionThumbnails.Subject(studio.draft,library:library)
        let custom:(title:String,actions:[PetAction],empty:String)?
        switch category {
        case CategoryBar.favorites?: custom=("收藏",favorites,"还没有收藏的动作。在动作上右键，选「收藏」。")
        case CategoryBar.recent?: custom=("最近播放",recent,"还没有最近播放的动作。")
        default: custom=nil
        }
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("动作库").font(.headline)
                Spacer()
                TextField("搜索动作",text:$search).textFieldStyle(.roundedBorder).frame(width:170)
            }
            CategoryBar(selection:$category,extras:[(CategoryBar.favorites,"收藏",favorites.count),(CategoryBar.recent,"最近",recent.count)])
            ActionList(query:search,category:category,selection:studio.action,custom:custom) {action in
                ActionRow(action:action,selected:studio.action==action.rawValue,inRotation:inRotation.contains(action.rawValue),
                          pinned:studio.draft.pinnedAction==action.rawValue,animated:animated,
                          canAdd:rotation.count<Profile.slotCount,
                          favorite:library.isFavorite(action.rawValue,profile:profile),subject:subject,studio:studio)
            }.background(Color(nsColor:.controlBackgroundColor).opacity(0.5),in:RoundedRectangle(cornerRadius:8))
            Divider()
            HStack {
                Text("桌面轮播").font(.headline)
                Text("\(rotation.count)/\(Profile.slotCount)").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button("清空") { studio.draft.slots = Profile.paddedSlots([]) }.controlSize(.small).disabled(rotation.isEmpty)
            }
            HStack {
                Text("自动模式下每隔").font(.caption).foregroundStyle(.secondary)
                Picker("自动播放间隔",selection:$library.autoPlaySeconds) {
                    ForEach(Library.autoPlayChoices,id:\.self) {seconds in
                        Text(seconds < 60 ? "\(seconds) 秒" : "\(seconds/60) 分钟").tag(seconds)
                    }
                }.labelsHidden().fixedSize().controlSize(.small)
                Text("从全部动作随机不重复播放").font(.caption).foregroundStyle(.secondary)
            }
            if rotation.isEmpty {
                Text("在上方动作库点 ＋ 加入").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth:.infinity,minHeight:34)
            } else {
                ScrollView {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:108),spacing:6)],alignment:.leading,spacing:6) {
                        ForEach(rotation,id:\.offset) {slot in
                            RotationChip(title:PetAction(rawValue:slot.element)?.title ?? slot.element,
                                         play:{studio.play(slot.element)},remove:{studio.removeFromRotation(at:slot.offset)})
                        }
                    }
                }.frame(maxHeight:112)
            }
            HStack {
                Spacer()
                if let pinned=studio.draft.pinnedAction.flatMap(PetAction.init(rawValue:)) {
                    Label("固定：\(pinned.title)",systemImage:"pin.fill").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Button("取消固定"){studio.draft.pinnedAction=nil}.controlSize(.small)
                }
                DraftControls(studio:studio)
            }
        }
    }
}

private struct ActionRow:View {
    @State private var hovered = false
    let action:PetAction
    let selected:Bool, inRotation:Bool, pinned:Bool, animated:Bool, canAdd:Bool, favorite:Bool
    let subject:ActionThumbnails.Subject
    let studio:Studio
    var body:some View {
        HStack(spacing:8) {
            Button {studio.play(action.rawValue)} label: {
                HStack(spacing:6) {
                    ActionThumbnail(action:action,subject:subject,thumbnails:studio.thumbnails)
                    Image(systemName:selected ? "play.circle.fill":"play.circle").foregroundStyle(selected ? Color.accentColor:.secondary)
                    Text(action.title).lineLimit(1)
                    if pinned {Image(systemName:"pin.fill").imageScale(.small).foregroundStyle(.secondary)}
                    Spacer(minLength:4)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!animated).help("预览「\(action.title)」")
            Button {
                studio.library.setFavorite(action.rawValue,profile:studio.draft.id,on:!favorite)
            } label: {
                Image(systemName:favorite ? "star.fill" : "star").foregroundStyle(favorite ? Color.yellow : .secondary)
            }.buttonStyle(.plain).opacity(hovered || favorite ? 1 : 0)
                .accessibilityLabel(favorite ? "取消收藏" : "收藏").help(favorite ? "取消收藏" : "收藏")
            Button {
                if inRotation {studio.removeFromRotation(action.rawValue)} else {studio.addToRotation(action.rawValue)}
            } label: {
                Image(systemName:inRotation ? "checkmark.circle.fill":"plus.circle")
                    .foregroundStyle(inRotation ? Color.accentColor:.secondary)
            }.buttonStyle(.plain).disabled(!inRotation && !canAdd)
                .help(inRotation ? "移出桌面轮播" : (canAdd ? "加入桌面轮播" : "桌面轮播已满（30/30）")).accessibilityLabel(inRotation ? "移出桌面轮播" : "加入桌面轮播")
        }.padding(.horizontal,8).frame(height:38).onHover { hovered = $0 }
            .background(selected ? Color.accentColor.opacity(0.12):.clear,in:RoundedRectangle(cornerRadius:5))
            .contextMenu {
                Button("预览"){studio.play(action.rawValue)}.disabled(!animated)
                Button(favorite ? "取消收藏":"收藏"){
                    studio.library.setFavorite(action.rawValue,profile:studio.draft.id,on:!favorite)
                }
                Button(inRotation ? "移出桌面轮播":"加入桌面轮播"){
                    if inRotation {studio.removeFromRotation(action.rawValue)} else {studio.addToRotation(action.rawValue)}
                }.disabled(!inRotation && !canAdd)
                Button(pinned ? "取消固定":"固定在桌面播放"){studio.draft.pinnedAction=pinned ? nil:action.rawValue}.disabled(!animated)
            }
    }
}

private struct RotationChip:View {
    let title:String
    let play:()->Void, remove:()->Void
    var body:some View {
        HStack(spacing:4) {
            Button(action:play) {Text(title).lineLimit(1)}.buttonStyle(.plain).help("预览「\(title)」")
            Spacer(minLength:0)
            Button(action:remove) {Image(systemName:"xmark").imageScale(.small)}.buttonStyle(.plain)
                .foregroundStyle(.secondary).accessibilityLabel("移出\(title)").help("移出桌面轮播")
        }.font(.callout).padding(.horizontal,8).padding(.vertical,4)
            .background(Color.secondary.opacity(0.12),in:Capsule())
    }
}

/// Horizontal filter of action categories; `nil` shows everything.
private struct CategoryBar:View {
    static let favorites="@favorites", recent="@recent"
    @Binding var selection:String?
    /// Lists of the library's own, shown after 「全部」: favourites and recent plays.
    var extras:[(id:String,title:String,count:Int)]=[]
    var body:some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:6) {
                chip("全部",id:nil,count:PetAction.allCases.count)
                ForEach(extras,id:\.id) {extra in chip(extra.title,id:extra.id,count:extra.count)}
                ForEach(PetAction.grouped,id:\.category.id) {group in
                    chip(group.category.title,id:group.category.id,count:group.actions.count)
                }
            }
            .background(HorizontalWheelBridge())
        }
    }
    private func chip(_ title:String,id:String?,count:Int)->some View {
        let on=selection==id
        return Button {selection=id} label: {
            Text("\(title) \(count)").font(.callout).padding(.horizontal,9).padding(.vertical,3)
                .foregroundStyle(on ? Color.white:Color.primary)
                .background(on ? Color.accentColor:Color.secondary.opacity(0.12),in:Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected:[])
    }
}

/// Translates vertical mouse-wheel scrolling into horizontal scrolling for the enclosing horizontal NSScrollView.
struct HorizontalWheelBridge: NSViewRepresentable {
    final class Coordinator {
        weak var scrollView: NSScrollView?
        var monitor: Any?
        func attach(to view: NSView) {
            var cur: NSView? = view.superview
            while let v = cur {
                if let sv = v as? NSScrollView { scrollView = sv; break }
                cur = v.superview
            }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let sv = self?.scrollView, let win = sv.window, event.window === win else { return event }
                let pt = sv.convert(event.locationInWindow, from: nil)
                guard sv.bounds.contains(pt) else { return event }
                let dy = event.scrollingDeltaY, dx = event.scrollingDeltaX
                guard abs(dy) > abs(dx), dy != 0, let doc = sv.documentView else { return event }
                let clip = sv.contentView
                let maxX = max(0, doc.frame.width - clip.bounds.width)
                guard maxX > 0 else { return event }
                let step = event.hasPreciseScrollingDeltas ? dy : dy * 14
                var next = clip.bounds.origin
                next.x = min(maxX, max(0, next.x - step))
                clip.setBoundsOrigin(next)
                sv.reflectScrolledClipView(clip)
                return nil
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { context.coordinator.attach(to: v) }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        if context.coordinator.scrollView == nil {
            DispatchQueue.main.async { context.coordinator.attach(to: nsView) }
        }
    }
}

extension PetAction {
    /// Groups matching a search on the Chinese title, the key or the original English label.
    static func groups(matching query:String,category:String?)->[(category:Category,actions:[Self])] {
        let text=query.trimmingCharacters(in:.whitespacesAndNewlines)
        let normalized=text.replacingOccurrences(of:"_",with:" ")
        return grouped.compactMap { group in
            guard category==nil || group.category.id==category else {return nil}
            let actions=text.isEmpty ? group.actions : group.actions.filter {$0.matches(text,normalized:normalized)}
            return actions.isEmpty ? nil : (group.category,actions)
        }
    }
    func matches(_ text:String,normalized:String)->Bool {
        title.localizedCaseInsensitiveContains(text) ||
            rawValue.replacingOccurrences(of:"_",with:" ").localizedCaseInsensitiveContains(normalized) ||
            (Self.danceTitles[rawValue]?.localizedCaseInsensitiveContains(text) ?? false) ||
            category.title.localizedCaseInsensitiveContains(text)
    }
}

/// A sectioned, lazily built list of actions.
private struct ActionList<Row:View>:View {
    let query:String
    let category:String?
    let selection:String
    /// A list of its own, such as favourites, in its own order; `empty` explains an empty list.
    var custom:(title:String,actions:[PetAction],empty:String)?=nil
    @ViewBuilder let row:(PetAction)->Row
    var body:some View {
        let text=query.trimmingCharacters(in:.whitespacesAndNewlines)
        let groups:[(category:PetAction.Category,actions:[PetAction])]
        if let custom {
            let normalized=text.replacingOccurrences(of:"_",with:" ")
            let actions=text.isEmpty ? custom.actions : custom.actions.filter {$0.matches(text,normalized:normalized)}
            groups=actions.isEmpty ? [] : [(PetAction.Category(id:category ?? custom.title,title:custom.title),actions)]
        } else {
            groups=PetAction.groups(matching:query,category:category)
        }
        return Group {
        if groups.isEmpty {
            Text(custom != nil && text.isEmpty ? custom!.empty : "没有匹配的动作").foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding().frame(maxWidth:.infinity,maxHeight:.infinity)
        } else {
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0,pinnedViews:[.sectionHeaders]) {
                    ForEach(groups,id:\.category.id) {group in
                        Section {
                            ForEach(group.actions,id:\.rawValue) {row($0)}
                        } header: {
                            Text("\(group.category.title) · \(group.actions.count)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .padding(.horizontal,8).padding(.vertical,4).frame(maxWidth:.infinity,alignment:.leading)
                                .background(.bar)
                        }
                    }
                }.padding(.vertical,2)
            }.id("\(query)|\(category ?? "")")
        }
        }
    }
}

struct ActionPicker:View {
    @Binding var selection:String
    let label:String
    var emptyTitle:String?
    var prefix=""
    @State private var isPresented=false

    var body:some View {
        let title=PetAction(rawValue:selection).map {prefix+$0.title} ?? emptyTitle ?? "选择动作"
        Button {isPresented=true} label: {
            HStack {
                Text(title).lineLimit(1)
                Spacer(minLength:4)
                Image(systemName:"chevron.down").imageScale(.small).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity)
        }.buttonStyle(.bordered)
            .accessibilityLabel(label)
            .accessibilityValue(title)
            .popover(isPresented:$isPresented,arrowEdge:.bottom) {
                ActionChoices(selection:selection,emptyTitle:emptyTitle,prefix:prefix) {key in
                    if selection != key {selection=key}
                    isPresented=false
                }
            }
    }
}

private struct ActionChoices:View {
    let selection:String
    let emptyTitle:String?
    let prefix:String
    let choose:(String)->Void
    @State private var search=""
    @State private var category:String?
    @FocusState private var searching:Bool

    var body:some View {
        let query=search.trimmingCharacters(in:.whitespacesAndNewlines)
        let empty=emptyTitle.flatMap { query.isEmpty || $0.localizedCaseInsensitiveContains(query) ? $0:nil }
        VStack(spacing:8) {
            TextField("搜索动作",text:$search)
                .textFieldStyle(.roundedBorder)
                .focused($searching)
                .onSubmit {
                    if query.isEmpty {choose(selection)}
                    else if let action=PetAction.groups(matching:query,category:category).first?.actions.first {choose(action.rawValue)}
                    else if empty != nil {choose("")}
                }
            CategoryBar(selection:$category)
            Divider()
            if let empty, category==nil {row(empty,key:"")}
            ActionList(query:query,category:category,selection:selection) {action in row(prefix+action.title,key:action.rawValue)}
        }.padding(10).frame(width:340,height:380)
            .onAppear {searching=true}
    }

    private func row(_ title:String,key:String)->some View {
        Button {choose(key)} label: {
            HStack {
                Text(title).lineLimit(1)
                Spacer(minLength:4)
                if key==selection {Image(systemName:"checkmark").foregroundStyle(Color.accentColor).accessibilityHidden(true)}
            }.padding(.horizontal,8).frame(height:26).contentShape(Rectangle())
        }.buttonStyle(.plain).help(title)
            .accessibilityAddTraits(key==selection ? .isSelected:[])
    }
}
private struct AboutView:View {
    @State private var copied: UUID?
    let library:Library
    let update:()->Void
    let automaticUpdates:Binding<Bool>
    @State private var exporting=false
    private let authorURL=URL(string:"https://github.com/Conlin-Git")!
    private let projectURL=URL(string:"https://github.com/Conlin-Git/Misaka")!
    private var version:String {
        let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
        guard let build=Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String else {return version}
        return "\(version) (\(build))"
    }

    var body:some View {
        ScrollView {
            VStack(spacing:22) {
                VStack(spacing:6) {
                    Image(nsImage:NSApp.applicationIconImage)
                        .resizable().interpolation(.high).frame(width:106,height:106)
                        .accessibilityHidden(true)
                    Text("汐见音羽").font(.system(size:28,weight:.semibold))
                    Text("版本 \(version)").foregroundStyle(.secondary)
                    Button("检查更新",action:update).padding(.top,4)
                    Toggle("每天自动检查音羽更新",isOn:automaticUpdates)
                }
                Text("macOS 菜单栏桌宠 · 动作互动 · 待办提醒")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                Grid(alignment:.leadingFirstTextBaseline,horizontalSpacing:14,verticalSpacing:12) {
                    infoRow("作者") {Text("Conlin")}
                    infoRow("GitHub") {Link("@Conlin-Git",destination:authorURL)}
                    infoRow("项目地址") {
                        HStack(spacing:8) {
                            Link(projectURL.absoluteString,destination:projectURL)
                            Button {
                                let pasteboard=NSPasteboard.general
                                pasteboard.clearContents()
                                if pasteboard.setString(projectURL.absoluteString,forType:.string) { copied = UUID() }
                            } label: {
                                if copied != nil { Text("已复制").font(.caption) }
                                else { Image(systemName:"doc.on.doc").accessibilityLabel("复制项目地址") }
                            }.buttonStyle(.borderless).help("复制项目地址").task(id:copied) {
                                guard copied != nil else { return }
                                do { try await Task.sleep(nanoseconds:1_500_000_000); copied = nil } catch {}
                            }
                        }
                    }
                    infoRow("问题反馈") {Link("GitHub Issues",destination:projectURL.appendingPathComponent("issues"))}
                }
                VStack(spacing:6) {
                    Button(exporting ? "正在导出…" : "导出诊断信息…",action:exportDiagnostics).disabled(exporting)
                    Text(Diagnostics.contentsSummary)
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal:false,vertical:true).frame(maxWidth:460)
                }
                if let copyright=Bundle.main.object(forInfoDictionaryKey:"NSHumanReadableCopyright") as? String {
                    Text(copyright).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(24).frame(maxWidth:.infinity)
        }
    }

    private func exportDiagnostics() {
        let panel=NSSavePanel()
        panel.allowedContentTypes=[.zip]
        panel.nameFieldStringValue=Diagnostics.defaultFileName()
        panel.message="诊断包包含："+Diagnostics.contentsSummary
        guard panel.runModal() == .OK,let url=panel.url else {return}
        exporting=true
        Diagnostics.export(library:library,to:url) {error in
            exporting=false
            if let error {library.error="导出诊断信息失败。"+error.localizedDescription}
            else {NSWorkspace.shared.activateFileViewerSelecting([url])}
        }
    }

    private func infoRow<Content:View>(_ title:String,@ViewBuilder content:()->Content)->some View {
        GridRow {
            Text(title).fontWeight(.medium).gridColumnAlignment(.trailing)
            content()
        }
    }
}
private struct MappingView:View {
    @ObservedObject var studio:Studio
    @Environment(\.dismiss) var dismiss
    @State private var choices:[String:Int]=[:]
    var body:some View {
        VStack {Text("人形骨骼映射").font(.headline)
            if let preview=studio.preview,let model=preview.imported {
                ScrollView {Grid(alignment:.leading) {ForEach(ImportedModel.roles,id:\.self){role in GridRow{
                    Text(role+(ImportedModel.required.contains(role) ? " *":""))
                    Picker("",selection:Binding(get:{choices[role] ?? -1},set:{choices[role]=$0})){
                        Text("未指定").tag(-1);ForEach(model.joints,id:\.self){j in Text(model.info.nodes[j].name).tag(j)}
                    }.labelsHidden()
                }}}}
                HStack{Button("取消"){dismiss()};Spacer();Button("应用映射"){
                    let used=choices.values.filter{$0>=0}
                    guard Set(used).count==used.count else {studio.library.error="同一个骨骼不能绑定多个角色部位";return}
                    studio.applyMapping(choices);dismiss()
                }}
            }
        }.padding(18).frame(width:450,height:490).onAppear{
            if let m=studio.preview?.imported {for role in ImportedModel.roles {choices[role]=m.mapping[role] ?? -1}}
        }
    }
}
enum TaskPage: String, CaseIterable {
    case pending = "未完成", completed = "已完成", alarms = "定时提醒"
    case notifications = "提醒与通知", wellness = "日历与健康"
}

private struct TasksView: View {
    @ObservedObject var library: Library
    @Binding var selection: TaskPage
    let notify: () -> Void
    @State private var title = ""
    @State private var edit: PetTask?
    @State private var reminderEdit: ReminderRequest?
    @State private var undoTask: PetTask?
    @State private var calendarAllowed = CalendarWatch.authorized

    var body: some View {
        let alarms = library.tasks.filter(\.isAlarm)
        let pending = library.tasks.filter { !$0.isAlarm && !$0.done }
        let completed = library.tasks.filter { !$0.isAlarm && $0.done }
        SettingsSplit(selection: $selection, title: selection.rawValue) {
            Section("待办清单") {
                Label("未完成", systemImage: "circle").badge(pending.count).tag(TaskPage.pending)
                Label("已完成", systemImage: "checkmark.circle").badge(completed.count).tag(TaskPage.completed)
            }
            Section("提醒") {
                Label("定时提醒", systemImage: "alarm").badge(alarms.count).tag(TaskPage.alarms)
                Label("提醒与通知", systemImage: "bell").tag(TaskPage.notifications)
                Label("日历与健康", systemImage: "calendar").tag(TaskPage.wellness)
            }
        } detail: {
            switch selection {
            case .pending:
                HStack(spacing: 10) {
                    TextField("添加待办…", text: $title).textFieldStyle(.roundedBorder).onSubmit(addTask)
                        .accessibilityLabel("新待办内容")
                    Button("添加", action: addTask).buttonStyle(.borderedProminent)
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.controlSize(.large).padding(.horizontal, 20).padding(.top, 14)
                taskList(pending, icon: "checklist", empty: "暂无待办", hint: "输入内容后按回车，或把文字拖到桌宠上。")
            case .completed:
                taskList(completed, icon: "checkmark.circle", empty: "暂无已完成的待办", hint: "完成的待办会出现在这里。")
            case .alarms:
                taskList(alarms, icon: "alarm", empty: "暂无定时提醒", hint: "添加单次提醒，或按星期重复提醒。")
            case .notifications:
                notificationSettings
            case .wellness:
                wellnessSettings
            }
        } actions: {
            if selection == .alarms {
                Button { reminderEdit = ReminderRequest(task: nil) } label: {
                    Label("添加提醒…", systemImage: "plus")
                }.buttonStyle(.borderedProminent)
            }
        }
        .safeAreaInset(edge:.bottom) {
            if let task = undoTask {
                HStack {
                    Text("已完成「\(task.title)」").lineLimit(1)
                    Spacer()
                    Button("撤销") {
                        if var current = library.tasks.first(where:{ $0.id == task.id && $0.done }) {
                            current.done = false
                            current.delivered = task.delivered
                            library.set(current)
                        }
                        undoTask = nil
                    }
                }.padding(.horizontal,16).padding(.vertical,8).background(.regularMaterial)
            }
        }
        .task(id:undoTask?.id) {
            guard undoTask != nil else { return }
            do { try await Task.sleep(nanoseconds:3_000_000_000); undoTask = nil } catch {}
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            calendarAllowed = CalendarWatch.authorized
        }
        .sheet(item: $edit) { task in TaskEditor(library: library, original: task, task: task) }
        .sheet(item: $reminderEdit) { request in ReminderEditor(library: library, target: request.task) }
    }

    @ViewBuilder private func taskList(_ tasks: [PetTask], icon: String, empty: String, hint: String) -> some View {
        if tasks.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 30)).foregroundStyle(.secondary)
                Text(empty).font(.headline)
                Text(hint).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(tasks) { task in
                        if task.isAlarm { alarmRow(task) } else { row(task) }
                        Divider()
                    }
                }.padding(.horizontal, 20).padding(.vertical, 6)
            }.id(selection)
        }
    }

    private var notificationSettings: some View {
        Form {
            Section("提醒动作") {
                LabeledContent("默认提醒动作") {
                    ActionPicker(selection: $library.reminderAction, label: "默认提醒动作", emptyTitle: "不做动作")
                        .frame(width: 170)
                }
                Text("整点提醒和未单独指定动作的待办、定时提醒会使用这个动作。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("整点提醒") {
                Toggle("每小时整点提醒",isOn:$library.hourly)
                if library.hourly {
                    TextField("整点提醒文案",text:$library.hourlyText)
                }
            }
            Section("系统通知") {
                LabeledContent("macOS 通知") {
                    Text(library.notificationStatus).foregroundStyle(.secondary)
                    if library.notificationStatus == "未授权" { Button("允许通知…",action:notify) }
                    Link("系统设置",destination:URL(string:"x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                }
            }
        }.formStyle(.grouped)
    }

    private var wellnessSettings: some View {
        Form {
            Section("日历") {
                HStack {
                    Text("日历权限")
                    Spacer()
                    Text(calendarAllowed || CalendarWatch.authorized ? "已允许" : "未授权").foregroundStyle(.secondary)
                    Link("系统设置",destination:URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                }
                Toggle("日程开始前提醒", isOn:$library.calendarAlerts)
                if library.calendarAlerts {
                    Picker("提前", selection:$library.calendarLead) {
                        ForEach(Library.calendarLeadChoices, id:\.self) { Text("\($0) 分钟").tag($0) }
                    }
                }
            }
            Section("健康") {
                Toggle("久坐提醒", isOn:$library.sedentary)
                if library.sedentary {
                    Picker("连续使用", selection:$library.sedentaryMinutes) {
                        ForEach(Library.sedentaryChoices, id:\.self) { Text("\($0) 分钟").tag($0) }
                    }
                }
                Toggle("深夜打哈欠与催睡提醒（23:00–04:00）", isOn: $library.lateNightReminder)
            }
        }.formStyle(.grouped)
    }

    private func addTask() {
        let value=title.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty,library.set(PetTask(title:value,due:nil)) else {return}
        title=""
    }

    private func row(_ task:PetTask)->some View {
        HStack(alignment:.center,spacing:12) {
            Button {
                guard var current=library.tasks.first(where:{$0.id==task.id}) else {return}
                current.done.toggle()
                current.delivered=false
                // A reopened task whose reminder time already passed would fire at once: move a repeating
                // reminder to its next time, and leave a one-off reminder as already given.
                let now=Date()
                if !current.done, let due=current.due, due<=now {
                    if let plan=current.reminder, plan.repeats { current.due=plan.nextDate(after:now) ?? due }
                    else { current.delivered=true }
                }
                if library.set(current) { undoTask = current.done ? task : nil }
            } label: {
                Image(systemName:task.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size:17))
                    .foregroundStyle(task.done ? Color.accentColor : Color.secondary)
            }.buttonStyle(.plain)
                .accessibilityLabel(task.done ? "重新打开 \(task.title)" : "完成 \(task.title)")
                .help(task.done ? "重新打开待办" : "完成待办")
            VStack(alignment:.leading,spacing:4) {
                Text(task.title).strikethrough(task.done)
                    .foregroundStyle(task.done ? Color.secondary : Color.primary)
                    .fixedSize(horizontal:false,vertical:true)
                if let due=task.due {
                    Label(due.formatted(date:.abbreviated,time:.shortened)+" · "+actionLabel(task),systemImage:"bell")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
            Menu {
                Button("编辑待办…"){edit=task}
                if !task.done {
                    Button("设置提醒与动作…"){reminderEdit=ReminderRequest(task:task)}
                }
                Button("删除待办",role:.destructive){library.set(task,delete:true)}
            } label: {
                Image(systemName:"ellipsis.circle").font(.system(size:16))
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("\(task.title)的更多操作").help("编辑待办与提醒，或删除待办")
        }.padding(.vertical,10).padding(.horizontal,4)
    }

    /// The action a reminder will play, falling back to the default.
    private func actionLabel(_ task:PetTask)->String {
        if let own=task.reminder?.action.flatMap(PetAction.init(rawValue:)) {return own.title}
        return library.defaultReminderAction.map {"默认 · "+$0.title} ?? "不做动作"
    }

    private func alarmRow(_ alarm:PetTask)->some View {
        HStack(spacing:12) {
            Image(systemName:"clock").foregroundStyle(.secondary)
            VStack(alignment:.leading,spacing:3) {
                HStack(alignment:.firstTextBaseline,spacing:8) {
                    Text(alarm.reminder?.timeLabel ?? "定时提醒").font(.title3.monospacedDigit())
                    Text(alarm.title).lineLimit(1).truncationMode(.tail)
                }
                if let plan=alarm.reminder {
                    let days=ReminderEditor.weekdays.enumerated().compactMap {plan.weekdays.contains($0.offset+1) ? $0.element:nil}.joined(separator:"、")
                    let cadence=plan.repeats ? "每周\(days)" : (alarm.delivered ? "已提醒" : "单次提醒")
                    Text(cadence+" · \(plan.duration) 秒 · "+actionLabel(alarm)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("编辑…"){reminderEdit=ReminderRequest(task:alarm)}
            Menu {
                Button("删除提醒",role:.destructive){library.set(alarm,delete:true)}
            } label: {Image(systemName:"ellipsis.circle")}
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("提醒的更多操作")
        }.padding(.vertical,9).padding(.horizontal,4)
    }
}

private struct ReminderRequest:Identifiable {
    let task:PetTask?
    var id:String {task?.id ?? "new-alarm"}
}

struct ReminderEditor:View {
    static let weekdays=["日","一","二","三","四","五","六"]
    let library:Library
    let target:PetTask?
    @State private var hour:String
    @State private var minute:String
    @State private var repeatDays:Set<Int>
    @State private var duration:Int
    @State private var action:String
    @State private var text:String
    @Environment(\.dismiss) private var dismiss

    init(library:Library,target:PetTask?) {
        self.library=library
        self.target=target
        let components=Calendar.current.dateComponents([.hour,.minute],from:target?.due ?? Date().addingTimeInterval(3600))
        let plan=target?.reminder ?? ReminderPlan(hour:components.hour ?? 0,minute:components.minute ?? 0)
        _hour=State(initialValue:String(format:"%02d",plan.hour))
        _minute=State(initialValue:String(format:"%02d",plan.minute))
        _repeatDays=State(initialValue:plan.weekdays)
        _duration=State(initialValue:plan.duration)
        _action=State(initialValue:plan.action ?? "")
        _text=State(initialValue:target?.title ?? "")
    }
    /// A to-do keeps its own text; a standalone reminder falls back to the default text.
    private var textValid:Bool {target?.isAlarm != false || !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}

    private var plan:ReminderPlan? {
        guard hour.count <= 2, minute.count <= 2, (hour + minute).allSatisfy({ $0.isASCII && $0.isNumber }),
              let h=Int(hour),(0...23).contains(h),let m=Int(minute),(0...59).contains(m) else {return nil}
        return ReminderPlan(hour:h,minute:m,weekdays:repeatDays,duration:duration,action:action.isEmpty ? nil:action)
    }

    var body:some View {
        VStack(alignment:.leading,spacing:20) {
            Text(target==nil ? "添加定时提醒" : "设置提醒").font(.title3.weight(.semibold))
            TextField(target?.isAlarm == false ? "待办内容" : "提醒文案（默认：\(Library.defaultAlarmText)）",text:$text)
                .textFieldStyle(.roundedBorder).controlSize(.large)
                .accessibilityLabel("提醒文案").help("提醒时桌宠气泡和系统通知显示的文字")
            VStack(spacing:8) {
                HStack(spacing:8) {
                    timeField("小时",value:$hour)
                    Text(":").foregroundStyle(.secondary)
                    timeField("分钟",value:$minute)
                }.font(.system(size:44,weight:.medium,design:.monospaced))
                if plan == nil {
                    Text("请输入 0–23 的小时和 0–59 的分钟").font(.caption).foregroundStyle(.orange)
                }
                Text(repeatDays.isEmpty ? "单次提醒" : "每周重复").font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity).padding(.vertical,14)
                .background(.quaternary,in:RoundedRectangle(cornerRadius:14))
            HStack(spacing:10) {
                Text("重复")
                Spacer()
                ForEach(1...7,id:\.self) {day in
                    let selected=repeatDays.contains(day)
                    Button {
                        if selected {repeatDays.remove(day)} else {repeatDays.insert(day)}
                    } label: {
                        Text(Self.weekdays[day-1]).font(.callout.weight(.medium)).frame(width:34,height:34)
                            .foregroundStyle(selected ? Color.white:Color.primary)
                            .background(selected ? Color.accentColor:Color.secondary.opacity(0.12),in:Circle())
                            .contentShape(Circle())
                    }.buttonStyle(.plain).accessibilityLabel("星期"+Self.weekdays[day-1])
                        .accessibilityAddTraits(selected ? .isSelected:[])
                }
            }
            Divider()
            Grid(alignment:.leading,horizontalSpacing:16,verticalSpacing:12) {
                GridRow {
                    Text("提醒持续时间")
                    Picker("提醒持续时间",selection:$duration) {
                        ForEach(ReminderPlan.durations,id:\.self) {seconds in
                            Text(seconds==60 ? "1 分钟" : "\(seconds) 秒").tag(seconds)
                        }
                    }.labelsHidden()
                }
                GridRow {
                    Text("提醒动作")
                    ActionPicker(selection:$action,label:"提醒动作",
                                 emptyTitle:library.defaultReminderAction.map {"使用默认（\($0.title)）"} ?? "使用默认（不做动作）")
                }
            }
            HStack {
                if let target,!target.isAlarm,target.due != nil {
                    Button("移除提醒",role:.destructive){if library.saveReminder(nil,for:target){dismiss()}}
                }
                Spacer()
                Button("取消"){dismiss()}.keyboardShortcut(.cancelAction)
                Button("保存",action:save).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(plan==nil || !textValid)
            }
        }.padding(24).frame(width:430)
    }

    private func timeField(_ label:String,value:Binding<String>)->some View {
        TextField(label,text:value).textFieldStyle(.plain).multilineTextAlignment(.center)
            .frame(width:76,height:53).background(.background,in:RoundedRectangle(cornerRadius:8))
            .accessibilityLabel(label)
    }

    private func save() {
        guard let plan else {return}
        let saved=target.map {library.saveReminder(plan,for:$0,title:text)} ?? library.addAlarm(plan,title:text)
        if saved {dismiss()}
    }
}

private struct TaskEditor:View {
    let library:Library
    let original:PetTask
    @State var task:PetTask
    @Environment(\.dismiss) var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:14){
            Text("编辑待办").font(.headline)
            TextField("待办内容",text:$task.title).textFieldStyle(.roundedBorder)
            HStack{Spacer();Button("取消"){dismiss()};Button("保存"){task.title=task.title.trimmingCharacters(in:.whitespacesAndNewlines);if library.saveEdit(task,original:original){dismiss()}}.disabled(task.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty).keyboardShortcut(.defaultAction)}
        }.padding(20).frame(width:390)
    }
}

private struct AppRulesEditor: View {
    @ObservedObject var library: Library
    @State private var installed: [(bundleID: String, name: String)] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("按应用自动避让 / 安静")
                Spacer()
                Menu("添加应用…") {
                    let existing = Set(library.appRules.map(\.bundleID))
                    let selfID = Bundle.main.bundleIdentifier ?? ""
                    let candidates = installed.filter { !existing.contains($0.bundleID) && $0.bundleID != selfID }
                    if !candidates.isEmpty {
                        ForEach(candidates, id: \.bundleID) { app in
                            Button(app.name) {
                                library.setAppRule(AppRule(bundleID: app.bundleID, name: app.name, mode: .hide))
                            }
                        }
                        Divider()
                    }
                    Button("浏览其他应用…") { pickApplication() }
                }
                .menuStyle(.borderedButton)
                .fixedSize()
                .controlSize(.small)
            }
            if library.appRules.isEmpty {
                Text("暂未添加应用规则。添加后，当对应应用位于前台时自动隐藏（外接显示器除外）或保持安静。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(library.appRules) { rule in
                    HStack(spacing: 8) {
                        if let icon = appIcon(for: rule.bundleID) {
                            Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                        } else {
                            Image(systemName: "app").frame(width: 18, height: 18).foregroundStyle(.secondary)
                        }
                        Text(rule.name).lineLimit(1)
                        Spacer()
                        Picker("", selection: Binding(
                            get: { rule.mode },
                            set: { mode in library.setAppRule(AppRule(bundleID: rule.bundleID, name: rule.name, mode: mode)) }
                        )) {
                            ForEach(AppRuleMode.allCases, id: \.self) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 112)
                        .controlSize(.small)
                        Button {
                            library.removeAppRule(bundleID: rule.bundleID)
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("移除规则")
                    }
                }
            }
        }
        .onAppear {
            if installed.isEmpty { installed = Self.scanApplications() }
        }
    }

    private func appIcon(for bundleID: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    private func pickApplication() {
        let panel = NSOpenPanel()
        panel.title = "选择应用"
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url,
              let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
              id != Bundle.main.bundleIdentifier else { return }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        library.setAppRule(AppRule(bundleID: id, name: name, mode: .hide))
    }

    private static func scanApplications() -> [(bundleID: String, name: String)] {
        var found = [String: String]()
        let fm = FileManager.default
        let roots = [
            URL(fileURLWithPath: "/Applications"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        ]
        for root in roots {
            guard let urls = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for url in urls where url.pathExtension == "app" {
                guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { continue }
                let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                found[id] = name
            }
        }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, let name = app.localizedName else { continue }
            if found[id] == nil { found[id] = name }
        }
        return found.map { ($0.key, $0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
