import AppKit
import Metal
import SceneKit

func runYogaChecks(_ args: [String]) throws {
    let folder = URL(fileURLWithPath:args[2],isDirectory:true)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    if args[1] == "--yoga-report" {
        guard args.count == 4, let jobs = Int(args[3]), jobs > 0 else { throw PetError("缺少分片数") }
        return try yogaReport(folder,jobs:jobs)
    }
    _ = NSApplication.shared
    let view = PetView(character:try Character(resources:Bundle.main.resourceURL!))
    view.preview = true
    view.show(nil,profile:.original)
    view.lightingMode = .day
    guard let outfit = OutfitPreset.originalDefaults.first(where:{ $0.id == "preset-yoga" })?.outfit else {
        throw PetError("缺少白 T 瑜伽裤套装")
    }
    view.dress(outfit,items:BuiltinClothing.items)
    let end = Date().addingTimeInterval(15)
    while !view.outfitSettled && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
    guard view.outfitSettled, Set(view.garmentStatus.keys) == Set(outfit.worn.values),
          let cloth = view.modular?.parts.first(where:{ $0.piece.source == BuiltinClothing.yoga && $0.piece.layer == .bottom })
    else { throw PetError("瑜伽裤分件装配失败") }
    if args[1] == "--yoga-focus" { return try yogaFocus(view,fit:cloth.piece.fit,folder:folder) }
    let index = args.count == 5 ? Int(args[3]) ?? -1 : 0
    let jobs = args.count == 5 ? Int(args[4]) ?? 0 : 1
    guard index >= 0, index < jobs else { throw PetError("分片参数错误") }
    try yogaMotion(view,cloth:cloth,folder:folder,index:index,jobs:jobs)
    if args.count == 3 { try yogaReport(folder,jobs:1) }
}

