import AppKit
import SceneKit

/// Plain test garments built from cylinders around the bind-pose body: straight trousers and a short-sleeved top.
/// Each is worn through the wardrobe, then every action is replayed on the CPU to measure how it follows the body.
func checkGarments(_ view: PetView, library: Library, scratch: URL) throws {
    let files = FileManager.default
    let source = scratch.appendingPathComponent("garment-source")
    try? files.removeItem(at:source)
    try files.createDirectory(at:source,withIntermediateDirectories:true)
    view.show(nil,profile:.original)
    let c = view.player.character
    guard let part = view.bodyParts.first, let body = SkinnedSurface(geometry:part.geometry,skin:part.skin) else {
        throw PetError("验证失败 · 读取内置身体")
    }
    let names = part.skin.bones.map { $0.name ?? "" }
    let bind = (part.skin.boneInverseBindTransforms ?? []).map { simd_float4x4($0.scnMatrix4Value).inverse }
    func joint(_ role: String) -> SIMD3<Float> {
        let c = bind[names.firstIndex(of:"mixamorig:"+role)!].columns.3
        return SIMD3(c.x,c.y,c.z)
    }
    let height = joint("HeadTop_End").y
    let cm = 160/height   // report as if the figure were 160 cm tall

    /// Body extent around a segment (95th percentile, ignoring stray skirt-weighted vertices),
    /// from vertices whose main bone is one of `roles`.
    func radius(from a: SIMD3<Float>, to b: SIMD3<Float>, roles: Set<String>, percentile: Float = 0.95) -> Float {
        let axis = simd_normalize(b-a), length = simd_distance(a,b)
        var r = [Float]()
        for (i,p) in body.positions.enumerated() {
            let bone = body.dominant(i)
            guard bone < names.count, roles.contains(String(names[bone].dropFirst("mixamorig:".count))) else { continue }
            let t = simd_dot(p-a,axis)
            guard t >= -0.01, t <= length+0.01 else { continue }
            r.append(simd_length(p-a-axis*t))
        }
        r.sort()
        return r.isEmpty ? 0.05 : r[Int(Float(r.count-1)*percentile)]
    }
    /// Open tubes along segments, written as an OBJ the wardrobe imports like any other model.
    func tubes(_ segments: [(SIMD3<Float>,SIMD3<Float>,Float)], to name: String) throws -> URL {
        var text = "", count = 0
        let sides = 24, rings = 28
        for (a,b,r) in segments {
            let axis = simd_normalize(b-a)
            let side = simd_normalize(simd_cross(axis,abs(axis.y) > 0.9 ? SIMD3(1,0,0) : SIMD3(0,1,0)))
            let up = simd_cross(side,axis)
            for k in 0...rings {
                let center = a+(b-a)*(Float(k)/Float(rings))
                for s in 0..<sides {
                    let angle = Float(s)/Float(sides)*2*Float.pi
                    let n = side*cos(angle)+up*sin(angle)
                    let p = center+n*r
                    text += "v \(p.x) \(p.y) \(p.z)\nvn \(n.x) \(n.y) \(n.z)\nvt \(Float(s)/Float(sides)) \(Float(k)/Float(rings))\n"
                }
            }
            for k in 0..<rings { for s in 0..<sides {
                let i = count+k*sides+s+1, j = count+k*sides+(s+1)%sides+1
                let p = i+sides, q = j+sides
                text += "f \(i)/\(i)/\(i) \(j)/\(j)/\(j) \(q)/\(q)/\(q)\nf \(i)/\(i)/\(i) \(q)/\(q)/\(q) \(p)/\(p)/\(p)\n"
            } }
            count += (rings+1)*sides
        }
        let url = source.appendingPathComponent(name)
        try text.write(to:url,atomically:true,encoding:.utf8)
        return url
    }

    let legRoles: Set<String> = ["LeftUpLeg","LeftLeg","RightUpLeg","RightLeg"]
    let hips = joint("Hips"), waist = SIMD3(hips.x,hips.y+0.05,hips.z)
    let crotch = min(joint("LeftUpLeg").y,joint("RightUpLeg").y)-0.03
    var pantsSegments: [(SIMD3<Float>,SIMD3<Float>,Float)] = [
        (SIMD3(hips.x,crotch,hips.z),waist,radius(from:SIMD3(hips.x,crotch,hips.z),to:waist,roles:["Hips","Spine","LeftUpLeg","RightUpLeg"])+0.012)
    ]
    for side in ["Left","Right"] {
        let top = joint(side+"UpLeg"), ankle = joint(side+"Foot")
        // Straight legs: one radius from the thigh down to the ankle.
        // Straight legs stay on their own side of the midline, as real trousers do.
        let r = min(radius(from:top,to:ankle,roles:legRoles.filter { $0.hasPrefix(side) })+0.01,abs(top.x)-0.004)
        pantsSegments.append((SIMD3(top.x,crotch+0.02,top.z),SIMD3(top.x,ankle.y+0.015,top.z),r))
    }
    let pantsURL = try tubes(pantsSegments,to:"straight-trousers.obj")
    let neck = joint("Neck")
    // Torso to the armpits, a collar that hugs the neck, and short sleeves.
    let armpit = min(joint("LeftArm").y,joint("RightArm").y)-0.02
    let bodyBottom = SIMD3(hips.x,hips.y+0.02,hips.z), bodyTop = SIMD3(hips.x,armpit,hips.z)
    var topSegments: [(SIMD3<Float>,SIMD3<Float>,Float)] = [
        (bodyBottom,bodyTop,radius(from:bodyBottom,to:bodyTop,roles:["Spine","Spine1","Spine2"])+0.012),
        (SIMD3(neck.x,neck.y-0.05,neck.z),SIMD3(neck.x,neck.y+0.01,neck.z),
         // The median, so hair at the nape does not widen the collar.
         radius(from:SIMD3(neck.x,neck.y-0.05,neck.z),to:SIMD3(neck.x,neck.y+0.01,neck.z),roles:["Neck"],percentile:0.5)+0.008)
    ]
    for side in ["Left","Right"] {
        let shoulder = joint(side+"Arm"), elbow = joint(side+"ForeArm")
        // A sleeve around the upper arm, from just past the shoulder ball to above the elbow.
        let sleeveStart = shoulder+(elbow-shoulder)*0.15, sleeveEnd = shoulder+(elbow-shoulder)*0.6
        topSegments.append((sleeveStart,sleeveEnd,radius(from:sleeveStart,to:sleeveEnd,roles:[side+"Arm"])+0.012))
    }
    let topURL = try tubes(topSegments,to:"short-sleeve-top.obj")

    let profile = "original"
    try? files.removeItem(at:library.wardrobeFolder(profile))
    let pants = try library.importWardrobe(pantsURL,as:.garment(.bottom),profile:profile)
    let top = try library.importWardrobe(topURL,as:.garment(.top),profile:profile)
    try check(pants.isGarment && pants.spec.slot == .bottom && top.spec.slot == .top,"导入下装和上衣服装模型")
    let items = library.wardrobe(profile)

    func garmentNodes() -> [SCNNode] { c.root.childNodes.filter { $0.name == "garment" } }
    func bodyGeometry() -> SCNGeometry? { c.bodyNode?.geometry }
    func wear(_ outfit: Outfit, nodes: Int) throws {
        view.dress(outfit,items:items)
        let deadline = Date().addingTimeInterval(120)
        while !view.outfitSettled && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.05)) }
        let builtins = view.modular?.parts.filter { $0.node !== c.bodyNode }.count ?? 0
        try check(view.outfitSettled && garmentNodes().count == nodes+builtins && view.garmentStatus.count == nodes,
                  "后台贴合后挂上 \(nodes) 件服装")
    }
    let skirtBones = Set(names.indices.filter { GarmentFitter.isSkirtBone(names[$0]) })
    let skirtTriangles = (0..<body.triangles.count/3).filter { t in
        (0..<3).filter { skirtBones.contains(body.dominant(Int(body.triangles[t*3+$0]))) }.count >= 2
    }
    let bodyKey = GarmentBody(key:"builtin",parts:[(part.geometry,part.skin)])
    // The leg surface the trousers follow: skirt influence handed back to the legs, as the fitter does.
    let limbTarget = GarmentFitter.followTargets(boneNames:names,parents:bodyKey.boneParents,skirt:false)

    struct Report { var edge: Float = 0; var holes = 0.0; var inside = 0.0; var crossing = 0; var bareCrossing = 0 }
    /// Replays every action on the CPU with the same linear skinning SceneKit uses and measures what would show:
    /// openings (waist, hems, cuffs, neck) leaving the skin, hidden skin no longer under the cloth, skin poking through,
    /// and trouser legs touching each other compared with the bare legs.
    func measure(_ item: WardrobeItem, label: String, segments: [(SIMD3<Float>,SIMD3<Float>,Float)]) throws -> Report {
        guard let fit = GarmentLibrary.shared.fit(item,on:bodyKey) else { throw PetError("验证失败 · \(label)贴合") }
        let inverses = (part.skin.boneInverseBindTransforms ?? []).map { simd_float4x4($0.scnMatrix4Value) }
        let bones = part.skin.bones
        let limbs = fit.follow == .limbs
        func skin(_ p: SIMD3<Float>, _ j: SIMD4<UInt16>, _ w: SIMD4<Float>, _ m: [simd_float4x4], limb: Bool = false) -> SIMD3<Float> {
            var out = SIMD4<Float>(0,0,0,0)
            for k in 0..<4 where w[k] > 0 { out += w[k]*(m[limb ? limbTarget[Int(j[k])] : Int(j[k])]*SIMD4(p,1)) }
            return SIMD3(out.x,out.y,out.z)
        }
        let triangles = fit.parts.flatMap(\.triangles)
        // Openings: edges used by one triangle, after welding vertices split at UV seams.
        var weld = [SIMD3<Int32>:Int](), id = [Int](repeating:0,count:fit.positions.count)
        for (i,p) in fit.positions.enumerated() {
            let k = SIMD3(Int32((p.x*20000).rounded()),Int32((p.y*20000).rounded()),Int32((p.z*20000).rounded()))
            if let w = weld[k] { id[i] = w } else { weld[k] = i; id[i] = i }
        }
        var edges = [SIMD2<Int>:Int]()
        for t in 0..<triangles.count/3 { for e in 0..<3 {
            let a = id[Int(triangles[t*3+e])], b = id[Int(triangles[t*3+(e+1)%3])]
            edges[SIMD2(min(a,b),max(a,b)),default:0] += 1
        } }
        let open = Set(edges.filter { $0.value == 1 }.flatMap { [$0.key.x,$0.key.y] })
        // Only real openings count: a tube end tucked inside another tube (a sleeve top inside the torso) is a seam.
        func insideOther(_ p: SIMD3<Float>) -> Bool {
            segments.contains { a,b,r in
                let axis = simd_normalize(b-a), t = simd_dot(p-a,axis)
                return t > 0.002 && t < simd_distance(a,b)-0.002 && simd_length(p-a-axis*t) < r-0.002
            }
        }
        // Judge on the model as authored; the fitted copy has been pushed off the skin.
        let authored = try GarmentMesh.load(item).positions
        let rim = fit.positions.indices.filter { open.contains(id[$0]) && !insideOther(authored[$0]) }
        func anchor(_ i: Int, _ m: [simd_float4x4]?) -> (SIMD3<Float>,SIMD3<Float>) {
            let a = fit.anchors[i]
            var p = SIMD3<Float>.zero, n = SIMD3<Float>.zero
            for k in 0..<3 {
                let v = Int(body.triangles[a.triangle*3+k])
                guard let m else { p += body.positions[v]*a.bary[k]; n += body.normals[v]*a.bary[k]; continue }
                let s = skin(body.positions[v],body.joints[v],body.weights[v],m,limb:limbs)
                p += s*a.bary[k]
                n += (skin(body.positions[v]+body.normals[v]*0.01,body.joints[v],body.weights[v],m,limb:limbs)-s)*a.bary[k]
            }
            return (p,simd_normalize(n))
        }
        // Detaching means an opening lifting off the body, not sliding along it: measure each opening vertex against
        // the nearest skin in every pose (hanging hair excluded), relative to the bind pose.
        let neckY = joint("Neck").y
        let headBone = names.firstIndex(of:"mixamorig:Head")!
        let near = body.positions.indices.filter { v in
            !(limbTarget[body.dominant(v)] == headBone && body.positions[v].y < neckY) &&
            rim.contains { simd_distance(fit.positions[$0],body.positions[v]) < 0.1 }
        }
        func nearestSkin(_ p: SIMD3<Float>, _ grid: [SIMD3<Int32>:[SIMD3<Float>]]) -> Float {
            let k = SIMD3(Int32(floor(p.x/0.02)),Int32(floor(p.y/0.02)),Int32(floor(p.z/0.02)))
            var best = Float.infinity
            for x in -3...3 { for y in -3...3 { for z in -3...3 {
                for q in grid[k &+ SIMD3(Int32(x),Int32(y),Int32(z))] ?? [] { best = min(best,simd_distance(p,q)) }
            } } }
            return best
        }
        func skinGrid(_ points: [SIMD3<Float>]) -> [SIMD3<Int32>:[SIMD3<Float>]] {
            var grid = [SIMD3<Int32>:[SIMD3<Float>]]()
            for p in points { grid[SIMD3(Int32(floor(p.x/0.02)),Int32(floor(p.y/0.02)),Int32(floor(p.z/0.02))),default:[]].append(p) }
            return grid
        }
        let restGrid = skinGrid(near.map { body.positions[$0] })
        let rest = rim.map { min(0.06,nearestSkin(fit.positions[$0],restGrid)) }
        // The seam where visible skin meets hidden skin: covered vertices that also belong to a visible triangle.
        let hiddenSet = fit.hidden[0] ?? []
        var seam = Set<Int>()
        for t in 0..<body.triangles.count/3 where !hiddenSet.contains(t) {
            for k in 0..<3 { seam.insert(Int(body.triangles[t*3+k])) }
        }
        let covered = (fit.covers[0] ?? [:]).filter { seam.contains($0.key) }
        let mid = (joint("LeftUpLeg").x+joint("RightUpLeg").x)/2
        let below = fit.positions.indices.filter { fit.positions[$0].y < crotch-0.05 }
        let left = below.filter { fit.positions[$0].x > mid }, right = below.filter { fit.positions[$0].x < mid }
        func bare(_ side: String) -> [Int] {
            body.positions.indices.filter { i in
                let bone = names[body.dominant(i)]
                return (bone == "mixamorig:\(side)UpLeg" || bone == "mixamorig:\(side)Leg") && i % 7 == 0
            }
        }
        let bareLeft = bare("Left"), bareRight = bare("Right")
        var report = Report(), holes = 0, holeSamples = 0, inside = 0, samples = 0
        var worst = ("",Float(0))
        for action in PetAction.allCases {
            try c.prepare(action)
            let d = c.duration(action)
            var crossed = false, bareCrossed = false
            for f in 0...11 {
                c.apply(c.sample(action,d*Double(f)/11))
                let m = bones.indices.map { bones[$0].simdWorldTransform*inverses[$0] }
                let moved = fit.positions.indices.map { skin(fit.positions[$0],fit.joints[$0],fit.weights[$0],m) }
                let skinNow = skinGrid(near.map { skin(body.positions[$0],body.joints[$0],body.weights[$0],m) })
                for (k,i) in rim.enumerated() {
                    let gap = min(0.06,nearestSkin(moved[i],skinNow))-rest[k]
                    if gap > report.edge { report.edge = gap; worst = (action.title,gap) }
                }
                for i in stride(from:0,to:moved.count,by:2) {
                    let (p,n) = anchor(i,m)
                    guard simd_distance(moved[i],p) < 0.03 else { continue }
                    samples += 1
                    if simd_dot(moved[i]-p,n) < -0.005 { inside += 1 }
                }
                for (v,cover) in covered {
                    let b = skin(body.positions[v],body.joints[v],body.weights[v],m)
                    let n = simd_normalize(skin(body.positions[v]+body.normals[v]*0.01,body.joints[v],body.weights[v],m)-b)
                    var q = SIMD3<Float>.zero
                    for k in 0..<3 { q += moved[Int(triangles[cover.triangle*3+k])]*cover.bary[k] }
                    let along = simd_dot(q-b,n), across = simd_length(q-b-n*along)
                    holeSamples += 1
                    if along < -0.003 || across > 0.02 { holes += 1 }
                }
                if !crossed && !left.isEmpty && !right.isEmpty {
                    let others = right.map { moved[$0] }
                    crossed = left.contains { i in others.contains { simd_distance($0,moved[i]) < 0.004 } }
                }
                if !bareCrossed && !left.isEmpty {
                    let r = bareRight.map { skin(body.positions[$0],body.joints[$0],body.weights[$0],m) }
                    bareCrossed = bareLeft.contains { i in
                        let l = skin(body.positions[i],body.joints[i],body.weights[i],m)
                        return r.contains { simd_distance($0,l) < 0.004 }
                    }
                }
            }
            if crossed { report.crossing += 1 }
            if bareCrossed { report.bareCrossing += 1 }
        }
        report.edge *= cm
        report.holes = Double(holes)/Double(max(1,holeSamples))
        report.inside = Double(inside)/Double(max(1,samples))
        print(String(format:"%@：开口离开最近皮肤最多 %.1f cm（%@），被藏的皮肤露出 %.3f%%，皮肤穿出 %.3f%%%@",
                     label,report.edge,worst.0,report.holes*100,report.inside*100,
                     left.isEmpty ? "" : String(format:"，裤腿相碰 %d / %d 个动作（光腿本身相碰 %d）",report.crossing,PetAction.allCases.count,report.bareCrossing)))
        return report
    }

    let uniformCount = c.schoolSkin?.baseGeometry?.elements.first?.primitiveCount
    func visibleCount() -> Int? {
        guard let panels = view.modular else { return bodyGeometry()?.elements.first?.primitiveCount }
        return panels.parts.filter { $0.piece.source == "school" }.reduce(0) {
            $0 + ($1.node.geometry?.elements.first?.primitiveCount ?? 0)
        }
    }
    func hasOriginalSkirt() -> Bool {
        let lining = view.modular.map { $0.parts.contains { $0.piece.layer == .bottom && $0.node.geometry?.elements.count == 2 } }
        return (lining ?? (bodyGeometry()?.elements.count == 2)) && view.springs?.names.contains("SkirtFollow_Hips") == true
    }
    // Trousers replace the skirt and its lining, and hide the legs they cover.
    var outfit = Outfit()
    outfit.worn[WardrobeSlot.bottom.rawValue] = pants.id
    try wear(outfit,nodes:1)
    let pantsFit = GarmentLibrary.shared.fit(pants,on:bodyKey)!
    try check(pantsFit.follow == .limbs,"直筒裤自动识别为贴身跟随")
    try check(pantsFit.hidesLining && bodyGeometry()?.elements.count == 1,"换上裤子后去掉裙内白色打底")
    let pantsHidden = pantsFit.hidden[0] ?? []
    try check(skirtTriangles.allSatisfy { pantsHidden.contains($0) },"换上裤子后隐藏原来的裙子")
    try check(pantsHidden.count > skirtTriangles.count+1000,"裤子盖住的腿部一并隐藏")
    let node = garmentNodes()[0]
    try check(node.skinner?.bones.count == part.skin.bones.count,"裤子用身体的同一套骨骼蒙皮")
    let trousers = try measure(pants,label:"直筒裤",segments:pantsSegments)

    // A top keeps the skirt and hides the torso and upper arms it covers.
    outfit = Outfit()
    outfit.worn[WardrobeSlot.top.rawValue] = top.id
    try wear(outfit,nodes:1)
    let topFit = GarmentLibrary.shared.fit(top,on:bodyKey)!
    try check(topFit.follow == .limbs && !topFit.hidesLining && hasOriginalSkirt(),"上衣保留原来的裙子")
    let topHidden = topFit.hidden[0] ?? []
    try check(!topHidden.isEmpty && skirtTriangles.allSatisfy { !topHidden.contains($0) },"上衣只隐藏盖住的躯干和上臂")
    let shirt = try measure(top,label:"短袖上衣",segments:topSegments)

    // Both at once, then off again.
    outfit.worn[WardrobeSlot.bottom.rawValue] = pants.id
    try wear(outfit,nodes:2)
    let both = (bodyGeometry()?.elements.first?.primitiveCount ?? 0)
    try check(both == body.triangles.count/3-pantsHidden.union(topHidden).count,"同时穿上衣和裤子时合并隐藏")
    try wear(Outfit(),nodes:0)
    try check(uniformCount != nil && visibleCount() == uniformCount &&
              hasOriginalSkirt() && view.garmentStatus.isEmpty,
              "脱下服装后恢复校服身体和百褶裙")
    try check(trousers.edge < 2 && shirt.edge < 2,"全部动作中腰头、裤脚、袖口、领口离开最近皮肤不超过 2 cm")
    try check(trousers.holes < 0.005 && shirt.holes < 0.005,"全部动作中被隐藏的身体始终有衣服盖着")
    try check(trousers.inside < 0.02 && shirt.inside < 0.02,"全部动作中皮肤穿出衣服少于 2%")
    // A garment already rigged on this skeleton, written the way the FBX converter writes one, with weights a person
    // painted: every vertex on exactly one bone, unlike anything the transfer would produce.
    func rigged(_ name: String, shift: Float) throws -> WardrobeItem {
        let folder = library.wardrobeFolder(profile).appendingPathComponent(UUID().uuidString)
        let cache = folder.appendingPathComponent(GarmentMesh.fbxCache)
        try files.createDirectory(at:cache,withIntermediateDirectories:true)
        try Data().write(to:folder.appendingPathComponent("rigged.fbx"))
        let kept = names.indices.filter { !names[$0].isEmpty }
        let order = Dictionary(uniqueKeysWithValues:kept.enumerated().map { ($1,$0) })
        func floats(_ m: simd_float4x4) -> [Float] { [m.columns.0,m.columns.1,m.columns.2,m.columns.3].flatMap { [$0.x,$0.y,$0.z,$0.w] } }
        let nodes: [[String:Any]] = kept.map { i in
            var bindMatrix = bind[i]; bindMatrix.columns.3.y += shift
            return ["name":names[i],"parent":order[bodyKey.boneParents[i]] ?? -1,"local":floats(matrix_identity_float4x4),
                    "inverse":floats(bindMatrix.inverse),"joint":true]
        }
        let mesh = try GarmentMesh.load(pants)
        let knee = joint("LeftLeg").y, crotchY = crotch
        var vertex = [Float](), weight = [Float](), bone = [UInt16]()
        for (i,p) in mesh.positions.enumerated() {
            let role = p.y > crotchY ? "Hips" : ((p.x > 0 ? "Left" : "Right")+(p.y > knee ? "UpLeg" : "Leg"))
            vertex += [p.x,p.y,p.z,mesh.normals[i].x,mesh.normals[i].y,mesh.normals[i].z,mesh.uvs[i].x,1-mesh.uvs[i].y]
            weight += [1,0,0,0]
            bone += [UInt16(order[names.firstIndex(of:"mixamorig:"+role)!]!),0,0,0]
        }
        let triangles = mesh.parts.flatMap(\.triangles)
        try vertex.withUnsafeBytes { try Data($0).write(to:cache.appendingPathComponent("pants.vertex")) }
        try triangles.withUnsafeBytes { try Data($0).write(to:cache.appendingPathComponent("pants.tri")) }
        try weight.withUnsafeBytes { try Data($0).write(to:cache.appendingPathComponent("pants.weight")) }
        try bone.withUnsafeBytes { try Data($0).write(to:cache.appendingPathComponent("pants.bone")) }
        let model: [String:Any] = ["nodes":nodes,"parts":[["name":"pants","vertices":mesh.positions.count,"triangles":triangles.count/3,
                                                           "skin":true,"color":[0.3,0.3,0.35],"texture":""]]]
        try JSONSerialization.data(withJSONObject:model).write(to:cache.appendingPathComponent("model.json"))
        let item = WardrobeItem(id:folder.lastPathComponent,folder:folder,spec:WardrobeItem.Spec(name:name,slot:.bottom,mesh:"rigged.fbx"))
        try library.save(item)
        return item
    }
    let authored = try rigged("已绑骨的裤子",shift:0)
    guard let own = GarmentLibrary.shared.fit(authored,on:bodyKey) else { throw PetError("验证失败 · 已绑骨服装贴合") }
    let ownMesh = try GarmentMesh.load(authored)
    let painted = ownMesh.positions.indices.allSatisfy { i in
        let expected = bodyKey.boneNames.firstIndex(of:ownMesh.skin!.names[Int(ownMesh.skin!.joints[i][0])])!
        return own.weights[i][0] == 1 && Int(own.joints[i][0]) == expected
    }
    try check(own.weightSource == .own && painted,"同一套骨架绑好的服装原样使用自带权重")
    try check(own.hidesLining && !(own.hidden[0] ?? []).isEmpty,"使用自带权重时照样替换裙子并隐藏盖住的身体")
    var forced = authored; forced.spec.weights = .transfer
    try check(GarmentLibrary.shared.fit(forced,on:bodyKey)?.weightSource == .transferred,"可改为从身体继承权重")
    let shifted = try rigged("骨架不一致的裤子",shift:0.1)
    let fallback = GarmentLibrary.shared.fit(shifted,on:bodyKey)
    try check(fallback?.weightSource == .transferred && (fallback?.note ?? "").contains("不一致"),
              "骨架与角色相差 10 厘米时改为从身体继承并说明原因")
    print("骨架不一致时的说明：\(fallback?.status ?? "")")

    // Fits are cached in the garment's folder: the second launch reads instead of refitting.
    let cacheFolder = pants.folder.appendingPathComponent(GarmentLibrary.cacheFolder)
    try? files.removeItem(at:cacheFolder)
    GarmentLibrary.shared.purgeMemory()
    var start = Date()
    let fresh = GarmentLibrary.shared.fit(pants,on:bodyKey)!
    let fitting = Date().timeIntervalSince(start)
    try check(((try? files.contentsOfDirectory(atPath:cacheFolder.path)) ?? []).count == 1,"贴合结果写入服装文件夹")
    GarmentLibrary.shared.purgeMemory()
    start = Date()
    let reloaded = GarmentLibrary.shared.fit(pants,on:bodyKey)!
    let reading = Date().timeIntervalSince(start)
    try check(reloaded.positions == fresh.positions && reloaded.joints == fresh.joints && reloaded.weights == fresh.weights &&
              reloaded.hidden == fresh.hidden && reloaded.hidesLining == fresh.hidesLining && reloaded.follow == fresh.follow &&
              reloaded.anchors.count == fresh.anchors.count && reloaded.covers[0]?.count == fresh.covers[0]?.count,
              "从缓存读取的贴合结果与重新计算一致")
    var moved = pants; moved.spec.position = [0,0.01,0]
    _ = GarmentLibrary.shared.fit(moved,on:bodyKey)
    try check(((try? files.contentsOfDirectory(atPath:cacheFolder.path)) ?? []).count == 2,"调整对齐后另存一份贴合结果")
    print(String(format:"直筒裤（%d 顶点）首次贴合 %.2f 秒，从缓存读取 %.3f 秒",fresh.positions.count,fitting,reading))
    try check(reading < fitting/5,"从缓存读取明显快于重新贴合")

    // FBX garments go through the bundled converter at import; an imported character wears garments on its own skeleton.
    let fbx = URL(fileURLWithPath:"/private/tmp/deskmate-alt.fbx")
    if files.fileExists(atPath:fbx.path) {
        let converted = try library.importWardrobe(fbx,as:.garment(.top),profile:profile)
        try check(files.fileExists(atPath:converted.folder.appendingPathComponent(GarmentMesh.fbxCache+"/model.json").path)
                  && (try GarmentMesh.load(converted)).triangleCount > 0,"FBX 服装导入时转换并可读取")
    }
    let imported = try ImportedModel(directory:URL(fileURLWithPath:"/private/tmp/deskmate-fbx-test"))
    view.show(imported,profile:.original)
    var importedOutfit = Outfit()
    importedOutfit.worn[WardrobeSlot.bottom.rawValue] = pants.id
    view.dress(importedOutfit,items:library.wardrobe(profile))
    let importedDeadline = Date().addingTimeInterval(120)
    while !view.outfitSettled && Date() < importedDeadline { RunLoop.main.run(until:Date().addingTimeInterval(0.05)) }
    let worn = imported.skeleton.childNodes.filter { $0.name == "garment" }
    try check(worn.count == 1 && worn[0].skinner?.bones.count == imported.nodes.count,"导入角色用自己的骨架穿上服装")
    view.show(nil,profile:.original)
    try files.removeItem(at:library.wardrobeFolder(profile))
    try? files.removeItem(at:source)
}
