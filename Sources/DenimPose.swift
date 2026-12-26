import SceneKit
import simd

/// Correct the two built-in trouser cuts in posed space. A single weight at the
/// pelvis cannot describe two legs folding independently. Keep the original
/// welded borders and materials.
final class DenimPose {
    typealias Point = SIMD3<Float>
    private struct Leg {
        var hip, knee, ankle: Point
        var bend, lift: Float
        var rows: [[Int]]
    }
    let draw = SCNNode()
    private let original: SCNNode
    private let character: Character
    private let fit: GarmentFit
    private let uv: SCNGeometrySource
    private let geometry: SCNGeometry
    private let palette: [Int]
    private let inverse: [simd_float4x4]
    private let seated: [Point]
    private let seatedNormals: [Point]
    private let triangles: [UInt32]
    private let weld: [Int]
    private struct StripPoint {
        let vertex, side: Int
        let amount: Float
        let neighbors: [Int]
    }
    private var hipPanel: [StripPoint] = []
    private struct Rail {
        let vertex, before, after: Int
        let weight, lower, slide: Float
    }
    private var rearRails = [Rail]()
    private let formDepth = BodyMaster.bundled?.hipDepth ?? 0
    private var folds: [StripPoint] = []
    private var inseam: [StripPoint] = []
    private var edges: [StripPoint] = []
    private var junction: [StripPoint] = []
    private var crotchJoin: [StripPoint] = []
    private var riseFollow = [(vertex: Int, weight: Float)]()
    private var gluteWeights: [(vertex: Int, weight: Float, side: Float)] = []
    private var gluteOffset = Point.zero, gluteVelocity = Point.zero
    private var lastPelvisPos: Point?, lastPelvisRight: Point?, lastPelvisFwd: Point?, lastPelvisVel = Point.zero
    private var lastBounceTime: Double?
    private var waistAnchors = [(Int,Float)]()
    private static let seamTracks: [String:[Float]] = {
        let file = BuiltinClothing.folder.appendingPathComponent("jeans-folds.bin")
        guard let data=try? Data(contentsOf:file),
              let tracks=try? PropertyListDecoder().decode([String:[Double]].self,from:data) else { return [:] }
        return tracks.mapValues { $0.map(Float.init) }
    }()
    // Blender shape-key deltas in the pelvis frame. W is the left share,
    // so both sides always move a shared centre vertex to the same point.
    private var support = [(Int,SIMD4<Float>)]()
    private var squatKey = [(vertex:Int, lift:Float, depth:Float)]()
    private var thighKey = [(vertex:Int, lift:Float)]()
    private var pocketUV = [(vertex:Int, shift:SIMD2<Float>)]()
    private var seamCopies = [Int]()
    private var coordinates: [SIMD2<Float>]
    private var ankles = [[Int](),[Int]()]
    // The solver still works in the authored chart. Output two disjoint,
    // compact meshes so the contact solver can keep the bare ankle inside the cuff.
    private let clothIDs: [Int]?
    private let anklePart: ModularWardrobe.Part?
    private let ankleDraw = SCNNode()
    private var legs: [Leg] = []
    private var gathers: [(row:Int, column:Int, depth:Float)] = []
    private var positions, normals, sums: [Point]
    private var previous = [simd_float4x4]()
    private var lastSeat: Float = -1
    private(set) var hemLift: Float = 0
    private struct HemPoint {
        let base, bent, seated: Point
        let joints: SIMD4<UInt16>
        let weights: SIMD4<Float>
    }
    private var teeHem: [HemPoint] = []
    private var upperJeans: [Int] = []
    private let spine: Int?
    private let heights: [Int]
    private let chains: [[Int]]
    private let hips: Int