/// Keep both the waistband and the knees in view, following the pelvis into the chair.
private func yogaFocus(_ view: PetView, fit: GarmentFit, folder: URL) throws {
    let c = view.player.character
    guard let gpu = MTLCreateSystemDefaultDevice(), let squat = PetAction(rawValue:"Air_Squat"),
          let crouch = PetAction(rawValue:"Crouch_Idle_02_Looking_Around"),
          let hips = c.bones.first(where:{ $0.name == "mixamorig:Hips" }),
          let left = c.bones.first(where:{ $0.name == "mixamorig:LeftLeg" }),
          let right = c.bones.first(where:{ $0.name == "mixamorig:RightLeg" })
    else { throw PetError("缺少 Metal、下蹲动作或腿部骨骼") }
    let renderer = SCNRenderer(device:gpu,options:nil)
    renderer.scene = view.scene
    renderer.pointOfView = view.pointOfView
    view.scene?.background.contents = NSColor(srgbRed:0.82,green:0.84,blue:0.87,alpha:1)
    func photo(_ url: URL, _ time: Double, _ size: CGSize) throws {
        let shot = renderer.snapshot(atTime:time,with:size,antialiasingMode:.multisampling4X)
        guard let image = shot.cgImage(forProposedRect:nil,context:nil,hints:nil) else { throw PetError("裤装样张渲染失败") }
        try OutfitPainter.writePNG(image,to:url)
    }
    let angles: [(String,Float)] = [("front",0),("side",.pi/2),("back",.pi),("oblique",-.pi*0.73),("other",-.pi/2)]
    var now = 3000.0
    for (name,action,phase) in [("sit",PetAction.sit,0.60),("squat",squat,0.43),("crouch",crouch,0.50)] {
        try c.prepare(action)
        now += 60
        view.player.resetToIdle(at:now)
        view.player.play(action,at:now,repeating:true)
        let enter = view.player.entryDuration
        let last = Int(((enter + c.duration(action)*phase)*30).rounded())
        let mid = Int((action == .sit ? enter*0.72 : (enter+c.duration(action)*phase)*0.62)*30)
        for frame in 0...last {
            let time = now+Double(frame)/30
            view.tick(time)
            guard frame == mid || frame == last else { continue }
            let origin = hips.simdWorldPosition
            let knees = (left.simdWorldPosition+right.simdWorldPosition)*0.5
            let center = origin + (knees-origin)*0.31
            for (angle,yaw) in angles where frame == last || angle == "side" || angle == "oblique" {
                try autoreleasepool {
                    view.setCameraYaw(yaw)
                    let camera = view.cameraNode
                    camera.camera?.orthographicScale = 0.292
                    camera.simdPosition = center + camera.simdOrientation.act(SIMD3(0,0,2))
                    let stem = name + (frame == mid ? "-mid-" : "-") + angle
                    try photo(folder.appendingPathComponent(stem+".png"),time,CGSize(width:1040,height:820))
                }
            }
        }
        print(name,"关键帧",last,"过渡帧",mid)
    }
    let env = ProcessInfo.processInfo.environment
    guard env["YOGA_ACTION"] != nil || env["YOGA_FRAME"] != nil else { return }
    guard let action = PetAction(rawValue:env["YOGA_ACTION"] ?? ""), let t = Int(env["YOGA_FRAME"] ?? ""),
          let hip = c.skinBones.firstIndex(of:hips), let matrices = c.schoolSkin?.boneInverseBindTransforms
    else { throw PetError("请同时指定有效的 YOGA_ACTION 和 YOGA_FRAME") }
    let output = env["YOGA_DIR"].map { URL(fileURLWithPath:$0,isDirectory:true) } ?? folder
    try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
    let clip = try YogaClip(view,action)
    guard clip.range.contains(t) else { throw PetError("YOGA_FRAME 超出动作范围 \(clip.range)") }
    var time = 0.0
    for frame in clip.range.lowerBound...t { time = autoreleasepool { clip.tick(view,frame) } }
    let root = c.root.simdWorldTransform, inverse = root.inverse
    let palette = zip(c.skinBones,matrices).map { inverse * $0.0.simdWorldTransform * simd_float4x4($0.1.scnMatrix4Value) }
    let points = view.yogaPositions ?? fit.positions.indices.map { yogaSkin(fit,$0,palette) }
    // Follow the pelvis even when a dance turns away from the default camera.
    let front = (root * palette[hip]).columns.2
    let yaw = atan2(front.x,front.z)
    let wide: [(String,Float)] = [("back",.pi),("oblique",-.pi*0.66),("front",0)]
    for (name,angle) in wide {
        try autoreleasepool {
            view.setCameraYaw(yaw+angle)
            let camera = view.cameraNode, rotation = camera.simdOrientation
            var lo = YMPoint(repeating:.infinity), hi = -lo
            for p in points {
                let world = root*SIMD4(p,1)
                let q = rotation.inverse.act(YMPoint(world.x,world.y,world.z))
                lo = simd_min(lo,q); hi = simd_max(hi,q)
            }
            let span = hi-lo
            camera.camera?.orthographicScale = Double(max(span.y,span.x*0.8))*0.60+0.055
            camera.simdPosition = rotation.act((lo+hi)*0.5+YMPoint(0,0,2))
            let file = "\(action.rawValue)-\(t)-\(name).png"
            try photo(output.appendingPathComponent(file),time,CGSize(width:1500,height:1200))
        }
    }
}

/// Frame zero is the first source sample. Negative frames blend in, and the last ten blend out.
private struct YogaClip {
    let now, start, duration: Double
    let end: Int
    let range: ClosedRange<Int>
    init(_ view: PetView, _ action: PetAction) throws {
        let c = view.player.character
        guard let index = PetAction.allCases.firstIndex(of:action) else { throw PetError("找不到动作 \(action.rawValue)") }
        now = 3000 + Double(index)*120
        try c.prepare(action)
        view.player.resetToIdle(at:now)
        view.player.play(action,at:now,repeating:true)
        guard view.player.action == action else { throw PetError("动作未播放 \(action.rawValue)") }
        duration = c.duration(action)
        let enter = view.player.entryDuration
        start = now+enter
        end = Int(ceil(duration*30))
        range = -Int(ceil(enter*30))...(end+10)
    }
    @discardableResult func tick(_ view: PetView, _ t: Int) -> Double {
        if t == end+1 { view.player.returnToIdle(at:start+duration-1e-6) }
        let elapsed = t > end ? duration+Double(t-end)/30 : min(Double(t)/30,duration-1e-6)
        let time = max(now,start+elapsed)
        view.tick(time)
        return time
    }
}

private typealias YMPoint = SIMD3<Float>
private typealias YMTriangle = SIMD3<Int>

