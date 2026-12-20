import AppKit
import SwiftUI

/// The wardrobe beside the character preview: one choice per garment slot, any number of accessories.
struct WardrobeStudio:View {
    @ObservedObject var studio:Studio
    let bones:[String]
    let parts:[String]
    let hasSkirt:Bool
    @State private var editing:String?
    @State private var removing:WardrobeItem?
    @State private var renaming: OutfitPreset?
    @State private var savingPreset = false
    @State private var newPresetName = ""

    private func items(_ slot:WardrobeSlot)->[WardrobeItem] {studio.wardrobe.filter {$0.spec.slot==slot}}

    var body:some View {
        let presets = studio.library.outfitPresets(for: studio.draft.id)
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("服装").font(.headline)
                Spacer()
                Button("恢复默认穿搭") { studio.resetOutfit() }.controlSize(.small)
                Menu {
                    Button("单文件服饰分享包（.otoha-outfit）…"){studio.importWardrobe(.package)}
                    Divider()
                    Menu("服装模型（会动的衣服、裤子、鞋）") {
                        ForEach(WardrobeSlot.garments) {slot in Button(slot.title+"…"){studio.importWardrobe(.garment(slot))}}
                    }
                    Menu("贴图层") {
                        ForEach(WardrobeSlot.garments) {slot in Button(slot.title+"…"){studio.importWardrobe(.overlay(slot))}}
                    }
                    Menu("区域遮罩（只加面料或改色）") {
                        ForEach(WardrobeSlot.garments) {slot in Button(slot.title+"…"){studio.importWardrobe(.mask(slot))}}
                    }
                    Button("饰品模型…"){studio.importWardrobe(.model)}
                    Divider()
                    Button("服饰文件夹（含 item.json）…"){studio.importWardrobe(.folder)}
                } label: {Label("导入",systemImage:"plus")}.fixedSize()
                Menu {
                    if parts.count>1 {
                        ForEach(parts,id:\.self) {part in Button("导出「\(part)」的 UV 模板…"){studio.exportTemplate(part:part)}}
                    } else {
                        Button("导出 UV 模板…"){studio.exportTemplate(part:nil)}.disabled(parts.isEmpty)
                    }
                    Button("导出身体模型（OBJ）…"){studio.exportBody()}
                    Button("在访达中显示服饰文件夹"){studio.revealWardrobe()}
                } label: {Image(systemName:"ellipsis.circle")}
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("服装操作").help("导出 UV 模板或打开服饰文件夹")
            }
            // Outfit Presets quick switcher
            VStack(alignment:.leading,spacing:6) {
                HStack {
                    Text("套装预设").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("存为套装…") {
                        renaming = nil
                        newPresetName = ""
                        savingPreset = true
                    }.controlSize(.small)
                        .popover(isPresented: $savingPreset, arrowEdge: .bottom) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(renaming == nil ? "保存当前穿搭为套装" : "重命名套装").font(.headline)
                                TextField("套装名称（如：舞台装）", text: $newPresetName).frame(width: 190)
                                HStack {
                                    Spacer()
                                    Button("取消") { savingPreset = false }
                                    Button("保存") {
                                        let name = newPresetName.trimmingCharacters(in:.whitespacesAndNewlines)
                                        guard !name.isEmpty else { return }
                                        if var preset = renaming {
                                            preset.name = name
                                            studio.library.updateOutfitPreset(preset,profile:studio.draft.id)
                                        } else { studio.saveCurrentAsPreset(name:name) }
                                        savingPreset = false
                                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                                        .disabled(newPresetName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                                }
                            }.padding(12)
                        }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(presets) { preset in
                            let active = (studio.draft.outfit ?? Outfit()) == preset.outfit
                            Button(preset.name) {
                                studio.applyPreset(preset)
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                            .tint(active ? .accentColor : nil)
                            .contextMenu {
                                if !preset.isBuiltin {
                                    Button("重命名…") {
                                        renaming = preset
                                        newPresetName = preset.name
                                        savingPreset = true
                                    }
                                    Button("用当前穿搭覆盖") {
                                        var updated = preset
                                        updated.outfit = studio.draft.outfit ?? Outfit()
                                        studio.library.updateOutfitPreset(updated,profile:studio.draft.id)
                                    }
                                    Button("删除套装", role: .destructive) { studio.deletePreset(preset) }
                                }
                            }
                        }
                    }.background(HorizontalWheelBridge())
                }
            }
            List {
                ForEach(WardrobeSlot.garments) {slot in
                    Section(slot.title) {
                        choice("原样",detail:nil,selected:studio.worn(slot)==nil){studio.wear(nil,in:slot)}
                        ForEach(items(slot)) {item in
                            choice(item.spec.name,detail:item.summary,selected:studio.worn(slot)==item.id,item:item) {
                                studio.wear(item.id,in:slot)
                            }
                        }
                    }
                }
                Section("饰品") {
                    let accessories=items(.accessory)
                    if accessories.isEmpty {
                        Text("导入 USDZ、SCN、DAE 或 OBJ 模型，挂到头、手、脚等部位，跟着动作一起动。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(accessories) {item in
                        HStack {
                            Toggle(isOn:Binding(get:{studio.wearing(item.id)},set:{studio.setAccessory(item.id,on:$0)})) {
                                label(item.spec.name,detail:item.summary)
                            }.toggleStyle(.checkbox)
                            Spacer()
                            if !item.isBuiltin { editButton(item) }
                        }.contextMenu { if !item.isBuiltin { menu(item) } }
                    }
                }
            }.listStyle(.inset).background(Color(nsColor:.controlBackgroundColor).opacity(0.5),in:RoundedRectangle(cornerRadius:8))
            Text("可直接将 .otoha-outfit 服饰分享包拖放到桌宠身上导入穿戴；右键自定义服饰可导出分享包。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Spacer()
                DraftControls(studio:studio)
            }
        }
        .confirmationDialog("移除服饰？",isPresented:Binding(get:{removing != nil},set:{if !$0 {removing=nil}}),
                            titleVisibility:.visible,presenting:removing) {item in
            Button("移除",role:.destructive){studio.removeWardrobe(item)}
            Button("取消",role:.cancel){}
        } message: {item in Text("「\(item.spec.name)」将移到废纸篓。")}
    }

    private func label(_ title:String,detail:String?)->some View {
        VStack(alignment:.leading,spacing:1) {
            Text(title).lineLimit(1)
            if let detail {Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)}
        }
    }
    private func choice(_ title:String,detail:String?,selected:Bool,item:WardrobeItem?=nil,action:@escaping ()->Void)->some View {
        HStack {
            Image(systemName:selected ? "largecircle.fill.circle":"circle").foregroundStyle(selected ? Color.accentColor:.secondary)
            label(title,detail:detail)
            Spacer()
            if let item, !item.isBuiltin {editButton(item)}
        }
        .contentShape(Rectangle()).onTapGesture(perform:action)
        .accessibilityElement(children:.combine).accessibilityAddTraits(selected ? [.isButton,.isSelected]:.isButton)
        .contextMenu {if let item, !item.isBuiltin {menu(item)}}
    }
    @ViewBuilder private func menu(_ item:WardrobeItem)->some View {
        Button("调整…"){editing=item.id}
        Button("导出为 .otoha-outfit 分享包…"){studio.exportOutfitPackage(item)}
        Divider()
        Button("移除…",role:.destructive){removing=item}
    }
    private func editButton(_ item:WardrobeItem)->some View {
        Button {editing=item.id} label: {Image(systemName:"slider.horizontal.3")}
            .buttonStyle(.borderless).help("调整").accessibilityLabel("调整\(item.spec.name)")
            .popover(isPresented:Binding(get:{editing==item.id},set:{if !$0 && editing==item.id {editing=nil}}),arrowEdge:.leading) {
                WardrobeEditor(studio:studio,id:item.id,bones:bones,parts:parts,hasSkirt:hasSkirt){editing=nil;removing=item}
            }
    }
}