    init?(_ node:SCNNode, fit:GarmentFit, character:Character, tee:GarmentFit? = nil,
          cloth:[Int]? = nil, ankle:ModularWardrobe.Part? = nil) {
        clothIDs = cloth
        anklePart = ankle
        guard let mesh=node.geometry,let tex=mesh.sources(for:.texcoord).first,
              let panel=fit.parts.first(where:{$0.material.name=="denim" || $0.material.name=="fleece"}),
              let pose=node.morpher?.targets.first?.sources(for:.vertex).first,
              let shading=node.morpher?.targets.first?.sources(for:.normal).first,
              let hips=character.skinBones.firstIndex(where:{$0.name=="mixamorig:Hips"}) else { return nil }
        self.hips=hips
        self.original=node
        self.character=character
        self.fit=fit
        uv=tex
        coordinates=fit.uvs
        geometry=mesh
        triangles=panel.triangles
        inverse=(character.bodySkin?.boneInverseBindTransforms ?? []).map { simd_float4x4($0.scnMatrix4Value) }
        let full = cloth == nil ? nil : BuiltinClothing.trouserTargets(
            joggers:panel.material.name == "fleece",total:fit.positions.count)
        seated=MeshReader.vectors(full?[0] ?? pose).map{Point($0.x,$0.y,$0.z)}
        seatedNormals=MeshReader.vectors(full?[1] ?? shading).map{Point($0.x,$0.y,$0.z)}
        let bones=character.skinBones
        spine=bones.firstIndex(where:{$0.name=="mixamorig:Spine"})
        chains=["Left","Right"].map { side in
            ["UpLeg","Leg","Foot"].compactMap { part in bones.firstIndex(where:{$0.name=="mixamorig:"+side+part}) }
        }
        guard inverse.count==bones.count, seated.count==fit.positions.count,
              seatedNormals.count==fit.normals.count, chains.allSatisfy({$0.count==3}) else { return nil }
        var used=Set<Int>()
        for j in fit.joints { for i in 0..<4 {used.insert(Int(j[i]))} }
        if let tee, let jersey = tee.parts.first(where: { $0.material.name == "ivory" }) {
            if let spine { used.insert(spine) }
            // Only the outer fabric forms the envelope. The tee also has
            // a waist insert, which must never constrain the waistband.
            let torsoBones = Set(bones.indices.filter { i in
                let n = bones[i].name ?? ""
                return n == "mixamorig:Hips" || n == "mixamorig:Spine" || n == "mixamorig:Spine1"
            })
            var seenHem = Set<SIMD3<Int32>>()
            let surface = Set(jersey.triangles)
            for i in tee.positions.indices {
                if !surface.contains(UInt32(i)) { continue }
                let p = tee.positions[i]
                guard p.y > 0.670, p.y < 0.770, abs(p.x) < 0.125 else { continue }
                let j = tee.joints[i], w = tee.weights[i]
                var isTorso = true
                for k in 0..<4 where w[k] > 0.01 {
                    if !torsoBones.contains(Int(j[k])) { isTorso = false; break }
                }
                guard isTorso else { continue }
                let qkey = SIMD3<Int32>((p * 500).rounded(.toNearestOrAwayFromZero)) // 2mm dedup grid
                guard seenHem.insert(qkey).inserted else { continue }
                for k in 0..<4 where w[k] > 0 { used.insert(Int(j[k])) }
                let deltas = BuiltinClothing.loungeDeltas(p)
                teeHem.append(HemPoint(base: p, bent: deltas.bent, seated: deltas.seated, joints: j, weights: w))
            }
        }
        guard used.allSatisfy({bones.indices.contains($0)}) else {return nil}
        palette=used.sorted()
        positions=fit.positions
        normals=fit.normals
        sums=Array(repeating:.zero,count:positions.count)
        var welded=Array(positions.indices)
        var seen=[SIMD3<Int32>:Int]()
        var grid=[[Int:[Int]](),[Int:[Int]]()]
        // Tools/tailor.py encodes two half-width charts. Each leg has
        // 64 columns, ending in one half-ring above the 615 mm join.
        guard triangles.count%3==0 else {return nil}
        for id in panel.triangles {
            guard Int(id)<positions.count else {return nil}
            let i=Int(id), p=fit.positions[i], st=fit.uvs[i]
            let key=SIMD3<Int32>((p*1e6).rounded(.toNearestOrAwayFromZero))
            welded[i]=seen[key,default:i]
            seen[key]=welded[i]
            let side=st.x>=0.5 ? 0:1
            let r=Int((750-635*st.y).rounded())
            let j=Int(((st.x*1024-(side==0 ? 512:0)-0.5)*64/511).rounded())
            if r<=722 && j>=0 && j<64 {grid[side][r,default:Array(repeating:-1,count:64)][j]=i}
        }
        weld=welded
        if !teeHem.isEmpty {
            let cloth = Set(triangles)
            upperJeans = welded.indices.filter { i in
                welded[i] == i && fit.positions[i].y >= 0.635 && cloth.contains(UInt32(i))
            }
        }
        seamCopies = welded.indices.filter { i in
            let h=750-635*fit.uvs[i].y
            return welded[i] != i && h>475 && h<615
        }
        heights=grid[0].keys.sorted()
        let pattern = panel.material.name == "fleece" ? "joggers" : "jeans"
        let riseFile = BuiltinClothing.folder.appendingPathComponent(pattern + "-rise.bin")
        if let data = try? Data(contentsOf:riseFile), data.count == positions.count {
            for (i, weight) in data.enumerated() where weight > 0 && welded[i] == i {
                riseFollow.append((i, Float(weight)/255))
            }
        }
        let file=BuiltinClothing.folder.appendingPathComponent(pattern + "-pelvis.bin")
        if let data=try? Data(contentsOf:file), data.count==positions.count*16 {
            data.withUnsafeBytes { bytes in
                for (i,delta) in bytes.bindMemory(to:SIMD4<Float>.self).enumerated()
                    where welded[i]==i && simd_length_squared(delta.xyz)>0 {
                    support.append((i,delta))
                }
            }
        }
        guard [394,520,615,722].allSatisfy(heights.contains) else {return nil}
        for panel in grid {
            let rows=heights.compactMap {panel[$0]}
            guard rows.count==heights.count, heights.first==115,heights.last==722 else{return nil}
            for i in rows.indices where rows[i].prefix(heights[i]>615 ? 33:64).contains(-1) {return nil}
            legs.append(Leg(hip:.zero,knee:.zero,ankle:.zero,bend:0,lift:0,rows:rows))
        }
        // Longitudinal rails over the back and out onto the thigh. Build in
        // welded space so the two charts share one correction at the seam.
        var covered = Set<Int>()
        for leg in legs {
            for k in heights.indices where heights[k] >= 538 && heights[k] <= 712 {
                let h = Float(heights[k])
                let fade = ease(530,612,h)*(1-ease(668,717,h))
                for col in 12...32 {
                    let id = weld[leg.rows[k][col]]
                    guard covered.insert(id).inserted else { continue }
                    let weight = fade*ease(11,22,Float(col))
                    let lower = ease(551,623,h)*(1-ease(633,684,h))
                    rearRails.append(Rail(vertex:id,before:weld[leg.rows[k-1][col]],after:weld[leg.rows[k+1][col]],
                                          weight:weight,lower:lower,
                                          slide:0.32*ease(545,612,h)*(1-ease(631,683,h))))
                }
            }
        }
        // Short diagonal creases where the two halves of the seam meet.
        // Only the side panels bunch up. Leave the front of the knee taut.
        for (k,h) in heights.enumerated() where h>325 && h<460 {
            for j in 0..<64 {
                let distance = abs(Float(j%32)-16)
                let band = ease(0,9,10-distance)
                let across = cos(Float(j)*Float.pi/32)
                let y=Float(h-394)
                let lower=(y+23+17*across)/10
                let upper=(y-20-13*across)/10
                let depth = band*(0.0015*exp(-y*y/530)-0.0021*exp(-lower*lower)-0.0018*exp(-upper*upper))
                if abs(depth)>0.00005 { gathers.append((k,j,depth)) }
            }
        }
        // Tools/bake_squat.py stores the Blender correction in pelvis axes
        // followed by a UV offset and wide-stance thigh lift. Move a sewn
        // vertex once, keeping both sides of a UV split independent.
        let keyFile = BuiltinClothing.folder.appendingPathComponent(pattern+"-squat.bin")
        if let data = try? Data(contentsOf:keyFile), data.count == positions.count*20 {
            data.withUnsafeBytes { bytes in
                let f = bytes.bindMemory(to:Float.self)
                for i in positions.indices {
                    let k = i*5
                    if welded[i] == i {
                        if f[k] != 0 || f[k+1] != 0 { squatKey.append((i,f[k],f[k+1])) }
                        if f[k+4] != 0 { thighKey.append((i,f[k+4])) }
                    }
                    if f[k+2] != 0 || f[k+3] != 0 {
                        pocketUV.append((i,SIMD2(f[k+2],f[k+3])))
                    }
                }
            }
        }
        // Share one neighbourhood across the front, back and inseam UV splits.
        var neighbors = [Int:Set<Int>]()
        for i in stride(from:0,to:triangles.count,by:3) {
            let face = triangles[i..<i+3].map { welded[Int($0)] }
            for a in face {
                let h = 750-635*fit.uvs[a].y
                guard (h>448 && h<726) || (h>342 && h<448) else {continue}
                for b in face where a != b {neighbors[a,default:[]].insert(b)}
            }
        }
        for i in neighbors.keys.sorted() {
            let uv = fit.uvs[i], h = 750-635*uv.y
            let amount = 0.68*ease(475,545,h)*ease(0,43,722-h)
            let adjacent=neighbors[i]!.sorted()
            let side=uv.x>=0.5 ? 0:1
            let anchor=ease(450,584,h)*(1-ease(641,716,h))
            if anchor>0 { waistAnchors.append((i,anchor)) }
            if h>=448 && h<=475 {continue}
            if h<450 {
                let weight=0.72*ease(342,381,h)*ease(0,40,448-h)
                folds.append(StripPoint(vertex:i,side:side,amount:weight,neighbors:adjacent))
                continue
            }
            hipPanel.append(StripPoint(vertex:i,side:side,amount:amount,neighbors:adjacent))
            // Shade across the turn of the back inseam and under the fly.
            let column=(uv.x*1024-(side==0 ? 512:0)-0.5)*64/511
            let inner=1-0.92*ease(3,15,column)*(1-ease(16,29,column))
            let bias=0.82*ease(495,559,h)*(1-ease(652,720,h))*inner
            if bias>0 {
                junction.append(StripPoint(vertex:i,side:side,amount:bias*Float(adjacent.count)/8,neighbors:adjacent))
            }
            let back=ease(0,12,16-abs(column-32))*ease(530,580,h)*ease(0,42,650-h)
            let fly=ease(0,10,16-min(column,64-column))*ease(522,579,h)*ease(0,16,722-h)
            let bridge=ease(0,10,21-min(column,64-column))*ease(530,580,h)*ease(0,41,690-h)
            if bridge>0 {inseam.append(StripPoint(vertex:i,side:side,amount:bridge*0.76,neighbors:adjacent))}
            let soft=0.73*max(back,fly)
            if soft>0 {edges.append(StripPoint(vertex:i,side:side,amount:soft,neighbors:adjacent))}
            // Targeted crotch/inseam join band (h=575..645) to distribute high-angle
            // split/kick/squat stretch smoothly across several rows instead of one 5mm step.
            let crotchRing = ease(572,606,h)*(1-ease(618,648,h))
            let crotchArc = max(ease(0,10,12-min(column,64-column)), ease(0,10,12-abs(column-32)))
            let crotchW = 0.78*crotchRing*crotchArc
            if crotchW>0.01 {
                crotchJoin.append(StripPoint(vertex:i,side:side,amount:crotchW,neighbors:adjacent))
            }
            // Glute/seat region for subtle damped elastic follow-through during hip shakes,
            // squats and dance bounces. Fullest over each cheek, zero at waistband and seams.
            let p = fit.positions[i]
            let rear = ease(-0.012,-0.048,p.z)
            let seatH = ease(585,622,h)*(1-ease(668,705,h))
            let cheek = ease(0.012,0.036,abs(p.x))*(1-ease(0.072,0.098,abs(p.x)))
            let gw = rear*seatH*cheek
            if gw > 0.02 {
                gluteWeights.append((i, gw, p.x >= 0 ? 1 : -1))
            }
        }
        // Keep the overlap above the cuff inside the trouser even when
        // opposing ankles get closer than a single trouser width.
        if let skin=fit.parts.first(where:{$0.material.name=="skin"}) {
            for id in Set(skin.triangles) {
                let p=fit.positions[Int(id)]
                if p.y>0.100 {ankles[p.x>0 ? 0:1].append(Int(id))}
            }
        }
        if ankle != nil {
            ankleDraw.name = "body-ankle-contact"
            draw.addChildNode(ankleDraw)
        }
        draw.name="denim-fitted"
        draw.isHidden=true
    }