private struct YogaPeak: Codable {
    var value: Float = 0
    var frame = 0, vertex = -1
    mutating func note(_ v: Float, _ t: Int, _ i: Int) {
        if v > value { value = v; frame = t; vertex = i }
    }
}

private struct YogaResult: Codable {
    let action: String
    let dense: Bool? // Reports saved before dense checks were sampled.
    var frames = 0, corrected = 0, crossings = 0
    var rawCrossings = 0, rawTotal = 0, hitTotal = 0
    var seatFrames = 0, seatCrossings = 0
    var stretch = YogaPeak(), shrink = YogaPeak(), collapse = YogaPeak(), folds = YogaPeak()
    var split = YogaPeak(), gap = YogaPeak(), exposed = YogaPeak(), hits = YogaPeak()
    var rawHits = YogaPeak(), seatDepth = YogaPeak(), seatHits = YogaPeak()
    static let metrics: [(String,KeyPath<YogaResult,YogaPeak>)] = [
        ("stretchRatio",\.stretch), ("edgeLoss",\.shrink), ("areaLoss",\.collapse),
        ("foldedFaces",\.folds), ("seamMM",\.split), ("waistGapMM",\.gap),
        ("waistSkinMM",\.exposed), ("legCrossings",\.hits), ("rawLegCrossings",\.rawHits),
        ("seatPenetrationMM",\.seatDepth), ("seatVertices",\.seatHits)
    ]
}

/// Only count the flat part of the seat, excluding the bevels, rails and space below the board.
private struct YogaSeat {
    let top: Float, bottom: Float
    let lo, hi: SIMD2<Float>
    init(_ c: Character, prop: simd_float4x4) throws {
        guard let level = c.seatHeight,
              let chair = c.root.childNode(withName:"chair",recursively:false)?.geometry,
              let source = chair.sources(for:.vertex).first
        else { throw PetError("无法定位侧坐椅面") }
        let vertices = MeshReader.vectors(source).map { prop * SIMD4($0.x,$0.y,$0.z,1) }
        let ids = chair.elements.flatMap(MeshReader.indices).map(Int.init)
        var low = SIMD2<Float>(repeating:.infinity), high = -low, base = -Float.infinity
        for k in stride(from:0,to:ids.count,by:3) {
            let a = vertices[ids[k]], b = vertices[ids[k+1]], d = vertices[ids[k+2]]
            let u = b-a, v = d-a
            guard abs(u.y)+abs(v.y) < 0.00005, abs(u.x*v.z-v.x*u.z) > 0.01 else { continue }
            if abs(a.y-level) < 0.00005 {
                // The actual rectangular top consists of two large triangles.
                for v in [a,b,d] {
                    let p = SIMD2(v.x,v.z)
                    low = simd_min(low,p); high = simd_max(high,p)
                }
            } else if a.y < level { base = max(base,a.y) }
        }
        guard base.isFinite, (high-low).min() > 0 else { throw PetError("找不到 Seat_Prop 坐板的上下表面") }
        top = level; bottom = base; lo = low; hi = high
    }
    func measure(_ q: [YMPoint], _ ids: [Int], _ t: Int, _ result: inout YogaResult) {
        var hits = 0, vertex = -1
        for i in ids {
            let p = q[i]
            guard p.y < top-0.000001, p.y > bottom,
                  p.x >= lo.x, p.x <= hi.x, p.z >= lo.y, p.z <= hi.y else { continue }
            hits += 1
            vertex = i
            result.seatDepth.note((top-p.y)*1000,t,i)
        }
        result.seatFrames += 1
        if hits > 0 { result.seatCrossings += 1 }
        result.seatHits.note(Float(hits),t,vertex)
    }
}

private func yogaSkin(_ fit: GarmentFit, _ i: Int, _ palette: [simd_float4x4]) -> YMPoint {
    let p = SIMD4(fit.positions[i],1)
    var q = SIMD4<Float>.zero
    for k in 0..<4 where fit.weights[i][k] > 0 {
        q += (palette[Int(fit.joints[i][k])] * p) * fit.weights[i][k]
    }
    return YMPoint(q.x,q.y,q.z)
}