private struct WardrobeEditor:View {
    @ObservedObject var studio:Studio
    let id:String
    let bones:[String]
    let parts:[String]
    let hasSkirt:Bool
    let remove:()->Void
    @State private var name=""
    @State private var density=1.0
    @State private var offset=[0.0,0.0,0.0]
    @State private var size=1.0

    private var item:WardrobeItem? {studio.wardrobe.first {$0.id==id}}
    private func spec<T>(_ path:WritableKeyPath<WardrobeItem.Spec,T>,_ fallback:T)->Binding<T> {
        Binding(get:{item?.spec[keyPath:path] ?? fallback},set:{value in
            guard var next=item else {return}
            next.spec[keyPath:path]=value
            studio.update(next)
        })
    }
    private func vector(_ path:WritableKeyPath<WardrobeItem.Spec,[Float]?>,_ axis:Int,scale:Float)->Binding<Double> {
        Binding(get:{
            let values=item?.spec[keyPath:path] ?? []
            return Double((values.indices.contains(axis) ? values[axis]:0)*scale)
        },set:{value in
            guard var next=item else {return}
            var values=next.spec[keyPath:path] ?? []
            while values.count<3 {values.append(0)}
            values[axis]=Float(value)/scale
            next.spec[keyPath:path]=values
            studio.update(next)
        })
    }