    private func ease(_ lo:Float,_ hi:Float,_ t:Float)->Float {
        let s=min(1,max(0,(t-lo)/(hi-lo)))
        return s*s*(3-2*s)
    }
    private func unit(_ a:Point)->Point { a/max(1e-7,simd_length(a)) }
    private func nearest(_ p:Point,_ a:Point,_ b:Point)->Point {
        let v=b-a
        return a+v*max(0,min(1,simd_dot(p-a,v)/max(1e-9,simd_length_squared(v))))
    }
    private func quadratic(_ a:Point,_ control:Point,_ b:Point,_ t:Float)->Point {
        let s=1-t
        return a*(s*s)+control*(2*t*s)+b*(t*t)
    }

    /// Replace the compressed inside arc with continuous rails between
    /// the two tangent points. Keep the front over the patella.
    private func knee(_ leg:Leg, amount:Float) {
        let alpha=ease(0.52,1.12,leg.bend)*amount
        guard alpha>0 else {return}
        let inward=unit(unit(leg.hip-leg.knee)+unit(leg.ankle-leg.knee))
        let middle=heights.firstIndex(of:394)!
        let extent=max(54,min(194,22+46*tan(min(leg.bend,2.9)*0.5)))
        let centre=leg.knee
        for j in 0..<64 {
            let m=positions[leg.rows[middle][j]]
            let inner=ease(-0.01,0.017,simd_dot(m-centre,inward))
            // Sample continuously between rings. Snapping to a new row
            // at each bend angle makes the stitch line jump while moving.
            let radius=54+(extent-54)*inner
            let low=396-radius, high=396+radius
            let start=heights.lastIndex(where:{Float($0)<=low})!
            let end=heights.firstIndex(where:{Float($0)>=high})!
            func at(_ k:Int,_ height:Float) -> Point {
                let t=(height-Float(heights[k]))/Float(heights[k+1]-heights[k])
                let p=positions[leg.rows[k][j]]
                return p+(positions[leg.rows[k+1][j]]-p)*t
            }
            let a=at(start,low), b=at(end-1,high)
            let mid=(a+b)*0.5
            let point=m-inward*(0.023*(1-inner)*ease(0.6,2.3,leg.bend))
            // Keep realistic thick denim bunching behind deeply bent knees instead of
            // collapsing flat to 0.10x during deep squats and floor moves.
            let backCushion: Float = 0.013 + 0.0045*ease(1.65,2.55,leg.bend)
            let control=point+(point-mid)*(0.72*(1-inner))+inward*(inner*backCushion)
            for k in (start+1)..<end {
                let id=leg.rows[k][j]
                let t=(Float(heights[k])-low)/(high-low)
                positions[id] += (quadratic(a,control,b,t)-positions[id])*alpha
            }
        }
        // Redistribute the stretch along each warp, without averaging
        // across the circumference and flattening the cap of the knee.
        let span = max(1,middle-12)...min(heights.count-2,middle+12)
        for _ in 0..<8 {
            for k in span {
                let w=0.31*alpha*ease(0,5,Float(13-abs(k-middle)))
                let before=leg.rows[k-1], row=leg.rows[k], after=leg.rows[k+1]
                for j in 0..<64 {
                    let p=positions[row[j]]
                    sums[row[j]]=(positions[before[j]]+positions[after[j]]-p*2)*w
                }
            }
            for k in span {
                for id in leg.rows[k] {
                    positions[id]+=sums[id]
                    sums[id] = .zero
                }
            }
        }
        let gather=alpha*ease(1.0,2.1,leg.bend)
        if gather>0 {
            let row=leg.rows[middle]
            let lateral=unit(positions[row[16]]-positions[row[48]])
            for (k,j,d) in gathers {
                let sign:Float = j<32 ? 1:-1
                positions[leg.rows[k][j]] += lateral*(sign*d*gather)
            }
        }
    }