// Partition in the rest pose, but compute bounds from the current visible mesh every frame.
private struct YogaPatch {
    let faces: [YMTriangle]
    let ids: [Int]
    init(_ faces: [YMTriangle]) {
        self.faces = faces
        ids = Array(Set(faces.flatMap { [$0.x,$0.y,$0.z] }))
    }
    func bounds(_ q: [YMPoint]) -> (YMPoint,YMPoint) {
        var low = q[ids[0]], high = low
        for i in ids { low = simd_min(low,q[i]); high = simd_max(high,q[i]) }
        return (low,high)
    }
    // Open segments and triangles avoid counting contact at an endpoint or along an edge.
    func intersects(_ a: YMPoint, _ b: YMPoint, _ q: [YMPoint]) -> Bool {
        let d = b-a
        for f in faces {
            let x = q[f.x], e = q[f.y]-x, g = q[f.z]-x
            let h = simd_cross(d,g), det = simd_dot(e,h)
            if abs(det) < 1e-12 { continue }
            let s = a-x, u = simd_dot(s,h)/det
            if u <= 0 || u >= 1 { continue }
            let k = simd_cross(s,e), v = simd_dot(d,k)/det
            if v <= 0 || u+v >= 1 { continue }
            let t = simd_dot(g,k)/det
            if t > 0 && t < 1 { return true }
        }
        return false
    }
}

private struct YogaProbes {
    struct Face {
        let v: YMTriangle, inverseLengths: YMPoint, normal: YMPoint, inverseArea: Float, joint: Int
    }
    struct Waist {
        let rim: Int, outer: Int, low: Int, skin: Int, direction: SIMD4<Float>
    }
    let hips: Int, body: GarmentFit
    var waist = [Waist](), faces = [Face](), seams = [(Int,Int)]()
    let leftEdges, rightFaces, rightEdges, leftFaces: [YogaPatch]
    let welded, legIDs: [Int]

    init(_ fit: GarmentFit, body: GarmentFit, hips: Int, dense: Bool) throws {
        self.body = body
        self.hips = hips
        let p = fit.positions
        var first = [YMPoint:Int]()
        for i in p.indices {
            if let j = first[p[i]] { seams.append((i,j)) } else { first[p[i]] = i }
        }
        var edges = [YMTriangle:[YMTriangle]](), other = [YMTriangle:[YMTriangle]]()
        var reverseEdges = [YMTriangle:[YMTriangle]](), reverseFaces = [YMTriangle:[YMTriangle]]()
        var seen = Set<SIMD2<Int>>()
        let triangles = fit.parts.flatMap(\.triangles)
        for j in stride(from:0,to:triangles.count,by:3) {
            let f = YMTriangle(Int(triangles[j]),Int(triangles[j+1]),Int(triangles[j+2]))
            let a = p[f.x], b = p[f.y], c = p[f.z]
            let center = (a+b+c)/3
            if center.y > 0.14 && center.y < 0.565 {
                let cell = YMTriangle((center/0.032).rounded(.down))
                if dense {
                    // UV islands duplicate vertices. Map each end to the original compact
                    // buffer index of its first occurrence, then ignore winding.
                    let tri = YMTriangle(first[a]!,first[b]!,first[c]!)
                    if center.x < 0 { other[cell,default:[]].append(tri) }
                    else { reverseFaces[cell,default:[]].append(tri) }
                    for k in 0..<3 {
                        let u = tri[k], v = tri[(k+1)%3]
                        let pair = SIMD2(min(u,v),max(u,v))
                        guard u != v, seen.insert(pair).inserted else { continue }
                        let edge = YMTriangle(pair.x,pair.y,pair.y)
                        if center.x < 0 { reverseEdges[cell,default:[]].append(edge) }
                        else { edges[cell,default:[]].append(edge) }
                    }
                } else if center.x < 0 {
                    other[cell,default:[]].append(f)
                } else if j/3 % 7 == 0 && simd_distance_squared(a,b) > 0.000009 {
                    edges[cell,default:[]].append(YMTriangle(f.x,f.y,f.y))
                }
            }
            guard dense || j/3 % 5 == 0 else { continue }
            let n = simd_cross(b-a,c-a), area = simd_length(n)
            let lengths = YMPoint(simd_distance(a,b),simd_distance(b,c),simd_distance(c,a))
            guard area > 0.000001, lengths.min() > 0.001 else { continue }
            let w = fit.weights[f.x]
            let k = (0..<4).max { w[$0] < w[$1] }!
            faces.append(Face(v:f,inverseLengths:1/lengths,normal:n/area,inverseArea:1/area,joint:Int(fit.joints[f.x][k])))
        }
        leftEdges = edges.values.map(YogaPatch.init)
        rightFaces = other.values.map(YogaPatch.init)
        rightEdges = reverseEdges.values.map(YogaPatch.init)
        leftFaces = reverseFaces.values.map(YogaPatch.init)
        welded = first.values.sorted()
        legIDs = Set((leftEdges+rightFaces+rightEdges+leftFaces).flatMap(\.ids)).sorted()
        guard let mid = body.parts.first(where:{ $0.material.name == "midriff" }),
              !faces.isEmpty, !leftEdges.isEmpty, !rightFaces.isEmpty,
              !dense || (!rightEdges.isEmpty && !leftFaces.isEmpty) else { throw PetError("缺少裤装测量网格") }
        let skin = Set(mid.triangles.map(Int.init)).sorted()
        let low = skin.filter { body.positions[$0].y < 0.732 }
        let outer = p.indices.filter { (0.735...0.741).contains(p[$0].y) }
        let rim = p.indices.filter { p[$0].y > 0.741 }
        guard !low.isEmpty, !outer.isEmpty, !rim.isEmpty else { throw PetError("缺少腰部采样点") }
        for k in 0..<40 {
            let angle = Float(k)*Float.pi/20
            let direction = YMPoint(sin(angle),0,cos(angle))
            let i = outer.max { simd_dot(p[$0],direction) < simd_dot(p[$1],direction) }!
            let target = p[i]
            func closest(_ ids: [Int], _ points: [YMPoint], _ y: Float) -> Int {
                let t = YMPoint(target.x,y,target.z)
                return ids.min { simd_distance_squared(points[$0],t) < simd_distance_squared(points[$1],t) }!
            }
            waist.append(Waist(rim:closest(rim,p,0.754),outer:i,low:closest(low,body.positions,0.731),
                               skin:closest(skin,body.positions,target.y),direction:SIMD4(direction,0)))
        }
    }

