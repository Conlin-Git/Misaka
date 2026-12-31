import SceneKit
import simd

/// Correct the two built-in trouser cuts in posed space. The seat and the thighs come from
/// HipShape, the knees and the contact between the legs are resolved here. Keep the
/// original welded borders and materials.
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
    private let hipShape: HipShape
    private let standingOffsets: [Point]
    private var hipTargets = [Int]()
    private var hipOffsets = [Point]()
    private var folds: [StripPoint] = []
    private var gluteWeights: [(vertex: Int, weight: Float, side: Float)] = []
    private var gluteOffset = Point.zero, gluteVelocity = Point.zero
    private var lastPelvisPos: Point?, lastPelvisRight: Point?, lastPelvisFwd: Point?, lastPelvisVel = Point.zero
    private var lastBounceTime: Double?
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
        guard let shape=HipShape.load(panel.material.name=="fleece" ? "joggers" : "jeans") else { return nil }
        hipShape=shape
        if panel.material.name == "denim" {
            var offsets = [Point](repeating:.zero,count:fit.positions.count)
            for id in Set(panel.triangles) {
                let i = Int(id)
                guard fit.positions.indices.contains(i) else { return nil }
                offsets[i] = BuiltinClothing.standingOffset(x:fit.positions[i].x,uv:fit.uvs[i],fitted:true)
            }
            standingOffsets = offsets
        } else {
            standingOffsets = []
        }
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
        for part in ["Hips","LeftUpLeg","RightUpLeg"] {
            if let i=bones.firstIndex(where:{$0.name=="mixamorig:"+part}) {used.insert(i)}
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
        heights=grid[0].keys.sorted()
        guard [394,520,615,722].allSatisfy(heights.contains) else {return nil}
        for panel in grid {
            let rows=heights.compactMap {panel[$0]}
            guard rows.count==heights.count, heights.first==115,heights.last==722 else{return nil}
            for i in rows.indices where rows[i].prefix(heights[i]>615 ? 33:64).contains(-1) {return nil}
            legs.append(Leg(hip:.zero,knee:.zero,ankle:.zero,bend:0,lift:0,rows:rows))
        }
        for point in shape.chart {
            guard let k=heights.firstIndex(of:point.height), legs.indices.contains(point.side),
                  legs[point.side].rows[k].indices.contains(point.column),
                  case let i=legs[point.side].rows[k][point.column], i>=0 else { return nil }
            hipTargets.append(welded[i])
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
        // Share one neighbourhood across the UV splits behind each knee.
        var neighbors = [Int:Set<Int>]()
        for i in stride(from:0,to:triangles.count,by:3) {
            let face = triangles[i..<i+3].map { welded[Int($0)] }
            for a in face {
                let h = 750-635*fit.uvs[a].y
                guard h>342 && h<726 else {continue}
                for b in face where a != b {neighbors[a,default:[]].insert(b)}
            }
        }
        for i in neighbors.keys.sorted() {
            let uv = fit.uvs[i], h = 750-635*uv.y
            let adjacent=neighbors[i]!.sorted()
            let side=uv.x>=0.5 ? 0:1
            if h>=448 && h<=475 {continue}
            if h<450 {
                let weight=0.72*ease(342,381,h)*ease(0,40,448-h)
                folds.append(StripPoint(vertex:i,side:side,amount:weight,neighbors:adjacent))
                continue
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

    // Relax the crease behind a folded knee.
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
    private func contact(_ leg:Leg, _ other:Leg, _ ankle:[Int], amount:Float, standing:Float) {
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
            // Keep the inner thigh smooth where the contact planes meet
            // the rise. The sewn edge and the clearance in bent poses stay fixed.
            let inset=0.00135*standing*ease(550,592,h)*ease(610,592,h)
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
                        let shift=max(0,gap-depth)-inset*ease(0.019,0.006,depth)
                        p+=outward*(shift*amount*merge)
                    }
                }
                positions[id]=p
            }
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

    /// Denim does not stretch along the warp. It slides over the seat: the yoke and the pockets keep
    /// their size below the waistband and the plain cloth of the thigh takes up the difference.
    /// Each column is measured from the belt to the knee in the current shape.
    private func slidingSource(amount: Float) -> SCNGeometrySource {
        guard let low=heights.firstIndex(of:394), let join=heights.firstIndex(of:615),
              let top=heights.firstIndex(of:722), amount>0 else { return uv }
        coordinates=fit.uvs
        let count=top-low+1
        var posed=[Float](repeating:0,count:count), sewn=posed
        for leg in legs {
            var front=posed, back=posed
            for j in 0...32 {
                // Columns 0 and 32 turn into row 615 on the underside. Hold
                // the stitched edge on both charts, including the copy at 64,
                // and let the rest of the fabric slide normally.
                let slide: Float = standingOffsets.isEmpty ? 1 : ease(1,4,Float(min(j,32-j)))
                // Distances from the belt, down the cloth.
                for n in 1..<count {
                    let k=top-n
                    let a=weld[leg.rows[k+1][j]], b=weld[leg.rows[k][j]]
                    posed[n]=posed[n-1]+simd_distance(positions[a],positions[b])
                    sewn[n]=sewn[n-1]+simd_distance(fit.positions[a],fit.positions[b])
                }
                let length=sewn[count-1]
                let rear=ease(9,20,Float(j))
                // Share of the slack taken at a distance from the belt, starting below the pockets.
                func give(_ r:Float)->Float {
                    (ease(0.118,0.178,r)*rear+ease(0.046,0.105,r)*(1-rear))*ease(0,0.060,length-r)
                }
                let step=length/64
                var total:Float=0
                for i in 0..<64 {total+=give((Float(i)+0.5)*step)*step}
                let rate=max(-0.6,min(1.5,(posed[count-1]-length)/max(total,0.001)))*amount
                // Walk both lengths together. Rows between two samples are interpolated.
                var reach:Float=0, cloth:Float=0, n=1, row=0
                for i in 0..<64 {
                    let run=step*(1+rate*give((Float(i)+0.5)*step))
                    while n<count && (posed[n]<=reach+run || i==63) {
                        let target=cloth+step*min(1,max(0,(posed[n]-reach)/max(run,1e-6)))
                        while row<count-2 && sewn[row+1]<target {row+=1}
                        let t=min(1,max(0,(target-sewn[row])/max(1e-6,sewn[row+1]-sewn[row])))
                        let height=Float(heights[top-row])+t*Float(heights[top-row-1]-heights[top-row])
                        let shift=(Float(heights[top-n])-height)*amount*slide/635
                        if j==0 {front[n]=shift}
                        if j==32 {back[n]=shift}
                        coordinates[leg.rows[top-n][j]].y+=shift
                        n+=1
                    }
                    reach+=run;cloth+=step
                }
            }
            // The inside of the leg hangs between the two centre seams.
            for k in low...join {
                for j in 33..<64 {
                    let t=Float(j-32)/32
                    var shift=back[top-k]*(1-t)+front[top-k]*t
                    // There is no cloth above the join on this part of the chart.
                    let room=max(0,Float(602-heights[k]))*0.8/635
                    let inside=ease(0,6,Float(min(j-32,64-j)))
                    shift+=(max(shift,-room)-shift)*inside
                    coordinates[leg.rows[k][j]].y+=shift
                }
            }
        }
        let output = clothIDs?.map { coordinates[$0] } ?? coordinates
        return SCNGeometrySource(data:output.withUnsafeBytes { Data($0) },semantic:.texcoord,
            vectorCount:output.count,usesFloatComponents:true,componentsPerVector:2,
            bytesPerComponent:4,dataOffset:0,dataStride:MemoryLayout<SIMD2<Float>>.stride)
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
        // The seat also changes when a leg swings back or out to the side.
        let swing=max(simd_distance(unit(legs[0].knee-legs[0].hip),-up),simd_distance(unit(legs[1].knee-legs[1].hip),-up))
        let blend=max(ease(0.35,0.52,max(legs[0].bend,legs[1].bend)),
                      ease(0.2,0.37,max(legs[0].lift,legs[1].lift)),
                      ease(0.26,0.44,swing),
                      1-ease(0.20,0.222,simd_distance(legs[0].knee,legs[1].knee)),
                      1-ease(0.15,0.17,simd_distance(legs[0].ankle,legs[1].ankle)),
                      ease(0.03,0.12,spineTilt),
                      ease(0.0002,0.0010,gluteMotion))
        let amount=blend*(1-seat)
        let active=amount>0
        original.isHidden=active;draw.isHidden = !active
        guard active else { return }
        // Fade the standing contour before skinning. Both panels use one weight
        // across the rise, including when just one leg is lifted.
        let release = standingOffsets.isEmpty ? 0 : ease(0.44,1.02,swing)*(1-seat)
        for i in positions.indices {
            var pt=fit.positions[i]+(seated[i]-fit.positions[i])*seat
            if release > 0 { pt -= release*standingOffsets[i] }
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
        hipShape.offsets(HipShape.pose(pelvis:transforms[hips],left:transforms[chains[0][0]],right:transforms[chains[1][0]]),into:&hipOffsets)
        for (i,offset) in zip(hipTargets,hipOffsets) {
            positions[i]+=(transforms[hips]*SIMD4(offset*amount,0)).xyz
        }
        // The knee reads whole rows, including the copies along the UV splits.
        for i in positions.indices where i != weld[i] {positions[i]=positions[weld[i]]}
        for leg in legs {knee(leg,amount:amount)}
        for i in legs.indices {separate(legs[i],from:legs[1-i],amount:amount)}
        let fold=SIMD2(ease(2.2,2.48,legs[0].bend),ease(2.2,2.48,legs[1].bend))
        // While crossing, the raised shin still passes over the other
        // knee. Keep contact firm until the baked seat can take the load.
        let pressure = blend*(1-ease(0.87,1,seat))
        let standing:Float = standingOffsets.isEmpty ? 0 : (1-seat)*(1-ease(0.16,0.44,swing))
        for i in legs.indices {contact(legs[i],legs[1-i],ankles[i],amount:pressure,standing:standing)}
        relax(folds,passes:6,flex:fold*amount)
        // At full flexion the two sides of the back crease can lie on
        // top of one another. Spread just this last part of the bend.
        let closed=SIMD2(ease(2.70,2.75,legs[0].bend),ease(2.70,2.75,legs[1].bend))
        relax(folds,passes:12,flex:closed*amount)
        let squat=ease(1.02,1.54,min(legs[0].lift,legs[1].lift))*amount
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
        let mesh=SCNGeometry(sources:[source(points,.vertex),source(shading,.normal),slidingSource(amount:amount)],elements:geometry.elements)
        mesh.materials=geometry.materials
        draw.geometry=mesh
    }
}

private extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x,y,z) }
}