    /// Draping the front from mid-thigh to the belt avoids the abrupt
    /// reversal of the pocket and fly at high hip flexion.
    private func rise(_ leg:Leg, up:Point, amount:Float) {
        let alpha=ease(0.37,1.67,leg.lift)*amount
        guard alpha>0 else {return}
        let start=heights.firstIndex(of:520)!, end=heights.firstIndex(of:722)!
        let mid=heights.firstIndex(of:615)!
        for j in 0...32 {
            let front=ease(0,1,1-Float(j)/21)
            let a=positions[leg.rows[start][j]], b=positions[leg.rows[end][j]]
            let m=positions[leg.rows[mid][j]]
            var control=m+(m-(a+b)*0.5)*(0.74-0.70*front)
            let kick=ease(1.84,2.14,leg.lift)*front
            control+=((a+b)*0.5-control)*kick
            for k in (start+1)..<end {
                let id=leg.rows[k][j]
                let t=Float(heights[k]-520)/202
                let arc=quadratic(a,control,b,t)
                let mix=alpha*(0.54+0.46*front)*ease(0,0.16,t)*ease(0,0.09,1-t)
                positions[id] += (arc-positions[id])*mix
                // During high kicks the pocket can double back through
                // the belt. Reserve a narrow strip below its lower edge.
                let overlap=simd_dot(positions[id]-b,up)+0.00034*Float(722-heights[k])
                if overlap>0 {
                    positions[id]-=up*(overlap*ease(630,680,Float(heights[k]))*alpha)
                }
            }
        }
    }

    // Relax the fold between the two panels without moving the waistband.
    // Jacobi passes use the same snapshot for both legs. Reuse the normal
    // accumulator as temporary storage so playback has no per-pass buffers.
    private func relax(_ panel:[StripPoint], passes:Int, flex:SIMD2<Float>) {
        guard flex.max()>0 else {return}
        for _ in 0..<passes {
            for point in panel {
                let i=point.vertex
                var mean=Point.zero
                for j in point.neighbors {mean+=positions[j]}
                mean /= Float(point.neighbors.count)
                sums[i]=(mean-positions[i])*(point.amount*flex[point.side])
            }
            for point in panel {positions[point.vertex]+=sums[point.vertex]}
        }
        for point in panel {sums[point.vertex] = .zero}
    }

    /// Separate approaching legs along their local line of contact.
    private func separate(_ leg:Leg, from other:Leg, amount:Float) {
        for k in heights.indices where heights[k]>455 && heights[k]<615 {
            let row=leg.rows[k]
            let centre=(positions[row[0]]+positions[row[16]]+positions[row[32]]+positions[row[48]])*0.25
            let a=nearest(centre,other.knee,other.ankle)
            let b=nearest(centre,other.hip,other.knee)
            let near=simd_distance_squared(centre,a)<simd_distance_squared(centre,b) ? a:b
            let dist=simd_distance(centre,near)
            guard dist<0.124 else {continue}
            let axis=unit(centre-near)
            let strength=amount*ease(0,32,Float(615-heights[k]))*ease(455,535,Float(heights[k]))
            let radius:Float=0.041+0.009*ease(420,580,Float(heights[k]))
            let offset=max(0,radius-0.5*dist)*strength
            for id in row {
                let depth=simd_dot(positions[id]-centre,axis)
                let pressure=max(0,min(1,0.53-0.54*depth/radius))
                positions[id] += axis*(offset*pressure)
            }
        }
    }

    // Project only the facing portions into their own half of the space
    // between the leg axes. The shared seam gets zero clearance. Work from
    // a fixed skeleton for both sides, even when the legs cross in a dance.
    private func contact(_ leg:Leg, _ other:Leg, _ ankle:[Int], amount:Float) {
        func axis(_ p:Point, _ l:Leg)->Point {
            let a=nearest(p,l.hip,l.knee), b=nearest(p,l.knee,l.ankle)
            return simd_distance_squared(p,a)<simd_distance_squared(p,b) ? a:b
        }
        let fold=unit(leg.hip-leg.knee)-unit(leg.ankle-leg.knee)
        let normal=unit(fold)
        let deep=ease(1.85,2.25,leg.bend)*amount
        for i in ankle {
            // The inward side of the cuff is compressed against the thigh
            // during floor work. Keep its concealed ankle rings just inside
            // the same fold plane, leaving the heel and instep untouched.
            var p=positions[i]
            if deep>0 {
                let limit=0.110*(0.394-fit.positions[i].y)+0.004
                let distance=simd_dot(leg.knee-p,normal)
                p-=normal*(deep*max(0,limit-distance))
                positions[i]=p
            }
            let a=axis(p,leg), b=axis(p,other)
            let inward=unit(a-b)
            let gap=simd_dot(p-(a+b)*0.5,inward)
            if gap<0.004 {positions[i]+=inward*((0.004-gap)*amount)}
        }
        let join=leg.rows[heights.firstIndex(of:615)!]
        let lateral=unit(leg.hip-other.hip)
        let tangent=unit(positions[weld[join[0]]]-positions[weld[join[32]]])
        let outward=unit(lateral-tangent*simd_dot(tangent,lateral))
        for k in heights.indices where heights[k]<615 {
            let h=Float(heights[k]), row=leg.rows[k]
            let centre=(positions[row[0]]+positions[row[16]]+positions[row[32]]+positions[row[48]])*0.25
            let near=h>540 || simd_distance_squared(centre,axis(centre,other))<0.148*0.148
            let foldWeight=deep*ease(0,12,abs(h-394))
            guard near || foldWeight>0 else {continue}
            let margin=0.0019*ease(0,42,615-h)
            let merge=ease(520,565,h)
            let side:Float=h<394 ? -1:1
            for (j,id) in row.enumerated() {
                var p=positions[id]
                if foldWeight>0 {
                    let d=simd_dot(p-leg.knee,normal)*side
                    let limit=0.000110*abs(h-394)
                    if d<limit { p+=normal*((limit-d)*side*foldWeight) }
                }
                if near {
                    let a=axis(p,leg), b=axis(p,other)
                    let delta=a-b
                    let along=unit(delta)
                    let distance=simd_dot(p-(a+b)*0.5,along)
                    p+=along*(max(0,margin-distance)*amount*(1-merge))
                    if merge>0 {
                        // End on the sewn centre line, not the midpoint
                        // of the two thigh bones, which may be far apart.
                        let root=positions[weld[join[j<16 ? 0:max(32,j)]]]
                        let depth=simd_dot(p-root,outward)
                        let gap=min(0.005,0.00036*(615-h))
                        p+=outward*(max(0,gap-depth)*amount*merge)
                    }
                }
                positions[id]=p
            }
        }
    }

    // Maintain a positive run of fabric along the inside front of each
    // thigh as the two UV charts turn into a single sewn rise. Use both
    // ends of the same posed row, keeping some of the original curvature.
    private func tension(_ amount:Float) {
        for leg in legs {
            for k in heights.indices where heights[k]>=520 && heights[k]<=615 {
                let row=leg.rows[k]
                let a=positions[weld[row[48]]], b=positions[weld[row[0]]]
                let mix=0.72*ease(514,590,Float(heights[k]))*amount
                for j in 49...63 {
                    let i=weld[row[j]]
                    // The last row is shared. Apply tension there only once.
                    if heights[k]==615 && i != row[j] {continue}
                    let target=a+(b-a)*(Float(j-48)/16)
                    positions[i]+=(target-positions[i])*mix
                }
            }
        }
    }