    func measure(_ q: [YMPoint], _ palette: [simd_float4x4], _ t: Int, _ result: inout YogaResult,
                 original: [YMPoint]?) {
        var flips = 0, flip = -1
        for f in faces {
            let v = f.v, a = q[v.x], b = q[v.y], c = q[v.z]
            let ratios = YMPoint(simd_distance(a,b),simd_distance(b,c),simd_distance(c,a))*f.inverseLengths
            result.stretch.note(ratios.max(),t,v.x)
            result.shrink.note(1-ratios.min(),t,v.x)
            let normal = simd_cross(b-a,c-a), area = simd_length(normal)
            result.collapse.note(1-area*f.inverseArea,t,v.x)
            let ref = palette[f.joint] * SIMD4(f.normal,0)
            if simd_dot(normal,YMPoint(ref.x,ref.y,ref.z)) < -0.2*area { flips += 1; flip = v.x }
        }
        result.folds.note(Float(flips),t,flip)
        for (a,b) in seams { result.split.note(simd_distance(q[a],q[b])*1000,t,a) }
        let h = palette[hips], y = h.columns.1
        let up = simd_normalize(YMPoint(y.x,y.y,y.z))
        for w in waist {
            let dir = h*w.direction
            let out = simd_normalize(YMPoint(dir.x,dir.y,dir.z))
            let skin = yogaSkin(body,w.skin,palette), low = yogaSkin(body,w.low,palette)
            result.exposed.note(1000*simd_dot(skin-q[w.outer],out),t,w.outer)
            result.gap.note(1000*simd_dot(low-q[w.rim],up),t,w.rim)
        }
        let current = intersections(q)
        let raw = original.map(intersections) ?? current
        result.hits.note(Float(current.count),t,current.vertex)
        result.rawHits.note(Float(raw.count),t,raw.vertex)
        result.hitTotal += current.count
        result.rawTotal += raw.count
        if current.count > 0 { result.crossings += 1 }
        if raw.count > 0 { result.rawCrossings += 1 }
        result.frames += 1
    }
    private func intersections(_ q: [YMPoint]) -> (count:Int,vertex:Int) {
        let forward = crossings(q,edges:leftEdges,targets:rightFaces)
        guard !rightEdges.isEmpty else { return forward }
        let reverse = crossings(q,edges:rightEdges,targets:leftFaces)
        return (forward.count+reverse.count,max(forward.vertex,reverse.vertex))
    }
    private func crossings(_ q: [YMPoint], edges: [YogaPatch], targets: [YogaPatch]) -> (count:Int,vertex:Int) {
        let boxes = targets.map { $0.bounds(q) }
        var hits = 0, vertex = -1
        for block in edges {
            let (lo,hi) = block.bounds(q)
            let candidates = targets.indices.filter { i in
                simd_max(lo-boxes[i].1,boxes[i].0-hi).max() <= 0
            }
            if candidates.isEmpty { continue }
            for e in block.faces {
                let a = q[e.x], b = q[e.y]
                let low = simd_min(a,b), high = simd_max(a,b)
                for i in candidates where simd_max(low-boxes[i].1,boxes[i].0-high).max() <= 0 {
                    if targets[i].intersects(a,b,q) {
                        hits += 1; vertex = max(vertex,e.x)
                        break
                    }
                }
            }
        }
        return (hits,vertex)
    }
}