    var body:some View {
        Form {
            if let item {
                TextField("名称",text:$name).onSubmit(commitName)
                if item.isAccessory {accessory}
                else {
                    if let template = item.patternTemplate {
                        Text("沿用「\(template.spec.name)」的版型和动作修形").font(.caption).foregroundStyle(.secondary)
                    } else if item.isGarment { fitting(item) }
                    garment(item)
                }
                HStack {
                    Button("移除…",role:.destructive,action:remove)
                    Spacer()
                    Button("在访达中显示"){NSWorkspace.shared.activateFileViewerSelecting([item.folder])}
                }
            }
        }
        .formStyle(.grouped).frame(width:320)
        .onAppear {
            name=item?.spec.name ?? "";density=item?.spec.fabricScale ?? 1
            let p=item?.spec.position ?? []
            offset=(0..<3).map {p.indices.contains($0) ? Double(p[$0])*100:0}
            size=Double(item?.spec.scale ?? 1)
        }
        .onDisappear(perform:commitName)
    }
    private func commitName() {
        let trimmed=name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !trimmed.isEmpty,var next=item,next.spec.name != trimmed else {return}
        next.spec.name=trimmed
        studio.update(next)
    }
    /// Refitting takes a moment, so position and size apply when the slider is released.
    private func commitFit() {
        guard var next=item else {return}
        next.spec.position=offset.map {Float(($0).rounded())/100}
        next.spec.scale=Float((size*100).rounded()/100)
        studio.update(next)
    }
    @ViewBuilder private func fitting(_ item:WardrobeItem)->some View {
        Section("穿着") {
            if item.spec.slot == .bottom {
                Picker("跟随方式",selection:spec(\.follow,GarmentFollow.auto)) {
                    ForEach(GarmentFollow.allCases) {Text($0.title).tag(Optional($0))}
                }
                Text("自动模式按两腿之间的连接识别裙摆。裤装识别有误时可选贴身。").font(.caption).foregroundStyle(.secondary)
            }
            Picker("骨骼权重",selection:spec(\.weights,GarmentWeights.auto)) {
                ForEach(GarmentWeights.allCases) {Text($0.title).tag(Optional($0))}
            }
            Text(studio.garmentStatus[item.id] ?? "穿上后显示权重来源。已在同一套骨架上绑好的服装会保留作者刷的权重。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if hasSkirt {
                Toggle("隐藏原来的裙子",isOn:Binding(get:{item.spec.hideOriginal ?? (item.spec.slot == .bottom)},set:{on in
                    guard var next=self.item else {return}
                    next.spec.hideOriginal=on
                    studio.update(next)
                }))
            }
        }
        Section("对齐") {
            Button("重置偏移和大小") { offset = [0,0,0]; size = 1; commitFit() }
            ForEach(0..<3,id:\.self) {axis in
                Slider(value:$offset[axis],in:-10...10,onEditingChanged:{if !$0 {commitFit()}}) {
                    Text(["左右","上下","前后"][axis])
                }
            }
            Slider(value:$size,in:0.8...1.25,onEditingChanged:{if !$0 {commitFit()}}) {Text("大小")}
            Text("偏移 \(offset.map {String(format:"%.0f",$0)}.joined(separator:" / ")) 厘米，大小 \(String(format:"%.2f",size)) 倍。松手后重新贴合。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private func garment(_ item:WardrobeItem)->some View {
        Section("面料") {
            Picker("纹理",selection:spec(\.fabric,Fabric.none)) {
                ForEach(Fabric.allCases) {Text($0.title).tag(Optional($0))}
            }
            if (item.spec.fabric ?? .none) != .none {
                Slider(value:$density,in:0.5...4,label:{Text("纹理大小")},
                       minimumValueLabel:{Text("细")},maximumValueLabel:{Text("粗")},onEditingChanged:{editing in
                    guard !editing,var next=self.item else {return}
                    next.spec.fabricScale=(density*10).rounded()/10
                    studio.update(next)
                })
            }
            if item.spec.normal != nil {
                Text("已附带法线贴图，区域内使用它代替纹理图案。").font(.caption).foregroundStyle(.secondary)
            }
        }
        Section("颜色") {
            Toggle("改色",isOn:Binding(get:{item.spec.tint != nil},set:{on in
                guard var next=self.item else {return}
                next.spec.tint=on ? (next.spec.tint ?? "#5B7DB1"):nil
                studio.update(next)
            }))
            if let tint=item.spec.tint.flatMap(OutfitPainter.color) {
                ColorPicker("颜色",selection:Binding(get:{Color(cgColor:tint)},set:{color in
                    guard var next=self.item,let hex=OutfitPainter.hex(NSColor(color).cgColor) else {return}
                    next.spec.tint=hex
                    studio.update(next)
                }),supportsOpacity:false)
                Text(item.spec.pattern == nil ? "保留原有的明暗和褶皱，只换色相和饱和度。" : "颜色叠加在原面料上，选白色保留原色。").font(.caption).foregroundStyle(.secondary)
            }
        }
        if parts.count>1 && !item.isGarment {
            Section("部件") {
                Picker("绘制到",selection:spec(\.part,nil)) {
                    Text("默认（\(parts[0])）").tag(String?.none)
                    ForEach(parts,id:\.self) {Text($0).tag(Optional($0))}
                }
            }
        }
    }
    @ViewBuilder private var accessory:some View {
        Section("位置") {
            Button("重置偏移、旋转和大小") {
                guard var next = item else { return }
                next.spec.position = nil
                next.spec.rotation = nil
                next.spec.scale = nil
                studio.update(next)
            }
            Picker("挂在",selection:spec(\.bone,"Head")) {
                ForEach(bones,id:\.self) {Text(WardrobeBones.title($0)).tag(Optional($0))}
            }
            ForEach(0..<3,id:\.self) {axis in
                Slider(value:vector(\.position,axis,scale:100),in:-30...30) {
                    Text(["X 偏移","Y 偏移","Z 偏移"][axis])
                }
            }
            Text("偏移以厘米计，方向跟随所挂骨骼。").font(.caption).foregroundStyle(.secondary)
        }
        Section("旋转与大小") {
            ForEach(0..<3,id:\.self) {axis in
                Slider(value:vector(\.rotation,axis,scale:1),in:-180...180) {
                    Text(["绕 X","绕 Y","绕 Z"][axis])
                }
            }
            Slider(value:Binding(get:{Double(item?.spec.scale ?? 1)},set:{value in
                guard var next=item else {return}
                next.spec.scale=Float((value*100).rounded()/100)
                studio.update(next)
            }),in:0.05...3) {Text("大小")}
            Text("当前 \(Double(item?.spec.scale ?? 1).formatted(.number.precision(.fractionLength(2)))) 倍")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