    // The two thigh transforms can cancel the pitch of the pelvis at the
    // sewn rise. Recover depth in the pelvis frame without changing the
    // lateral clearance between panels. Leave room for a folded or raised leg.
    private func followRise(_ frame: simd_float4x4, up: Point, front: Point,
                            stride: Point, amount: Float) {
        let lateral = simd_dot(stride, unit(frame.columns.0.xyz))
        let split = simd_length(SIMD2(simd_dot(stride, up), simd_dot(stride, front)))
        // Deep flexion needs a wider stance before there is space for the
        // rise to move. A long stride also needs slack on the lifted side.
        let lift = max(legs[0].lift, legs[1].lift)
        let folded = ease(1.30, 1.76, lift)
        let open = ease(0.25+0.42*folded, 0.94+0.25*folded, lateral) * (1-ease(0.25,1.20,split))
        let relaxed = 0.16 * (1-ease(0.70,1.35,lift))
        let wide = 0.86 - 0.26*folded
        let strength = (relaxed + (wide-relaxed)*open) * amount
        guard strength > 0 else { return }
        for (i, weight) in riseFollow {
            let target = (frame * SIMD4(fit.positions[i],1)).xyz
            let delta = target - positions[i]
            let depth = simd_dot(delta,front) + gluteOffset.z
            // A little vertical support keeps the lower curve from folding
            // back on itself as the thighs rotate toward the waist.
            let support = 0.60 * simd_dot(delta,up)
            positions[i] += (front * depth + up * support) * (weight * strength)
        }
    }

    // Bending the hip makes linear skinning lose the volume under the
    // pockets. Restore it in pelvis axes independently of world orientation.
    private func restorePelvis(_ frame:simd_float4x4, amount:Float) {
        let left=ease(0.42,1.80,legs[0].lift)
        let right=ease(0.42,1.80,legs[1].lift)
        guard max(left,right)>0 else {return}
        // Bias towards shared flexion. A high kick must leave room for
        // the inside panel of the supporting leg to pass underneath.
        let coupled=min(left,right)
        let squatBoost = 1 + 0.22*ease(0.55,1.25,coupled)
        for (i,delta) in support {
            let flex=right+(left-right)*delta.w
            let weight=(0.70*coupled+0.30*flex)*squatBoost*amount
            positions[i]+=(frame*SIMD4(delta.xyz,0)).xyz*weight
        }
    }

    /// Distribute the bend across consecutive rows. The original baked
    /// volume adjustment is already included, so trim only its lower lobe.
    /// Corrections are in the pelvis frame and vanish at the waistband.
    private func roundRear(up: Point, front: Point, amount: Float) {
        guard amount > 0, formDepth > 0 else { return }
        for rail in rearRails {
            let p = fit.positions[rail.vertex]
            let lateral = ease(0.007,0.037,abs(p.x))*(1-ease(0.067,0.105,abs(p.x)))
            let lift = (0.034+0.12*lateral)*rail.lower
            let depth = 0.05*lateral*(1-rail.lower)
            positions[rail.vertex] += (up*lift + front*depth)*(formDepth*amount*rail.weight)
        }
        // Give the tightest arc an extra fraction of a row from the flat
        // run under the thigh. Endpoints and centre welds stay shared.
        for rail in rearRails {
            let tangent = positions[rail.after]-positions[rail.before]
            sums[rail.vertex] = positions[rail.vertex]+tangent*(rail.slide*rail.weight*amount)
        }
        for rail in rearRails { positions[rail.vertex] = sums[rail.vertex] }
        // Round the corners without moving the original ends of the strip.
        // Simultaneous updates keep the result independent of winding order.
        for _ in 0..<5 {
            for rail in rearRails {
                let p = positions[rail.vertex]
                let mid = (positions[rail.before]+positions[rail.after])*0.5
                sums[rail.vertex] = p+(mid-p)*(0.49*amount*rail.weight)
            }
            for rail in rearRails { positions[rail.vertex] = sums[rail.vertex]; sums[rail.vertex] = .zero }
        }
    }

    /// Subtle damped elastic inertia follow-through on the denim seat during hip shakes,
    /// squats and jump landings, computed in pelvis-local axes and clamped to prevent clipping.
    private func updateGluteSpring(_ pelvis: simd_float4x4, time: Double?) -> Float {
        let pos = pelvis.columns.3.xyz
        let right = unit(pelvis.columns.0.xyz)
        let up = unit(pelvis.columns.1.xyz)
        let fwd = unit(pelvis.columns.2.xyz)
        let now = time ?? ProcessInfo.processInfo.systemUptime
        let dt: Float
        if let prevT = lastBounceTime {
            let raw = now - prevT
            if raw < 0 || raw > 0.25 {
                gluteOffset = .zero; gluteVelocity = .zero
                lastPelvisPos = pos; lastPelvisRight = right; lastPelvisFwd = fwd; lastPelvisVel = .zero
                lastBounceTime = now
                return 0
            }
            dt = Float(max(1.0/120.0, min(0.05, raw)))
        } else {
            lastPelvisPos = pos; lastPelvisRight = right; lastPelvisFwd = fwd; lastPelvisVel = .zero
            lastBounceTime = now
            return 0
        }
        lastBounceTime = now
        let vel = (pos - (lastPelvisPos ?? pos)) / dt
        let accelWorld = (vel - lastPelvisVel) / dt
        let yawRate = simd_dot(fwd - (lastPelvisFwd ?? fwd), right) / dt
        let rollRate = simd_dot(right - (lastPelvisRight ?? right), up) / dt
        lastPelvisPos = pos; lastPelvisRight = right; lastPelvisFwd = fwd; lastPelvisVel = vel
        // Project acceleration into pelvis-local space (x: lateral hip shake, y: vertical squat/jump bounce, z: fore-aft whip).
        let localAcc = Point(
            -simd_dot(accelWorld, right) * 0.0018 - yawRate * 0.0045 - rollRate * 0.0030,
            -simd_dot(accelWorld, up) * 0.0020,
            -simd_dot(accelWorld, fwd) * 0.0014
        )
        let clampedForce = simd_clamp(localAcc, Point(repeating: -0.25), Point(repeating: 0.25))
        let stiffness: Float = 135.0, damping: Float = 13.5
        let subSteps = 2
        let h = dt / Float(subSteps)
        for _ in 0..<subSteps {
            let force = clampedForce - gluteOffset * stiffness - gluteVelocity * damping
            gluteVelocity += force * h
            gluteOffset += gluteVelocity * h
        }
        let maxDisp: Float = 0.0042
        let mag = simd_length(gluteOffset)
        if mag > maxDisp { gluteOffset *= maxDisp / mag }
        return simd_length(gluteOffset)
    }