private func yogaActions() throws -> [PetAction] {
    guard let list = ProcessInfo.processInfo.environment["YOGA_ACTIONS"], !list.isEmpty else {
        return Array(PetAction.allCases)
    }
    let names = Set(list.split(separator:",").map(String.init))
    let actions = PetAction.allCases.filter { names.contains($0.rawValue) }
    guard !actions.isEmpty, actions.count == names.count else { throw PetError("YOGA_ACTIONS 动作名有误") }
    return actions
}

private func yogaMotion(_ view: PetView, cloth: ModularWardrobe.Part, folder: URL, index: Int, jobs: Int) throws {
    let c = view.player.character, fit = cloth.piece.fit
    let bones = c.skinBones
    guard let matrices = c.schoolSkin?.boneInverseBindTransforms, bones.count == matrices.count,
          let hips = bones.firstIndex(where:{ $0.name == "mixamorig:Hips" }),
          let part = view.modular?.parts.first(where:{ $0.piece.source == BuiltinClothing.tee && $0.piece.layer == .body })
    else { throw PetError("缺少原始蒙皮或腰部网格") }
    let inv = matrices.map { simd_float4x4($0.scnMatrix4Value) }
    let dense = ProcessInfo.processInfo.environment["YOGA_DENSE"] == "1"
    let probes = try YogaProbes(fit,body:part.piece.fit,hips:hips,dense:dense)
    let raw = ProcessInfo.processInfo.environment["YOGA_RAW"] == "1"
    var rows = [YogaResult](), original = fit.positions
    for (i,action) in try yogaActions().enumerated() where i % jobs == index {
        let clip = try YogaClip(view,action)
        var result = YogaResult(action:action.rawValue,dense:dense)
        for t in clip.range {
            try autoreleasepool {
                clip.tick(view,t)
                let root = c.root.simdWorldTransform.inverse
                let palette = bones.indices.map { root * bones[$0].simdWorldTransform * inv[$0] }
                guard cloth.node.isHidden == (view.yogaPositions != nil) else {
                    throw PetError("裤装原节点与修形节点显示冲突 \(action.rawValue) 帧 \(t)")
                }
                let visible = raw ? nil : view.yogaPositions
                let q: [YMPoint]
                if let visible {
                    q = visible
                    result.corrected += 1
                    for j in probes.legIDs { original[j] = yogaSkin(fit,j,palette) }
                } else {
                    q = fit.positions.indices.map { yogaSkin(fit,$0,palette) }
                }
                guard q.count == fit.positions.count, q.allSatisfy({simd_length_squared($0).isFinite})
                else { throw PetError("瑜伽裤网格异常 \(action.rawValue) 帧 \(t)") }
                probes.measure(q,palette,t,&result,original:visible == nil ? nil : original)
                if action == .sit, (0...clip.end).contains(t), !c.chairHidden,
                   let seat = view.player.seatIndex, bones[seat].name == "Seat_Prop",
                   view.player.pose[seat].scale.x >= 0.999 {
                    let board = try YogaSeat(c,prop:palette[seat])
                    board.measure(q,probes.welded,t,&result)
                }
            }
        }
        if action == .sit && result.seatFrames == 0 { throw PetError("未检测到 SideSit 坐稳帧") }
        rows.append(result)
        if rows.count % 10 == 0 { print("分片",index,"已测",rows.count,action.rawValue) }
    }
    try JSONEncoder().encode(rows).write(to:folder.appendingPathComponent("yoga-\(index).json"),options:.atomic)
}