    private func applyGluteBounce(_ pelvis: simd_float4x4, amount: Float) {
        guard amount > 0, simd_length_squared(gluteOffset) > 1e-10 else { return }
        let right = unit(pelvis.columns.0.xyz)
        let up = unit(pelvis.columns.1.xyz)
        let fwd = unit(pelvis.columns.2.xyz)
        for (i, w, side) in gluteWeights {
            let dx = gluteOffset.x
            let dy = gluteOffset.y + gluteOffset.x * side * 0.22
            let dz = gluteOffset.z - abs(gluteOffset.x) * 0.12
            positions[i] += (right * dx + up * dy + fwd * dz) * (w * amount)
        }
    }

    // In a close squat the fronts of the thighs rise on either side
    // of the fly. Give that centre fold room below the waistband.
    private func lap(_ up:Point, amount:Float) {
        guard amount>0 else {return}
        for (legIndex, leg) in legs.enumerated() {
            for k in heights.indices where heights[k]>430 && heights[k]<722 {
                let h=Float(heights[k]), row=leg.rows[k]
                let front=ease(430,565,h)*ease(0,84,722-h)
                let centre=ease(470,610,h)*ease(0,56,722-h)
                for j in 0..<(h>615 ? 33:64) {
                    let id=row[j]
                    if legIndex == 1 && weld[id] != id { continue }
                    let x=abs(fit.positions[id].x)
                    let dip=1-ease(0,0.050,x)
                    let wrap=ease(0,18,18-abs(Float(j)-32))
                    let top=ease(0,15,15-Float(min(j,64-j)))
                    let fold=(0.013*front+0.025*dip*centre)*top
                    let bottom=0.012*dip*wrap*centre
                    positions[id]+=up*((bottom-fold)*amount)
                }
            }
        }
    }

    /// Where two legs join, the last 5 mm of a seam can take up most
    /// of the stretch of a split. Give the seam a share of the texture
    /// proportional to its posed length. Fade the shift around each leg
    /// so adjacent columns follow the same thread, with no change to
    /// the knee, waistband, zipper or welded geometry.
    private func pocketSource(squat:Float, amount:Float) -> SCNGeometrySource {
        guard let a=heights.firstIndex(of:475), let b=heights.firstIndex(of:615), b>a else { return uv }
        coordinates=fit.uvs
        var lengths=[Float](repeating:0,count:b-a+1)
        for leg in legs {
            for seam in [0,32] {
                func length(_ k:Int) -> Float {
                    simd_distance(positions[leg.rows[k][seam]],positions[leg.rows[k-1][seam]])
                }
                let mix=0.83*amount*ease(0.007,0.015,length(b))
                guard mix>0 else { continue }
                for k in a+1...b { lengths[k-a]=lengths[k-a-1]+length(k) }
                let scale=140/max(lengths[b-a],0.0001)
                let width=seam==0 ? 16:12
                for k in (a+1)..<b {
                    let delta=(Float(heights[k]-475)-scale*lengths[k-a])*mix/635
                    for j in (1-width)..<width {
                        let col=(seam+j+64)%64
                        coordinates[leg.rows[k][col]].y+=delta*(1-ease(0,Float(width),Float(abs(j))))
                    }
                }
            }
        }
        for i in seamCopies { coordinates[i].y=coordinates[weld[i]].y }
        // Hip flexion starts the fold. Once both knees tuck in, keep the
        // stitched panel at full length even in a wide, turned-out stance.
        let takeUp = max(squat,ease(0.34,1.66,min(legs[0].lift,legs[1].lift))*amount)
        for (i,shift) in pocketUV { coordinates[i] += shift*takeUp }
        let output = clothIDs?.map { coordinates[$0] } ?? coordinates
        return SCNGeometrySource(data:output.withUnsafeBytes { Data($0) },semantic:.texcoord,
            vectorCount:output.count,usesFloatComponents:true,componentsPerVector:2,
            bytesPerComponent:4,dataOffset:0,dataStride:MemoryLayout<SIMD2<Float>>.stride)
    }

    // Secondary folds at the shared front/back join during floor work.
    // Positive keys retain the pelvis silhouette, negative keys distribute
    // compression along the inside seam. Only the cloth changes here.
    private func easeSeam(_ action:PetAction?, _ time:Double?, _ frame:simd_float4x4, amount:Float) {
        guard amount>0, let action,let time,let track=Self.seamTracks[action.rawValue], !track.isEmpty else {return}
        let t=max(0,min(time*30,Double(track.count-1)))
        let i=Int(t)
        let strength=(track[i]+(track[min(i+1,track.count-1)]-track[i])*Float(t-Double(i)))*amount
        if strength>0 {
            for (i,weight) in waistAnchors {
                let target=(frame*SIMD4(fit.positions[i],1)).xyz
                positions[i]+=(target-positions[i])*(weight*strength)
            }
        } else if strength<0 {
            let steps=min(64,-strength)
            let n=Int(ceil(steps))
            relax(junction,passes:n,flex:SIMD2(repeating:steps/Float(n)))
        }
    }