private func yogaReport(_ folder: URL, jobs: Int) throws {
    var rows = [YogaResult]()
    for index in 0..<jobs {
        let data = try Data(contentsOf:folder.appendingPathComponent("yoga-\(index).json"))
        rows += try JSONDecoder().decode([YogaResult].self,from:data)
    }
    rows.sort { $0.action < $1.action }
    let expected = try yogaActions().map(\.rawValue).sorted()
    guard rows.map(\.action) == expected, rows.allSatisfy({$0.frames > 0}) else { throw PetError("分片动作不完整或重复") }
    let dense = rows.first?.dense ?? false
    guard rows.allSatisfy({ ($0.dense ?? false) == dense }) else { throw PetError("不能合并抽测与密测的结果") }
    print(dense ? "密测 · 两腿双向去重全边对面、全部有效三角形" : "抽测 · 两腿单向抽边对面、每 5 个三角形抽 1 个")
    var summary = "action,frames,correctedFrames,crossingFrames"
    summary += ",rawCrossingFrames,rawCrossingEdges,crossingEdges,seatFrames,seatCrossingFrames"
    for (name,_) in YogaResult.metrics { summary += ",\(name),\(name)Frame,\(name)Vertex" }
    for r in rows {
        summary += "\n\(r.action),\(r.frames),\(r.corrected),\(r.crossings)"
        summary += ",\(r.rawCrossings),\(r.rawTotal),\(r.hitTotal),\(r.seatFrames),\(r.seatCrossings)"
        for (_,key) in YogaResult.metrics {
            let p = r[keyPath:key]
            summary += ",\(p.value),\(p.frame),\(p.vertex)"
        }
    }
    var worst = "metric,action,value,frame,vertex"
    print(rows.count,"动作",rows.reduce(0){ $0+$1.frames },"帧，修形",rows.reduce(0){ $0+$1.corrected },"帧")
    print("两腿相交，原始蒙皮",rows.reduce(0){ $0+$1.rawCrossings },"帧",rows.reduce(0){ $0+$1.rawTotal },
          "条边，当前测量",rows.reduce(0){ $0+$1.crossings },"帧",rows.reduce(0){ $0+$1.hitTotal },"条边")
    if let sit = rows.first(where:{ $0.action == PetAction.sit.rawValue }) {
        print("SideSit 坐稳",sit.seatFrames,"帧，椅面穿入",sit.seatCrossings,"帧，最深",sit.seatDepth.value,
              "mm，单帧最多",Int(sit.seatHits.value),"个顶点")
    }
    for (name,key) in YogaResult.metrics {
        let ranked = rows.sorted { $0[keyPath:key].value > $1[keyPath:key].value }
        for (i,row) in ranked.prefix(10).enumerated() {
            let p = row[keyPath:key]
            if i == 0 && p.vertex >= 0 { print(name,p.value,row.action,"帧",p.frame,"顶点",p.vertex) }
            if p.vertex >= 0 { worst += "\n\(name),\(row.action),\(p.value),\(p.frame),\(p.vertex)" }
        }
    }
    try (summary+"\n").write(to:folder.appendingPathComponent("summary.csv"),atomically:true,encoding:.utf8)
    try (worst+"\n").write(to:folder.appendingPathComponent("worst.csv"),atomically:true,encoding:.utf8)
    // Keep diagnostics on disk even if a motion regresses.
    guard ProcessInfo.processInfo.environment["YOGA_RAW"] != "1" else { return }
    let priority: Set<String> = [PetAction.sit.rawValue,"Air_Squat","Crouch_Idle_02_Looking_Around"]
    for r in rows {
        if priority.contains(r.action) {
            try check(r.corrected > 0 && r.crossings == 0 && r.seatCrossings == 0,
                      "重点动作未启用修形、裤腿相交或穿入椅面 " + r.action)
        }
        try check(r.split.value < 0.01 && r.gap.value < 0.1 && r.exposed.value < 0.1,
                  "裤片接缝或腰头脱离 " + r.action)
    }
}