    /// Only the long tee hangs over the trousers. The vest is inside the
    /// waistband and never contracts the pants, belt loops or drawcord.
    private func tuckUnderTee(pelvis:simd_float4x4, transforms:[simd_float4x4], seat:Float, lift:Float) {
        guard !teeHem.isEmpty, !upperJeans.isEmpty else { return }
        let invPelvis = pelvis.inverse
        let bentW = lift * (1 - seat)
        let nAng = 48
        let nY = 16
        var minY = Float.greatestFiniteMagnitude
        var maxY = -Float.greatestFiniteMagnitude
        var vLocal = [Point]()
        vLocal.reserveCapacity(teeHem.count)
        for vp in teeHem {
            let pt = vp.base + vp.bent * bentW + vp.seated * seat
            let j = vp.joints, w = vp.weights
            var m = transforms[Int(j.x)] * w.x
            if w.y > 0 { m += transforms[Int(j.y)] * w.y }
            if w.z > 0 { m += transforms[Int(j.z)] * w.z }
            if w.w > 0 { m += transforms[Int(j.w)] * w.w }
            let worldP = (m * SIMD4(pt, 1)).xyz
            let q = (invPelvis * SIMD4(worldP, 1)).xyz
            vLocal.append(q)
            if q.y < minY { minY = q.y }
            if q.y > maxY { maxY = q.y }
        }
        guard maxY - minY > 0.015 else { return }
        let invSpanY = Float(nY - 1) / (maxY - minY)
        let invTwoPi = Float(nAng) / (2 * Float.pi)
        var grid = [Float](repeating: Float.greatestFiniteMagnitude, count: nY * nAng)
        var colMinY = [Float](repeating: Float.greatestFiniteMagnitude, count: nAng)
        for q in vLocal {
            let cx = q.x, cz = q.z + 0.008
            let r = hypot(cx, cz)
            if r < 0.03 { continue }
            let ang = atan2(cx, cz) + Float.pi // 0..2pi
            let ai = min(nAng - 1, max(0, Int(ang * invTwoPi) % nAng))
            let yi = min(nY - 1, max(0, Int(((q.y - minY) * invSpanY).rounded())))
            let idx = yi * nAng + ai
            if r < grid[idx] { grid[idx] = r }
            if q.y < colMinY[ai] { colMinY[ai] = q.y }
        }
        // Fill any sparse (yi, ai) cells from vertical then angular neighbors.
        for ai in 0..<nAng {
            if colMinY[ai] == Float.greatestFiniteMagnitude {
                let l = colMinY[(ai + nAng - 1) % nAng], r = colMinY[(ai + 1) % nAng]
                colMinY[ai] = min(l, r) < Float.greatestFiniteMagnitude ? min(l, r) : minY
            }
            var last: Float = 0
            for yi in 0..<nY {
                let v = grid[yi * nAng + ai]
                if v < Float.greatestFiniteMagnitude { last = v }
                else if last > 0 { grid[yi * nAng + ai] = last }
            }
            last = 0
            for yi in stride(from: nY - 1, through: 0, by: -1) {
                let v = grid[yi * nAng + ai]
                if v < Float.greatestFiniteMagnitude { last = v }
                else if last > 0 { grid[yi * nAng + ai] = last }
            }
        }
        // Smooth angularly (one 3-tap pass) so the envelope is continuous without bin steps.
        var smoothGrid = grid
        for yi in 0..<nY {
            let row = yi * nAng
            for ai in 0..<nAng {
                let a = grid[row + (ai + nAng - 1) % nAng]
                let b = grid[row + ai]
                let c = grid[row + (ai + 1) % nAng]
                var sum: Float = 0, wt: Float = 0
                if a < 10 { sum += a * 0.25; wt += 0.25 }
                if b < 10 { sum += b * 0.50; wt += 0.50 }
                if c < 10 { sum += c * 0.25; wt += 0.25 }
                if wt > 0 { smoothGrid[row + ai] = sum / wt }
            }
        }
        var smoothMinY = colMinY
        for ai in 0..<nAng {
            smoothMinY[ai] = 0.25 * colMinY[(ai + nAng - 1) % nAng] + 0.50 * colMinY[ai] + 0.25 * colMinY[(ai + 1) % nAng]
        }
        let margin: Float = 0.003
        for i in upperJeans {
            var q = (invPelvis * SIMD4(positions[i], 1)).xyz
            let cx = q.x, cz = q.z + 0.008
            let jr = hypot(cx, cz)
            guard jr > 0.02 else { continue }
            let angF = (atan2(cx, cz) + Float.pi) * invTwoPi
            let a0 = ((Int(floor(angF)) % nAng) + nAng) % nAng
            let a1 = (a0 + 1) % nAng
            let fa = angF - floor(angF)
            let bottom = smoothMinY[a0] * (1 - fa) + smoothMinY[a1] * fa
            if q.y < bottom - 0.018 { continue }
            // The front of the relaxed tee goes inside the trousers.
            // Leave the casing and ties outside the shirt at the tuck.
            let tuck = ease(0.48,0.76,abs(atan2(cx,cz)))
            let vWeight = ease(bottom - 0.018, bottom - 0.002, q.y)*tuck
            let yF = max(0, min(Float(nY - 1), (q.y - minY) * invSpanY))
            let y0 = min(nY - 2, Int(floor(yF)))
            let y1 = y0 + 1
            let fy = yF - Float(y0)
            let r00 = smoothGrid[y0 * nAng + a0], r01 = smoothGrid[y0 * nAng + a1]
            let r10 = smoothGrid[y1 * nAng + a0], r11 = smoothGrid[y1 * nAng + a1]
            let vr = (r00 * (1 - fa) + r01 * fa) * (1 - fy) + (r10 * (1 - fa) + r11 * fa) * fy
            guard vr < 10, vr > 0.03 else { continue }
            let targetR = vr - margin
            if jr > targetR {
                let newR = jr + (targetR - jr) * vWeight
                let s = newR / jr
                q.x = cx * s
                q.z = cz * s - 0.008
                positions[i] = (pelvis * SIMD4(q, 1)).xyz
            }
        }
    }

    /// Knee bend and hip flexion of each leg for denim and fleece creases.
    private var shownFolds = SIMD4<Float>(repeating:-1)
    private func updateFolds(_ bones:[SCNNode], _ root:SCNNode) {
        let pelvis=bones[hips].simdConvertTransform(matrix_identity_float4x4,to:root)*inverse[hips]
        let up=unit(pelvis.columns.1.xyz), front=unit(pelvis.columns.2.xyz)
        var folds=SIMD4<Float>.zero
        for side in 0..<2 {
            let ids=chains[side]
            let a=bones[ids[0]].simdConvertPosition(.zero,to:root)
            let b=bones[ids[1]].simdConvertPosition(.zero,to:root)
            let c=bones[ids[2]].simdConvertPosition(.zero,to:root)
            let thigh=unit(b-a)
            folds[side]=acos(min(1,max(-1,simd_dot(thigh,unit(c-b)))))
            folds[side+2]=acos(min(1,max(-1,-simd_dot(thigh,up))))*ease(-0.05,0.3,simd_dot(thigh,front))
        }
        // Quantise so a still pose does not rewrite the material every frame.
        folds=(folds*200).rounded(.toNearestOrAwayFromZero)/200
        guard folds != shownFolds else { return }
        shownFolds=folds
        for material in geometry.materials where (material.name=="denim" || material.name=="fleece") && material.shaderModifiers != nil {
            for (key,value) in zip(["kneeLeft","kneeRight","hipLeft","hipRight"],[folds.x,folds.y,folds.z,folds.w]) {
                material.setValue(value,forKey:key)
            }
        }
    }

    func update(seat: Float, action:PetAction?, time:Double?) {
        let bones=character.skinBones
        let root=character.root
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        defer { SCNTransaction.commit() }
        updateFolds(bones,root)
        defer {
            anklePart?.node.isHidden = original.isHidden
            anklePart?.node.morpher?.setWeight(CGFloat(seat),forTargetAt:0)
        }
        if seat>0.9999 {
            draw.isHidden=true; original.isHidden=false
            lastSeat=seat
            return
        }
        var transforms=Array(repeating:matrix_identity_float4x4,count:bones.count)
        for j in palette { transforms[j]=bones[j].simdConvertTransform(matrix_identity_float4x4,to:root)*inverse[j] }
        if lastSeat==seat && palette.allSatisfy({simd_equal(previous[$0],transforms[$0])}) {return}
        previous=transforms;lastSeat=seat
        let up=unit(transforms[hips].columns.1.xyz)
        let front=unit(transforms[hips].columns.2.xyz)
        for side in legs.indices {
            let ids=chains[side]
            let a=bones[ids[0]].simdConvertPosition(.zero,to:root)
            let b=bones[ids[1]].simdConvertPosition(.zero,to:root)
            let c=bones[ids[2]].simdConvertPosition(.zero,to:root)
            legs[side].hip=a; legs[side].knee=b; legs[side].ankle=c
            let thigh=unit(b-a)
            legs[side].bend=acos(min(1,max(-1,simd_dot(thigh,unit(c-b)))))
            legs[side].lift=acos(min(1,max(-1,-simd_dot(thigh,up))))*ease(-0.05,0.3,simd_dot(thigh,front))
        }
        // Let the front of an untucked pullover ride up only under high flexion.
        hemLift = ease(1.28,1.73,max(legs[0].lift, legs[1].lift))
        // Ease into the correction at small bends to avoid a visible
        // switch between CPU-fitted and SceneKit-skinned trousers.
        var spineTilt: Float = 0
        if !teeHem.isEmpty, let s = spine {
            let spineUp = unit(transforms[s].columns.1.xyz)
            let spineFront = unit(transforms[s].columns.2.xyz)
            spineTilt = max(acos(min(1, max(-1, simd_dot(up, spineUp)))),
                            acos(min(1, max(-1, simd_dot(front, spineFront)))))
        }
        let gluteMotion = updateGluteSpring(transforms[hips], time: time)
        let blend=max(ease(0.35,0.52,max(legs[0].bend,legs[1].bend)),
                      ease(0.2,0.37,max(legs[0].lift,legs[1].lift)),
                      1-ease(0.20,0.222,simd_distance(legs[0].knee,legs[1].knee)),
                      1-ease(0.15,0.17,simd_distance(legs[0].ankle,legs[1].ankle)),
                      ease(0.03,0.12,spineTilt),
                      ease(0.0002,0.0010,gluteMotion))
        let amount=blend*(1-seat)
        let active=amount>0
        original.isHidden=active;draw.isHidden = !active
        guard active else { return }
        for i in positions.indices {
            let pt=fit.positions[i]+(seated[i]-fit.positions[i])*seat
            let indices=fit.joints[i], w=fit.weights[i]
            var m=transforms[Int(indices.x)]*w.x
            for k in 1...3 where w[k]>0 { m += transforms[Int(indices[k])]*w[k] }
            positions[i]=(m*SIMD4(pt,1)).xyz
            // Match the morpher at handoff, including the lighting
            // along the crease behind the supporting knee.
            let n=fit.normals[i]+(seatedNormals[i]-fit.normals[i])*seat
            normals[i]=unit((m*SIMD4(n,0)).xyz)
            sums[i] = .zero
        }
        for leg in legs {knee(leg,amount:amount);rise(leg,up:up,amount:amount)}
        for i in legs.indices {separate(legs[i],from:legs[1-i],amount:amount)}
        let flex=SIMD2(ease(0.30,1.5,legs[0].lift),ease(0.30,1.5,legs[1].lift))
        let fold=SIMD2(ease(2.2,2.48,legs[0].bend),ease(2.2,2.48,legs[1].bend))
        relax(hipPanel,passes:16,flex:flex*amount)
        // While crossing, the raised shin still passes over the other
        // knee. Keep contact firm until the baked seat can take the load.
        let pressure = blend*(1-ease(0.87,1,seat))
        for i in legs.indices {contact(legs[i],legs[1-i],ankles[i],amount:pressure)}
        relax(edges,passes:13,flex:SIMD2(repeating:max(flex.max(),0.5)*amount))
        relax(folds,passes:6,flex:fold*amount)
        // At full flexion the two sides of the back crease can lie on
        // top of one another. Spread just this last part of the bend.
        let closed=SIMD2(ease(2.70,2.75,legs[0].bend),ease(2.70,2.75,legs[1].bend))
        relax(folds,passes:12,flex:closed*amount)
        // Only a long stride pulls the front inseams taut. Leave the
        // relaxed weave intact while standing or bending both legs together.
        let left=unit(legs[0].knee-legs[0].hip)
        let right=unit(legs[1].knee-legs[1].hip)
        let spread=ease(0.62,1.04,simd_distance(left,right))*amount
        if spread>0 {
            relax(inseam,passes:5,flex:SIMD2(repeating:spread))
            tension(spread)
        }
        restorePelvis(transforms[hips],amount:amount)
        let crouch = ease(0.65,1.85,min(legs[0].lift,legs[1].lift))*amount
        lap(up,amount:crouch*(1-ease(0.24,0.5,simd_distance(left,right))))
        easeSeam(action,time,transforms[hips],amount:amount)
        followRise(transforms[hips], up:up, front:front, stride:left-right, amount:amount)
        let crotchFlex = max(spread, max(flex.x, flex.y)*amount)
        if crotchFlex > 0.05 {
            relax(crotchJoin, passes: 8, flex: SIMD2(repeating: min(1, crotchFlex * 1.15)))
        }
        let squat: Float = formDepth == 0 ? 0 : ease(1.02,1.54,min(legs[0].lift,legs[1].lift))
            * ease(1.18,1.94,min(legs[0].bend,legs[1].bend)) * amount
        roundRear(up:up,front:front,amount:squat)
        if squat > 0 {
            let opening = squat * ease(0.36,1.15,simd_distance(left,right))
            if opening > 0 {
                for (i,lift) in thighKey { positions[i] += up*(lift*opening) }
            }
            for (i,lift,depth) in squatKey {
                positions[i] += (up*lift + front*depth)*squat
            }
        }
        applyGluteBounce(transforms[hips], amount: (1-seat)*(1-0.8*squat))
        tuckUnderTee(pelvis:transforms[hips],transforms:transforms,seat:seat,lift:hemLift)
        for i in positions.indices where i != weld[i] {positions[i]=positions[weld[i]]}
        for i in stride(from:0,to:triangles.count,by:3) {
            let a=weld[Int(triangles[i])],b=weld[Int(triangles[i+1])],c=weld[Int(triangles[i+2])]
            let n=simd_cross(positions[b]-positions[a],positions[c]-positions[a])
            sums[a]+=n; sums[b]+=n; sums[c]+=n
        }
        for i in normals.indices {
            let n=sums[weld[i]]
            if simd_length_squared(n)>1e-16 { normals[i]=unit(normals[i]*(1-amount)+unit(n)*amount) }
        }
        func source(_ v:[Point],_ semantic:SCNGeometrySource.Semantic)-> SCNGeometrySource {
            SCNGeometrySource(data:v.withUnsafeBytes{Data($0)},semantic:semantic,vectorCount:v.count,
                usesFloatComponents:true,componentsPerVector:3,bytesPerComponent:4,dataOffset:0,dataStride:MemoryLayout<Point>.stride)
        }
        if let ankle = anklePart, let base = ankle.node.geometry, let tex = base.sources(for:.texcoord).first {
            let ids = ankle.piece.original
            let frame = SCNGeometry(sources:[source(ids.map { positions[$0] },.vertex),
                source(ids.map { normals[$0] },.normal),tex],elements:base.elements)
            frame.materials = base.materials
            ankleDraw.geometry = frame
        }
        let points = clothIDs?.map { positions[$0] } ?? positions
        let shading = clothIDs?.map { normals[$0] } ?? normals
        let mesh=SCNGeometry(sources:[source(points,.vertex),source(shading,.normal),pocketSource(squat:squat,amount:amount)],elements:geometry.elements)
        mesh.materials=geometry.materials
        draw.geometry=mesh
    }
}

private extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x,y,z) }
}
