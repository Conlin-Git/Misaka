import SceneKit
import simd

enum BuiltinClothing {
    static let tee = "otoha-cotton-tee"
    static let jeans = "otoha-straight-jeans"
    static let loungeTee = "otoha-ivory-tee"
    static let joggers = "otoha-blue-joggers"
    static func isTee(_ id:String) -> Bool { id == tee || id == loungeTee }
    static func isTrousers(_ id:String) -> Bool { id == jeans || id == joggers }
    static let maryJanes = "otoha-patent-mary-janes"
    static let sneakers = "otoha-white-sneakers"
    static let courtShoes = "otoha-white-court-shoes"
    /// Laced shoes with their own collar, which replace the loafer and its sock rim.
    static func isSneaker(_ id:String) -> Bool { id == sneakers || id == courtShoes }
    /// The slouched school sock is wider than the opening of a low shoe. Tuck it in just below
    /// the edge, which is lowest at the sides, and let the folds hang over it.
    static func gatherAnkles(_ positions: inout [SIMD3<Float>]) {
        for i in positions.indices where positions[i].y < 0.130 {
            let p = positions[i]
            let axis = SIMD2<Float>(p.x < 0 ? -0.061 : 0.061,-0.029)
            let offset = SIMD2(p.x,p.z)-axis, radius = simd_length(offset)
            guard radius > 0.001 else { continue }
            let ahead = offset.y/radius
            let front = ahead > 0 ? ahead*ahead : 0, back = ahead < 0 ? ahead*ahead : 0
            let edge = 0.055+0.027*front+0.019*back
            let limit = 0.0203+0.0075*front+0.0050*back+0.036*simd_smoothstep(edge,edge+0.040,p.y)
            let inside = axis+offset/pow(1+pow(radius/limit,6),1/6)
            positions[i].x = inside.x; positions[i].z = inside.y
        }
    }
    /// The feet belong to the legs, not to a garment the wearer can pick.
    static let feet = "otoha-feet"
    /// Every low shoe can ship a foot fitted to its opening, as NAME-foot.mesh next to NAME.mesh
    /// (see Tools/bake_feet.py). An empty slot shows the school loafers. An imported shoe has none
    /// and keeps the plain ankle, which its own shape has to cover.
    private static func foot(for shoe: WardrobeItem?, on body: GarmentBody) -> GarmentFit? {
        if let shoe, !shoe.isBuiltin { return nil }
        let name = shoe?.spec.mesh.map { ($0 as NSString).deletingPathExtension } ?? "loafers"
        return readPattern(folder.appendingPathComponent(name+"-foot.mesh"),on:body,trousers:false)
    }
    static let socks = "otoha-white-socks"
    static let bareLegs = "otoha-bare-legs"
    static let folder = Bundle.main.resourceURL!.appendingPathComponent("Clothing")
    static let denimSet = [
        WardrobeItem(id:tee,folder:folder,spec:.init(name:"纯白圆领短款 T 恤",slot:.top,mesh:"tee.mesh")),
        WardrobeItem(id:jeans,folder:folder,spec:.init(name:"水洗蓝直筒九分牛仔裤",slot:.bottom,mesh:"jeans.mesh")),
        WardrobeItem(id:maryJanes,folder:folder,spec:.init(name:"漆皮厚底玛丽珍鞋",slot:.shoes,mesh:"mary-janes.mesh"))
    ]
    static let legwearSet = [
        WardrobeItem(id:socks,folder:folder,spec:.init(name:"白色袜子",slot:.legwear,mesh:"socks.mesh")),
        WardrobeItem(id:bareLegs,folder:folder,spec:.init(name:"不穿袜子",slot:.legwear,mesh:"bare-legs.mesh"))
    ]
    static let loungeSet = [
        WardrobeItem(id:loungeTee,folder:folder,spec:.init(name:"米白刺绣宽松短袖 T 恤",slot:.top,mesh:"lounge-tee.mesh")),
        WardrobeItem(id:joggers,folder:folder,spec:.init(name:"浅蓝抽绳束脚卫裤",slot:.bottom,mesh:"joggers.mesh"))
    ]
    static let sneakerItem = WardrobeItem(id:sneakers,folder:folder,spec:.init(name:"白色系带运动鞋",slot:.shoes,mesh:"sneakers.mesh"))
    static let courtShoeItem = WardrobeItem(id:courtShoes,folder:folder,spec:.init(name:"白色低帮板鞋",slot:.shoes,mesh:"court-shoes.mesh"))
    static let items = denimSet + legwearSet + loungeSet + [sneakerItem,courtShoeItem]

    // The source has separate UV islands along the arm. A pair of
    // coincident points must still rotate as one at the elbow and wrist.
    static func smoothArms(_ data: inout Data, indices: inout Data, weights: inout Data,
                           names: [String]) {
        var v = data.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
        var ids = indices.withUnsafeBytes { Array($0.bindMemory(to:SIMD4<UInt16>.self)) }
        var w = weights.withUnsafeBytes { Array($0.bindMemory(to:SIMD4<Float>.self)) }
        for (side,sign) in [("Left",Float(1)),("Right",Float(-1))] {
            guard let a = names.firstIndex(of:"mixamorig:"+side+"Arm"),
                  let b = names.firstIndex(of:"mixamorig:"+side+"ForeArm"),
                  let c = names.firstIndex(of:"mixamorig:"+side+"Hand") else { continue }
            for i in ids.indices {
                let offset = i*8
                let x = sign*v[offset]*1000-64, y = v[offset+1]*1000-925
                let s = x*0.83-y*0.56
                guard s>83, s<286, x>45 else { continue }
                let radial = x*0.56+y*0.83
                let centre = -14+0.157*max(0,s-149)
                let depth = v[offset+2]*1000-centre
                let radius = sqrt(radial*radial+depth*depth)
                guard radius < 23, radius > 4 else { continue }
                let blend = simd_smoothstep(Float(83),112,s)*(1-simd_smoothstep(Float(249),286,s))
                let elbow = simd_smoothstep(Float(117),214,s)
                let wrist = simd_smoothstep(Float(235),287,s)
                var palette = SIMD4(UInt16(a),UInt16(b),UInt16(c),0)
                var influence = SIMD4(1-elbow,elbow-wrist,wrist,0)*blend
                // At the palm the upper arm has no influence. Reuse
                // its slot for a second thumb bone, keeping the two
                // knuckles independent instead of merging their weights.
                for k in 0..<4 where w[i][k]>0 {
                    let bone = ids[i][k]
                    var slot = bone==palette.x ? 0 : bone==palette.y ? 1 : bone==palette.z ? 2 : 3
                    if slot==3 {
                        if influence.w==0 { palette.w=bone }
                        else if wrist>0 && influence.x==0 { palette.x=bone; slot=0 }
                        else { slot=wrist>0 ? 2 : 0 }
                    }
                    influence[slot] += w[i][k]*(1-blend)
                }
                ids[i]=palette
                w[i]=influence
                let n = SIMD3(v[offset+3],v[offset+4],v[offset+5])
                let axis = simd_normalize(SIMD3(sign*0.56*radial,0.83*radial,depth))
                let normal = simd_normalize(n*(1-0.93*blend)+axis*(0.93*blend))
                v[offset+3]=normal.x; v[offset+4]=normal.y; v[offset+5]=normal.z
            }
        }
        data=v.withUnsafeBytes { Data($0) }
        indices=ids.withUnsafeBytes { Data($0) }
        weights=w.withUnsafeBytes { Data($0) }
    }

    // Tools/tailor.py writes panels in bind space. Resolve joints by name so the
    // cloth never inherits weights by proximity to the old skirt or knee socks.
    private struct Pattern: Decodable {
        struct Panel: Decodable { let finish:String, indices:Data }
        let faceCount:Int
        let bones:[String]
        let vertices, joints, weights, hidden:Data
        let parts:[Panel]
    }

    private static func seatData(joggers: Bool, count: Int) -> Data? {
        let file = folder.appendingPathComponent(joggers ? "joggers-seat.bin" : "jeans-seat.bin")
        // The seated target contains absolute positions. Keep the same waist
        // throughout the blend and only map the unmodified jogger buffer.
        guard var data = try? Data(contentsOf:file,options:joggers ? .mappedIfSafe : []),
              data.count == count*24 else { return nil }
        if !joggers {
            data.withUnsafeMutableBytes { raw in
                let seat = raw.bindMemory(to:Float.self)
                for i in stride(from:0,to:seat.count,by:6) {
                    guard let shift = WaistShift(seat[i+1]) else { continue }
                    seat[i+2] += shift.depth
                    let n = shift.normal(SIMD3(seat[i+3],seat[i+4],seat[i+5]))
                    seat[i+3] = n.x; seat[i+4] = n.y; seat[i+5] = n.z
                }
            }
        }
        return data
    }

    // Both trouser charts run from the fastening to the back seam.
    // Follow the exposed edge of the knit as it drops past the pockets.
    private static let vestContact = """
        float2 vestPanel = _surface.diffuseTexcoord;
        float vestFront = max(0.0,cos(12.56637*vestPanel.x));
        float vestHem = 684.0 + 66.0*pow(vestFront,2.45) + 10.0*smoothstep(0.68,0.95,vestFront);
        float vestGap = min(750.0,vestHem) - (750.0 - 635.0*vestPanel.y);
        _surface.diffuse.rgb *= 0.73 + 0.27*smoothstep(-3.0,14.0,vestGap);
        """

    static func trouserTargets(joggers: Bool, total: Int, vertices: [Int]? = nil) -> [SCNGeometrySource]? {
        guard let full = seatData(joggers:joggers,count:total) else { return nil }
        let count = vertices?.count ?? total
        let data: Data
        if let vertices {
            guard vertices.allSatisfy({ (0..<total).contains($0) }) else { return nil }
            var remapped = Data(capacity:count*24)
            full.withUnsafeBytes { raw in
                for v in vertices { remapped.append(raw.bindMemory(to:UInt8.self).baseAddress! + 24*v,count:24) }
            }
            data = remapped
        } else { data = full }
        func source(_ semantic: SCNGeometrySource.Semantic, _ offset:Int) -> SCNGeometrySource {
            SCNGeometrySource(data:data,semantic:semantic,vectorCount:count,usesFloatComponents:true,
                              componentsPerVector:3,bytesPerComponent:4,dataOffset:offset,dataStride:24)
        }
        return [source(.vertex,0),source(.normal,12)]
    }

    private static let seatMap = folder.appendingPathComponent("denim-seat.jpg")
    static func seatCorrection(for node: SCNNode, tuckedVest: Bool, joggers: Bool = false,
                               total:Int? = nil, vertices:[Int]? = nil, originals:OriginalMaps? = nil) -> SCNMorpher? {
        guard let geometry = node.geometry, let count = geometry.sources(for:.vertex).first?.vectorCount,
              let target = trouserTargets(joggers:joggers,total:total ?? count,vertices:vertices),
              target[0].vectorCount == count else { return nil }
        let correction = SCNMorpher()
        correction.calculationMode = .normalized
        correction.targets = [SCNGeometry(sources:target,elements:geometry.elements)]
        // Per-view copy: the studio and desktop can be in different poses.
        if joggers, let i = geometry.materials.firstIndex(where: { $0.name == "fleece" }),
           let fabric = geometry.materials[i].copy() as? SCNMaterial,
           let finish = fabric.shaderModifiers?[.surface] {
            // Keep the cached shirt contact and tint. Bend angles belong to
            // this view only, including when it switches to the seated mesh.
            fabric.shaderModifiers = [.surface: """
                #pragma arguments
                float kneeLeft;
                float kneeRight;
                float hipLeft;
                float hipRight;
                \(finish)
                \(fleeceFolds)
                """]
            for key in ["kneeLeft","kneeRight","hipLeft","hipRight"] { fabric.setValue(Float(0),forKey:key) }
            geometry.materials[i] = fabric
        } else if let i = geometry.materials.firstIndex(where: { $0.name == "denim" }),
           let fabric = geometry.materials[i].copy() as? SCNMaterial,
           let seated = originals?.image(seatMap) ?? OutfitPainter.bundledImage(seatMap) {
            // Route the seated diffuse layer through the spare emission
            // sampler, clearing emission before SceneKit lights the cloth.
            fabric.emission.contents = seated
            fabric.emission.mipFilter = .linear
            fabric.emission.maxAnisotropy = 8
            fabric.shaderModifiers = [.surface: """
                #pragma arguments
                float seatFold;
                float kneeLeft;
                float kneeRight;
                float hipLeft;
                float hipRight;
                #pragma body
                // From afar a twill line is as wide as a pixel. Read half a level lower to keep it calm.
                float2 span = fwidth(_surface.diffuseTexcoord)*4096.0;
                float far = smoothstep(1.4, 3.0, max(span.x, span.y));
                _surface.diffuse.rgb = mix(_surface.diffuse.rgb,
                    u_diffuseTexture.sample(u_diffuseTextureSampler, _surface.diffuseTexcoord, bias(0.8)).rgb, far);
                _surface.diffuse.rgb = mix(_surface.diffuse.rgb, _surface.emission.rgb, seatFold);
                _surface.emission.rgb = float3(0.0);
                \(foldShader)
                \(riseStitches)
                \(denimShading)
                // The weave, the seams and the wash are in the atlas. Only the nap is added here.
                float facing = abs(dot(normalize(_surface.view), normalize(_surface.normal)));
                float fuzz = (1.0-facing)*(1.0-facing);
                \(tuckedVest ? vestContact : "")
                _surface.diffuse.rgb += float3(0.013,0.017,0.024)*fuzz;
                """]
            for key in ["seatFold","kneeLeft","kneeRight","hipLeft","hipRight"] { fabric.setValue(Float(0),forKey:key) }
            geometry.materials[i] = fabric
        }
        node.morpher = correction
        return correction
    }

    // Broad compression behind the knee, a smaller bias fold at the side,
    // and a shallow crease at the front of the lifted thigh. Attenuate at
    // the fly and on the utility pocket. UVs follow the leg through a bend.
    private static let fleeceFolds = """
        {
            float2 uv = _surface.diffuseTexcoord;
            bool leftLeg = uv.x >= 0.5;
            float bend = smoothstep(0.22,1.65,leftLeg ? kneeLeft : kneeRight);
            float lift = smoothstep(0.20,1.45,leftLeg ? hipLeft : hipRight);
            float a = (fract(uv.x*2.0)*512.0-0.5)*6.283185/511.0;
            float sn = sin(a), cs = cos(a);
            float h = 750.0-635.0*uv.y;
            float rear = smoothstep(-0.18,0.80,-cs);
            float reach = smoothstep(0.22,0.78,cs)*smoothstep(0.01,0.24,abs(sn));
            float k = h-399.0+15.0*sn+4.0*sn*cs;
            float sideFold = h-374.0-18.0*sn;
            float hipFold = h-605.0+26.0*abs(sn);
            float shadow = bend*rear*(0.13*exp(-k*k/69.0)-0.052*exp(-(k-12.0)*(k-12.0)/125.0));
            shadow += 0.076*bend*sn*sn*exp(-sideFold*sideFold/110.0);
            shadow += 0.105*lift*reach*exp(-hipFold*hipFold/88.0);
            _surface.diffuse.rgb *= 1.0-shadow;
        }
        """

    /// Creases that follow the pose, on the pattern chart: h is the height in millimetres,
    /// col runs around each leg (0 front, 16 and 48 the seams, 32 back). kneeLeft/Right are
    /// knee bends and hipLeft/Right hip flexion in radians, set by DenimPose every frame.
    /// The fold height F (mm) bends the normal and shades the valleys; a seated pose
    /// already shows its baked folds, so these fade out as seatFold rises.
    private static let foldShader = """
        float2 st = _surface.diffuseTexcoord;
        float side = st.x >= 0.5 ? 0.0 : 1.0;
        float h0 = 750.0 - 635.0*st.y;
        float col0 = (st.x*1024.0 - (side < 0.5 ? 512.0 : 0.0) - 0.5)*64.0/511.0;
        float bend = side < 0.5 ? kneeLeft : kneeRight;
        float lift = side < 0.5 ? hipLeft : hipRight;
        float knee = smoothstep(0.22, 1.30, bend)*(1.0 - seatFold);
        float flex = smoothstep(0.35, 1.35, lift)*(1.0 - seatFold);
        float foldF[3];
        for (int k = 0; k < 3; k++) {
            float h = h0 + (k == 1 ? 1.0 : 0.0);
            float col = col0 + (k == 2 ? 0.25 : 0.0);
            float a = col*0.0981748;
            float c = cos(a), sn = sin(a);
            // Heavy cloth folds in a few broad crowns. Each runs out before it meets the next,
            // and no two have the same length or slope.
            float f = 0.0;
            float rear = smoothstep(0.0, 0.8, -c);
            float d1 = h - 398.0 - 9.0*sn - 6.0*(1.0 + c);
            float d2 = h - 421.0 + 7.0*sn - 5.0*(1.0 + c);
            float d3 = h - 375.0 + 5.0*sn + 5.0*(1.0 + c);
            f -= knee*rear*(2.3*exp(-d1*d1/46.0) + 1.5*exp(-d2*d2/40.0)*smoothstep(-0.9, 0.5, sn)
                            + 1.4*exp(-d3*d3/42.0)*smoothstep(0.9, -0.5, sn));
            f += knee*rear*0.8*exp(-(h - 398.0)*(h - 398.0)/2600.0);
            // Pulls from the kneecap to both seams.
            float flank = (1.0 - c*c)*smoothstep(-0.55, 0.25, c);
            float e1 = h - 412.0 - 34.0*(1.0 - c), e2 = h - 377.0 + 30.0*(1.0 - c);
            f -= knee*flank*(1.5*exp(-e1*e1/60.0) + 1.3*exp(-e2*e2/60.0));
            // The atlas already has the whiskers of the hip. Bending only deepens the topmost one.
            float lap = smoothstep(0.15, 0.85, c);
            float w1 = h - 640.0 - 36.0*abs(sn);
            f -= 0.9*flex*lap*exp(-w1*w1/110.0);
            foldF[k] = f;
        }
        // Slopes in mm per mm; one chart column is about 5 mm of cloth.
        float gh = foldF[1] - foldF[0];
        float gc = (foldF[2] - foldF[0])/(0.25*5.0);
        float3 foldN = normalize(_surface.normal);
        float3 dp1 = dfdx(_surface.position), dp2 = dfdy(_surface.position);
        float2 du1 = dfdx(st), du2 = dfdy(st);
        float3 perp2 = cross(dp2, foldN), perp1 = cross(foldN, dp1);
        float3 foldT = perp2*du1.x + perp1*du2.x;
        float3 foldB = perp2*du1.y + perp1*du2.y;
        float lt = length(foldT), lb = length(foldB);
        if (lt > 1e-12 && lb > 1e-12 && abs(foldF[0]) + abs(gh) + abs(gc) > 1e-4) {
            // B follows +v, which runs down the leg; raise the normal against the height gradient.
            _surface.normal = normalize(foldN - 0.9*(gc*(foldT/lt) - gh*(foldB/lb)));
        }
        _surface.diffuse.rgb *= 1.0 + 0.12*clamp(foldF[0], -2.6, 0.0) + 0.05*clamp(foldF[0], 0.0, 1.0);
        // A stretched knee shows more of the white weft.
        float dkf = h0 - 394.0;
        float tight = knee*smoothstep(0.35, 0.9, cos(col0*0.0981748))*exp(-dkf*dkf/2600.0);
        _surface.diffuse.rgb = mix(_surface.diffuse.rgb, _surface.diffuse.rgb*1.10 + float3(0.010,0.012,0.016), tight*0.6);
        """

    /// The centre seam turns twice in the atlas: column 0 (also 64),
    /// row 615, then column 32. Carry the same two rows of existing stitches
    /// around both turns instead of showing the ends of three separate strips.
    private static let riseStitches = """
        if (side < 0.5 && h0 > 590.0 && h0 < 624.0) {
            float inner = max(0.0, min(col0-32.0,64.0-col0));
            float outer = max(0.0, min(col0,32.0-col0));
            float below = max(0.0,615.0-h0);
            // Interpolate the opening at the first two rings (610, 601).
            // Each inner column also descends, so the allowance narrows
            // around the turn in the same way as the projected cloth.
            float corner = 0.12*min(5.0,below) + 0.46*max(0.0,below-5.0) + 0.26*max(0.0,below-14.0);
            float width = 10.0*outer + mix(corner*(1.0-0.08*inner),0.34*below,smoothstep(5.0,15.0,inner));
            float turn = 615.0-h0 + 1.6*inner;
            float across = width*(1.0+0.92*smoothstep(-7.0,14.0,turn)) + 0.63*smoothstep(-6.0,6.0,turn);
            float blend = (1.0-smoothstep(9.0,14.0,width))*smoothstep(590.0,601.0,h0);
            blend *= 1.0-smoothstep(615.0,624.0,h0);
            if (blend > 0.0) {
                float run = 625.0 + (615.0-h0) + 2.0*inner;
                float column = 32.0-min(across,12.0+0.2*width)*0.1;
                float2 sewn = float2((512.5+511.0*column/64.0)/1024.0,(750.0-run)/635.0);
                float3 stitches = u_diffuseTexture.sample(u_diffuseTextureSampler,sewn,bias(0.25)).rgb;
                // On the underside the fold hides the bright topstitch.
                // Use the adjacent twill to soften it as it turns away.
                // Stay inside the plain strip between the seam and the back pocket.
                sewn.x = (512.5+511.0*(31.0-0.045*width)/64.0)/1024.0;
                float3 twill = u_diffuseTexture.sample(u_diffuseTextureSampler,sewn,bias(0.25)).rgb;
                float3 selvedge = mix(stitches,twill,0.91*smoothstep(0.0,17.0,turn));
                _surface.diffuse.rgb = mix(_surface.diffuse.rgb,selvedge,blend*(1.0-seatFold));
            }
        }
        """

    /// Broad reflected light and contact shadows on the standing cut. Follow
    /// the two panel charts through their join, keeping one light level at
    /// the centre seam as either thigh rises. The seated map has its own shadows.
    private static let denimShading = """
        if (h0 > 420.0 && h0 < 715.0) {
            float angle = col0*0.09817477;
            float sn = sin(angle), cs = cos(angle);
            float joined = smoothstep(540.0,615.0,h0);
            float x = mix(50.0*(1.0+sn),102.0*max(0.0,sn),joined);
            float stand = (1.0-seatFold)*(1.0-smoothstep(0.25,1.15,max(hipLeft,hipRight)));
            float envelope = smoothstep(420.0,480.0,h0)*(1.0-smoothstep(684.0,715.0,h0));
            float rear = smoothstep(0.06,0.78,-cs);
            float front = smoothstep(0.10,0.75,cs);
            // The shadow just below each pocket follows the curve into
            // the inseam. The short return fold beneath it catches light.
            float dip = h0-609.0+0.29*x-0.0048*x*x;
            float arc = dip/(dip > 0.0 ? 38.0 : 11.8);
            float valley = exp(-arc*arc-x*x/3000.0);
            float underSeat = exp(-dip*dip/91.0-(x-31.0)*(x-31.0)/220.0);
            float diagonal = h0-555.0-0.61*x;
            float underFold = exp(-diagonal*diagonal/30.0-(x-51.0)*(x-51.0)/360.0);
            float returnFold = exp(-(diagonal+8.0)*(diagonal+8.0)/43.0-(x-37.0)*(x-37.0)/345.0);
            float seatLight = exp(-(h0-651.0)*(h0-651.0)/4900.0);
            float legLight = exp(-(h0-567.0)*(h0-567.0)/1600.0);
            float panel = exp(-(x-59.0)*(x-59.0)/1600.0);
            float rearLight = (0.28+0.60*panel)*seatLight + 0.74*panel*legLight;
            rearLight += 0.34*exp(-(x-50.0)*(x-50.0)/660.0-(h0-643.0)*(h0-643.0)/900.0);
            rearLight += 0.53*panel*exp(-(h0-615.0)*(h0-615.0)/230.0);
            rearLight -= 0.38*exp(-(h0-492.0)*(h0-492.0)/3100.0);
            float backShade = (1.0+rearLight+0.51*returnFold-0.54*underFold)
                            * (1.0-0.71*valley)*(1.0-0.28*underSeat)-1.0;
            // Two tapered shadows at the fly. Lift the light on the outer
            // thigh so the folds end before reaching the side seam.
            float pull = h0-622.0-0.28*x;
            float crease = h0-604.5-0.13*x;
            float inside = exp(-x*x/3150.0);
            float frontShade = 0.36*panel*exp(-(h0-582.0)*(h0-582.0)/2200.0);
            frontShade -= 0.21*inside*exp(-(h0-654.0)*(h0-654.0)/870.0);
            frontShade -= inside*(0.74*exp(-pull*pull/56.0)+0.81*exp(-crease*crease/34.0));
            frontShade -= 0.25*exp(-pull*pull/48.0-(x-41.0)*(x-41.0)/410.0);
            float rim = pull+12.0;
            frontShade += 0.47*exp(-rim*rim/46.0-(x-39.0)*(x-39.0)/1000.0);
            float contact = (1.0-smoothstep(555.0,612.0,h0))*0.35*(1.0-smoothstep(10.0,32.0,x));
            float seamShade = (1.0-smoothstep(599.0,620.0,h0))*smoothstep(557.0,593.0,h0)
                            * (1.0-smoothstep(0.0,18.0,x));
            float light = 1.0 + rear*backShade + front*frontShade - contact;
            // Follow the wash in the atlas. Taper the light along the leg and
            // around the side seams, keeping some reflected light at the inseam.
            float innerLeg = 1.0-smoothstep(0.0,54.0,x);
            float top = 590.0 + 5.0*innerLeg + 8.0*max(0.0,-sn);
            float thigh = smoothstep(432.0,490.0+30.0*sn*sn,h0)
                        * (1.0-smoothstep(530.0+16.0*innerLeg,top,h0))
                        * smoothstep(0.0,mix(0.88,0.24,innerLeg),-cs);
            float shaded = mix(1.0,light*(1.0-0.39*seamShade),stand*envelope);
            _surface.diffuse.rgb *= mix(shaded,1.36+0.36*innerLeg,stand*thigh);
        }
        """

    /// Tangent-space RGB contains signed slopes. Retag the bytes as linear
    /// data, without an sRGB transform. Keep one lazy image per UV atlas.
    private static func relief(_ name: String) -> CGImage? {
        guard let space = CGColorSpace(name:CGColorSpace.linearSRGB) else { return nil }
        return OutfitPainter.image(folder.appendingPathComponent(name + "-normal.png"))?.copy(colorSpace:space)
    }
    private static let cottonRelief = relief("cotton")
    private static let ivoryRelief = relief("ivory")
    private static let fleeceRelief = relief("fleece")
    private static let denimRelief = relief("denim")
    private static let courtRelief = relief("court-shoes")

    private static func material(_ finish: String) -> SCNMaterial {
        let m = SCNMaterial()
        m.name = finish
        m.lightingModel = .blinn
        m.isDoubleSided = true
        func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
            NSColor(srgbRed:r/255,green:g/255,blue:b/255,alpha:1)
        }
        func cloth(_ atlas: String, _ normal: CGImage?) {
            m.diffuse.contents = OutfitPainter.bundledImage(folder.appendingPathComponent(atlas))
            m.normal.contents = normal
            for map in [m.diffuse,m.normal] {
                map.mipFilter = .linear
                map.maxAnisotropy = 16
            }
        }
        switch finish {
        case "sneakers":
            cloth("sneakers.jpg",nil)
            m.specular.contents = color(29,29,30)
            m.shininess = 0.12
        case "court":
            cloth("court-shoes.jpg",courtRelief)
            m.specular.contents = color(38,38,40)
            m.shininess = 0.16
        case "laceTag":
            cloth("court-shoes.jpg",courtRelief)
            m.specular.contents = color(190,186,182)
            m.shininess = 0.42
        case "ivory", "fleece":
            cloth(finish + ".png",finish == "ivory" ? ivoryRelief : fleeceRelief)
            m.specular.contents = color(27,25,24)
            m.shininess = 0.045
            m.shaderModifiers = [.surface:cottonFinish]
        case "drawcord": m.diffuse.contents = color(183,191,213)
        case "cordEye": m.diffuse.contents = color(107,120,149)
        case "tip": m.diffuse.contents = color(199,200,214)
        case "denim", "loops":
            cloth("denim.jpg",denimRelief)
            m.specular.contents = color(44,48,56)
            m.shininess = 0.08
        case "button", "buttonEdge":
            m.diffuse.contents = finish == "button" ? color(174,152,136) : color(119,94,74)
            m.specular.contents = color(249,235,208)
            m.shininess = 0.36
            m.shaderModifiers = [.surface: """
                #pragma body
                float3 r = reflect(-normalize(_surface.view), normalize(_surface.normal));
                float sheen = 1.0 - smoothstep(0.0, 0.55, abs(r.x + r.y - 0.35));
                _surface.emission.rgb += float3(0.19,0.17,0.15) * sheen;
                """]
        case "cotton", "binding", "armhole", "thread":
            cloth("cotton.jpg",cottonRelief)
            m.diffuse.wrapS = .repeat
            m.normal.wrapS = .repeat
            m.specular.contents = color(30,30,32)
            m.shininess = 0.04
            m.shaderModifiers = [.surface:jerseyFinish,.fragment:jerseyTone]
        case "fray":
            // Short loose yarns on the raw cuff: uneven tufts with a few longer ends.
            m.diffuse.contents = color(244,244,247)
            m.blendMode = .alpha
            m.writesToDepthBuffer = false
            m.shaderModifiers = [.surface:"#pragma body\n" + jerseyLight,.fragment:"""
                #pragma transparent
                #pragma body
                float2 yarn = _surface.diffuseTexcoord;
                float edge = 0.0;
                float grow = 0.55;
                float rate = 0.35;
                float near = fwidth(yarn.x);
                for (int k = 0; k < 4; k++) {
                    // Value noise, each octave dropped before its tufts are finer than a pixel.
                    float at = yarn.x*rate + float(k)*17.3;
                    float cell = floor(at), f = at - cell;
                    float a = fract(sin(cell*12.9898)*43758.5453), b = fract(sin((cell + 1.0)*12.9898)*43758.5453);
                    float n = mix(a, b, f*f*(3.0 - 2.0*f));
                    edge += grow*mix(n, 0.5, smoothstep(0.35, 0.9, near*rate));
                    rate *= 2.3;
                    grow *= 0.62;
                }
                // Mostly a ragged rim. Where several tufts coincide an end hangs lower.
                float reach = 0.10 + 1.35*pow(clamp(edge/1.25, 0.0, 1.0), 2.6);
                float soft = max(fwidth(yarn.y)*0.7, 0.05);
                float cover = 1.0 - smoothstep(reach - soft, reach + soft, yarn.y);
                \(jerseyTone)
                _output.color = float4(_output.color.rgb*cover, cover);
                """]
        case "sock": m.diffuse.contents = color(231,228,225)
        case "midriff", "waistExtension":
            // Map a soft radial shadow to the indentation in the mesh. A continuous
            // ramp avoids hard triangle boundaries when the studio zooms in.
            let space = CGColorSpace(name:CGColorSpace.sRGB)!
            let skin = color(233,190,168)
            let colors = [color(144,88,71),color(174,116,97),color(224,174,151),skin].map(\.cgColor)
            if let gradient = CGGradient(colorsSpace:space,colors:colors as CFArray,locations:[0,0.24,0.60,1]),
               let ctx = CGContext(data:nil,width:1024,height:256,bitsPerComponent:8,bytesPerRow:0,
                                   space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.translateBy(x:512,y:128)
                ctx.scaleBy(x:11.2,y:15.5)
                ctx.drawRadialGradient(gradient,startCenter:.zero,startRadius:0,endCenter:.zero,endRadius:1,
                                       options:.drawsAfterEndLocation)
                m.diffuse.contents = ctx.makeImage()
                m.diffuse.mipFilter = .linear
            } else { m.diffuse.contents = skin }
            m.shaderModifiers = [.surface:waistShadow(denim:false)]
        case "patent":
            m.diffuse.contents = color(23,12,17)
            m.specular.contents = color(154,153,159)
            m.shininess = 0.69
            // Two broad softbox reflections sweep over the curved patent upper
            // as the foot turns. Leave the welt and rubber outsole matte.
            m.shaderModifiers = [.surface: """
                #pragma body
                float3 r = reflect(-normalize(_surface.view), normalize(_surface.normal));
                float left = (1.0 - smoothstep(0.12, 0.22, abs(r.x + 0.54)))
                           * (1.0 - smoothstep(0.22, 0.36, abs(r.y - 0.39)));
                float top = (1.0 - smoothstep(0.035, 0.10, abs(r.y - 0.73)))
                          * (1.0 - smoothstep(0.38, 0.56, abs(r.x - 0.08)));
                float right = (1.0 - smoothstep(0.07, 0.23, abs(r.x - 0.62)))
                            * (1.0 - smoothstep(0.10, 0.32, abs(r.y - 0.38)));
                float gloss = (left * 0.30 + top * 0.22 + right * 0.18) * smoothstep(-0.16, 0.18, r.z);
                _surface.emission.rgb += float3(0.91, 0.92, 1.0) * gloss;
                """]
        case "piping": m.diffuse.contents = color(59,49,51)
        case "rubber":
            m.diffuse.contents = color(39,38,42)
            m.shaderModifiers = [.surface:"""
                #pragma body
                float edge = 1.0 - abs(dot(normalize(_surface.normal),normalize(_surface.view)));
                _surface.diffuse.rgb *= 0.90 + 0.37*edge*edge;
                """]
        case "welt": m.diffuse.contents = color(29,28,33)
        case "edge": m.diffuse.contents = color(48,47,51)
        case "lining": m.diffuse.contents = color(35,29,29)
        case "stitch": m.diffuse.contents = color(100,84,86)
        case "eyelet": m.diffuse.contents = color(95,89,84)
        case "silver":
            m.diffuse.contents = color(179,173,164)
            m.specular.contents = NSColor.white
            m.shininess = 0.55
            m.shaderModifiers = [.surface: """
                #pragma body
                float3 r = reflect(-normalize(_surface.view), normalize(_surface.normal));
                float band = smoothstep(-0.22, 0.23, r.y) * (1.0 - smoothstep(0.64, 0.95, r.y));
                _surface.diffuse.rgb *= 0.26 + 0.55 * band;
                _surface.emission.rgb += float3(0.68, 0.66, 0.62) * band;
                """]
        case "sole": m.diffuse.contents = color(15,14,17)
        case "vestRib":
            m.diffuse.contents = color(184,147,128)
            m.shaderModifiers = [.surface:"""
                #pragma body
                float2 uv = _surface.diffuseTexcoord;
                float phase = uv.x * 116.0;
                float aa = 1.0 - smoothstep(0.20, 0.62, fwidth(phase));
                float angle = phase * 6.283185;
                float loop = cos(angle);
                float slope = -sin(angle);
                // 3D normal tilt along the 1x1 knit wales so directional light catches the ribbing.
                float3 N = normalize(_surface.normal);
                float3 dp1 = dfdx(_surface.position), dp2 = dfdy(_surface.position);
                float2 du1 = dfdx(uv), du2 = dfdy(uv);
                float3 T = cross(dp2, N) * du1.x + cross(N, dp1) * du2.x;
                float lt = length(T);
                if (lt > 1e-12) {
                    _surface.normal = normalize(N + (T / lt) * (0.22 * aa * slope));
                }
                float course = 0.5 + 0.5 * cos(uv.y * 54.0 + 0.35 * loop);
                float ribs = 1.0 + aa * (0.068 * loop - 0.038 * cos(angle * 2.0) + 0.018 * (course - 0.5));
                // Soft knit fuzz at grazing angles + subtle seam shade where the bloused vest meets the rib.
                float facing = abs(dot(normalize(_surface.view), normalize(_surface.normal)));
                float fuzz = (1.0 - facing) * (1.0 - facing);
                float topSeam = 1.0 - 0.14 * smoothstep(0.84, 1.0, uv.y);
                float bottomTurn = 1.0 - 0.12 * (1.0 - smoothstep(0.0, 0.14, uv.y));
                _surface.diffuse.rgb *= ribs * topSeam * bottomTurn;
                _surface.diffuse.rgb += float3(0.024, 0.018, 0.015) * fuzz;
                """]
        case "sockRib":
            m.diffuse.contents = color(236,234,232)
            m.shaderModifiers = [.surface:"""
                #pragma body
                float2 uv = _surface.diffuseTexcoord;
                float phase = uv.x * 46.0;
                float aa = 1.0 - smoothstep(0.22, 0.62, fwidth(phase));
                float rib = cos(phase * 6.283185);
                float cuff = smoothstep(0.45, 0.85, uv.y);
                float facing = abs(dot(normalize(_surface.view), normalize(_surface.normal)));
                float fuzz = (1.0 - facing) * (1.0 - facing);
                _surface.diffuse.rgb *= 1.0 + aa * (0.036 + 0.028 * cuff) * rib;
                _surface.diffuse.rgb += float3(0.02, 0.02, 0.02) * fuzz;
                """]
        case "topline":
            m.diffuse.contents = color(82,34,21)
            m.specular.contents = color(38,30,27)
            m.shininess = 0.14
        case "ankle":
            // Same skin as the leg it is grafted on. The bones flush slightly, and the
            // hollows beside the tendon stay in soft shade.
            m.diffuse.contents = color(238,194,170)
            m.specular.contents = NSColor(calibratedWhite:0.055,alpha:1)
            m.shaderModifiers = [.surface:"""
                #pragma body
                float2 at = _surface.diffuseTexcoord;
                float2 outer = (at - float2(0.286,0.388)) / float2(0.062,0.080);
                float2 inner = (at - float2(0.778,0.440)) / float2(0.068,0.085);
                float bone = exp(-dot(outer,outer)) + exp(-dot(inner,inner));
                float2 left = (at - float2(0.386,0.48)) / float2(0.045,0.20);
                float2 right = (at - float2(0.614,0.48)) / float2(0.045,0.20);
                float hollow = exp(-dot(left,left)) + exp(-dot(right,right));
                _surface.diffuse.rgb *= 1.0 - bone*float3(0.004,0.050,0.052) - hollow*float3(0.035,0.066,0.070);
                """]
        case "bareLeg":
            m.diffuse.contents = color(238,194,170)
            m.specular.contents = NSColor(calibratedWhite:0.055,alpha:1)
        case "waistband":
            m.diffuse.contents = color(74,65,58)
            m.shaderModifiers = [.surface:woolFinish(waist:true)]
        default: m.diffuse.contents = color(233,190,168)
        }
        return m
    }

    static func woolFinish(waist: Bool) -> String {
        let scale = waist ? "float2(380.0,120.0)" : "float2(1150.0,1150.0)"
        return """
        #pragma body
        float2 yarn = _surface.diffuseTexcoord * \(scale);
        float diag = yarn.x + yarn.y * 0.92;
        float aa = 1.0 - smoothstep(0.22,0.55,max(fwidth(diag),max(fwidth(yarn.x),fwidth(yarn.y))));
        float twill = aa * (0.065*sin(diag*6.283185) + 0.022*cos(yarn.x*6.283185)*cos(yarn.y*6.283185));
        float facing = abs(dot(normalize(_surface.view),normalize(_surface.normal)));
        float nap = (1.0-facing)*(1.0-facing);
        _surface.diffuse.rgb *= 1.0 + twill;
        _surface.diffuse.rgb += float3(0.013,0.012,0.011)*nap;
        """
    }

    private static let cottonFinish = """
        #pragma body
        float facing = abs(dot(normalize(_surface.normal),normalize(_surface.view)));
        float nap = 0.020*(1.0-facing)*(1.0-facing);
        _surface.emission.rgb += _surface.diffuse.rgb * (0.19+nap);
        _surface.diffuse.rgb *= 0.80;
        """

    /// Fold shadows on white cotton are soft but still read, so let less fill light into them.
    private static let jerseyLight = """
        float facing = abs(dot(normalize(_surface.normal),normalize(_surface.view)));
        _surface.ambientOcclusion *= 0.80;
        _surface.emission.rgb += _surface.diffuse.rgb * (0.045 + 0.02*(1.0-facing)*(1.0-facing));
        """
    /// The key light would bleach a shoulder and leave the chest grey. Ease the lit end into
    /// white so both keep their weave, mute the tint of the lamps and cool the shadows a little.
    private static let jerseyTone = """
        float3 cotton = max(_output.color.rgb, float3(0.0));
        float value = 1.47*dot(cotton, float3(0.3,0.5,0.2));
        float eased = 0.972*value/pow(1.0 + pow(value, 5.0), 0.2);
        // A slightly warm lamp should not yellow white cotton. A sunset should still reach it.
        float3 lamp = cotton/max(value/1.47, 0.0001);
        float tinted = smoothstep(0.10, 0.45, max(lamp.r, max(lamp.g, lamp.b)) - min(lamp.r, min(lamp.g, lamp.b)));
        cotton = mix(float3(eased), lamp*eased, 0.30 + 0.38*tinted);
        // The curve above would flatten the folds drawn in the atlas. Lay them in again after it.
        float3 hollow = clamp(_surface.diffuse.rgb/float3(0.93,0.93,0.95), 0.0, 1.0);
        cotton *= pow(hollow, float3(0.54));
        _output.color.rgb = cotton*mix(float3(0.992,0.975,1.030), float3(1.0), smoothstep(0.50, 0.90, eased));
        """
    /// Inside a sleeve, a hem or a tucked fold only little light arrives. The charts tell the two
    /// sides of the cloth apart: dP/du x dP/dv points outwards on the body and on one sleeve, and
    /// inwards on the other, which is its mirror image.
    private static let jerseyFinish = """
        #pragma body
        float2 chart = _surface.diffuseTexcoord;
        float3 px = dfdx(_surface.position), py = dfdy(_surface.position);
        float2 cx = dfdx(chart), cy = dfdy(chart);
        float turn = (cx.x*cy.y - cx.y*cy.x)/max(length(cx)*length(cy), 1e-12);
        float mirror = chart.y > 0.69 && chart.x < 0.5 ? -1.0 : 1.0;
        float3 plane = cross(px,py);
        float side = dot(plane, _surface.view)/max(length(plane), 1e-12)*turn*mirror;
        // Edge pixels have unreliable slopes. Only a surface that clearly faces away counts.
        float inner = smoothstep(0.06, 0.30, -side);
        _surface.ambientOcclusion *= 1.0 - 0.20*inner;
        _surface.diffuse.rgb *= mix(float3(1.0), float3(0.78,0.77,0.80), inner);
        // Follow the grain of the jersey. Long front folds hang from the
        // chest, while the rear pulls diagonally from the two armholes.
        if (chart.y < 0.51) {
            float a = chart.x*6.283185;
            float x = sin(a), z = cos(a);
            float h = max(0.0,chart.y-0.02);
            float drop = 1.0-smoothstep(0.10,0.51,chart.y);
            float centre = x-0.117-0.11*h;
            float flank = x-0.79+0.16*h;
            float left = x+0.71+0.24*h;
            float small = x+0.35-0.20*h;
            float front = 0.256*exp(-centre*centre/0.026)+0.12*exp(-flank*flank/0.016);
            front += (0.25*exp(-left*left/0.006)+0.185*exp(-small*small/0.009))*(1.0-smoothstep(0.06,0.34,h));
            float pull = h - 0.38*z;
            float underarm = smoothstep(0.08,0.40,z)*(1.0-smoothstep(0.68,0.99,z));
            front += underarm*(0.13*exp(-pull*pull/0.0026)-0.12*exp(-(pull-0.081)*(pull-0.081)/0.0018));
            // Soften the deep baked fold on the back. Light returns on
            // the ridge on either side instead of ending in a dark stripe.
            float bias = x+0.076+1.31*h;
            float edge = abs(x)-0.58-1.03*h;
            float back = -0.112*exp(-bias*bias/0.042) + 0.055*exp(-edge*edge/0.015);
            back += 0.10*exp(-(bias+0.205)*(bias+0.205)/0.044);
            float shade = mix(back-0.090,front-0.15,smoothstep(-0.25,0.50,z));
            float shoulder = x - (z > 0.0 ? 0.72 : -0.76);
            float under = smoothstep(0.12,0.32,h)*(1.0-smoothstep(0.33,0.48,h));
            under *= smoothstep(0.0,0.42,abs(z));
            _surface.diffuse.rgb *= 1.0-drop*shade-0.138*under*exp(-shoulder*shoulder/0.055);
        } else if (chart.y > 0.69) {
            float seam = chart.y-0.719;
            _surface.diffuse.rgb *= 1.0-0.12*exp(-seam*seam/0.000011);
        }
        """ + "\n" + jerseyLight

    // Keep the hem shadow for either outfit. Cast a soft shadow along the
    // jeans waistband or the pleated skirt waistband right below the bare midriff.
    private static func waistShadow(denim: Bool) -> String {
        let rimExpr = denim
            ? "750.0 - 4.0*c - 3.0*front*front*front + 0.6*sin(3.0*a + 0.5)"
            : "711.0"
        let rimStrength = denim ? "0.21" : "0.15"
        return """
        #pragma body
        float2 uv = _surface.diffuseTexcoord;
        float a = (uv.x - 0.5) * 6.283185;
        float c = cos(a), front = max(c, 0.0);
        float y = 766.0 + (uv.y - 0.5) * 128.0;
        float rim = \(rimExpr);
        float hem = 789.0 + 1.2*c - 4.0*min(c,0.0)*min(c,0.0);
        float shade = 0.22 * smoothstep(hem-10.0, hem+2.0, y);
        shade += \(rimStrength) * (1.0 - smoothstep(0.0, 6.0, abs(y - rim)));
        _surface.diffuse.rgb *= 1.0 - shade;
        """
    }

    /// Adapt exposed panels across all mix-and-match combinations, keeping cached
    /// fits intact. A tucked vest exposes the original waistband and fastenings.
    static func layer(_ garments: [GarmentLibrary.Dressed], on body: GarmentBody, uniformTop: Bool,
                      shoe: WardrobeItem?) -> [GarmentLibrary.Dressed] {
        let pants = garments.contains { isTrousers($0.item) }
        let longTee = garments.contains { $0.item == loungeTee }
        let hasSocks = garments.contains { $0.item == socks }
        let hasBareLegs = garments.contains { $0.item == bareLegs }
        let wearingSocks = hasSocks || (!pants && !hasBareLegs)
        // The slouched school socks go down into the shoe by themselves.
        let foot = pants || hasBareLegs ? foot(for:shoe,on:body) : nil
        let ankles = foot != nil
        var layers = garments.map { garment -> GarmentLibrary.Dressed in
            if !pants && isTee(garment.item) {
                var fit = garment.fit
                if longTee, let cloth = fit.parts.first(where: { $0.material.name == "ivory" }),
                   let rest = try? Data(contentsOf:folder.appendingPathComponent("lounge-skirt.bin"),options:.mappedIfSafe) {
                    // Let down the front tuck to meet the lower skirt waist.
                    rest.withUnsafeBytes { bytes in
                        for row in bytes.bindMemory(to:SIMD4<Float>.self) {
                            guard let i=Int(exactly:row.x), fit.positions.indices.contains(i) else { continue }
                            fit.positions[i] = SIMD3(row.y,row.z,row.w)
                        }
                        // The hidden return faced into the waistband. Its normals
                        // must face outwards again when that panel hangs loose.
                        let normals = faceNormals(fit.positions, cloth.triangles)
                        for row in bytes.bindMemory(to:SIMD4<Float>.self) {
                            guard let i=Int(exactly:row.x), normals.indices.contains(i), normals[i] != .zero else { continue }
                            fit.normals[i] = normals[i]
                        }
                    }
                }
                // Blender cut this panel from the same faces the tee masks.
                // The lower edge has the original skirt's four weights. Only the
                // concealed upper lip follows the tee's rigid midriff.
                if !garments.contains(where: { $0.fit.hidesLining }),
                   let panel = readPattern(folder.appendingPathComponent("school-waist.mesh"),on:body,trousers:false) {
                    fit.parts.removeAll { $0.material.name == "waistband" }
                    let offset = UInt32(fit.positions.count)
                    fit.positions += panel.positions
                    fit.normals += panel.normals
                    fit.uvs += panel.uvs
                    fit.joints += panel.joints
                    fit.weights += panel.weights
                    for part in panel.parts {
                        fit.parts.append(.init(triangles:part.triangles.map { $0+offset },material:part.material))
                    }
                }
                var materials = garment.materials
                if let body = fit.parts.first(where: { $0.material.name == "midriff" })?.material,
                   let shaded = body.copy() as? SCNMaterial {
                    shaded.shaderModifiers = [.surface:waistShadow(denim:false)]
                    materials[ObjectIdentifier(body)] = shaded
                }
                return .init(item:garment.item,fit:fit,materials:materials)
            }
            if pants && isTee(garment.item) {
                var fit = garment.fit
                fit.parts.removeAll { $0.material.name == "waistExtension" || $0.material.name == "waistband"
                    || (longTee && $0.material.name == "midriff") }
                let skin = fit.parts.first(where: { $0.material.name == "midriff" })
                if let skin, garments.contains(where: { $0.item == jeans }) {
                    shiftWaist(&fit.positions,&fit.normals,indices:Set(skin.triangles).lazy.map(Int.init))
                }
                var materials = garment.materials
                if let body = skin?.material, let shaded = body.copy() as? SCNMaterial {
                    shaded.shaderModifiers = [.surface:waistShadow(denim:true)]
                    materials[ObjectIdentifier(body)] = shaded
                }
                return .init(item:garment.item,fit:fit,materials:materials)
            }
            if isTrousers(garment.item) {
                var fit = garment.fit
                if hasSocks || ankles {
                    // Socks replace the bare ankles inside cropped jeans, preventing Z-fighting.
                    fit.parts.removeAll { $0.material.name == "skin" }
                }
                var materials = garment.materials
                if (longTee || uniformTop), let cloth = fit.parts.first(where: { $0.material.name == "fleece" })?.material,
                   let shaded = cloth.copy() as? SCNMaterial {
                    let contact = uniformTop ? vestContact : """
                    float2 panel = _surface.diffuseTexcoord;
                    float front = max(0.0,cos(12.56637*panel.x));
                    float hem = 680.0 + 69.0*pow(front,3.4);
                    float gap = hem - (750.0 - 635.0*panel.y);
                    _surface.diffuse.rgb *= 0.73 + 0.27*smoothstep(-4.0,14.0,gap);
                    """
                    shaded.shaderModifiers = [.surface:cottonFinish + contact]
                    materials[ObjectIdentifier(cloth)] = shaded
                }
                return .init(item:garment.item,fit:fit,materials:materials)
            }
            if garment.item == bareLegs && pants {
                var fit = garment.fit
                fit.parts.removeAll()
                return .init(item:bareLegs,fit:fit,materials:garment.materials)
            }
            if garment.item == bareLegs && ankles {
                var fit = garment.fit
                for i in fit.parts.indices {
                    let all = fit.parts[i].triangles
                    fit.parts[i].triangles = stride(from:0,to:all.count,by:3).flatMap { t -> ArraySlice<UInt32> in
                        let face = all[t..<t+3]
                        return face.contains { fit.positions[Int($0)].y < 0.1541 } ? [] : face
                    }
                }
                return .init(item:bareLegs,fit:fit,materials:garment.materials)
            }
            if garment.item == socks && (!pants || ankles) {
                var fit = garment.fit
                fit.parts.removeAll()
                return .init(item:socks,fit:fit,materials:garment.materials)
            }
            if garment.item == maryJanes, ankles {
                // The fitted foot runs from the shin to the instep in one piece.
                var fit = garment.fit
                fit.parts.removeAll { $0.material.name == "instep" }
                return .init(item:maryJanes,fit:fit,materials:garment.materials)
            }
            if garment.item == maryJanes, wearingSocks,
               let instep = garment.fit.parts.first(where: { $0.material.name == "instep" }) {
                var materials = garment.materials
                materials[ObjectIdentifier(instep.material)] = material("sock")
                return .init(item:maryJanes,fit:garment.fit,materials:materials)
            }
            return garment
        }
        if var form = foot, !form.parts.isEmpty {
            if pants {
                // Stop just inside the cuff, where crossing legs press the cloth together.
                let all = form.parts[0].triangles
                form.parts[0].triangles = stride(from:0,to:all.count,by:3).flatMap { t -> ArraySlice<UInt32> in
                    let face = all[t..<t+3]
                    return face.contains { form.positions[Int($0)].y > 0.132 } ? [] : face
                }
            }
            if wearingSocks { form.parts[0].material = material("sockRib") }
            layers.append(.init(item:feet,fit:form,materials:[:]))
        }
        return layers
    }

    static func fit(_ item: WardrobeItem, on body: GarmentBody) -> GarmentFit? {
        guard let url = item.file(item.spec.mesh),
              var fit = readPattern(url,on:body,trousers:isTrousers(item.id)) else { return nil }
        if item.id == tee, let waist = body.boneNames.firstIndex(of:"mixamorig:Spine"),
           let chest = body.boneNames.firstIndex(of:"mixamorig:Spine1") {
            fitCroppedTee(&fit,waist:UInt16(waist),chest:UInt16(chest))
        }
        return fit
    }

    /// The body, binding and two stitch rows share a cut. Leave the separate
    /// waist panel, skin and the seams around the neck and armholes intact.
    private static func fitCroppedTee(_ fit: inout GarmentFit, waist: UInt16, chest: UInt16) {
        let panels = fit.parts.filter { ["cotton","binding","thread","fray"].contains($0.material.name ?? "") }
        let triangles = panels.flatMap(\.triangles)
        let fringe = Set(panels.first { $0.material.name == "fray" }?.triangles ?? [])
        let before = faceNormals(fit.positions,triangles)
        for id in Set(triangles) {
            let i = Int(id), p = fit.positions[i]
            if fit.uvs[i].y > 0.69 || fringe.contains(id) {
                // Along and across the arm in the rest pose (tailor.py).
                // Extend the underarm edge of the sleeve more than its cap.
                let axis = SIMD2<Float>(0.83,-0.56)
                let delta = SIMD2(abs(p.x)-0.064,p.y-0.925)
                let along = simd_dot(axis,delta)
                let outer = simd_dot(SIMD2(-axis.y,axis.x),delta)
                let cuff = simd_smoothstep(Float(0.034),0.062,along)
                let roll = fringe.contains(id) ? 0.0007*fit.uvs[i].y : 0
                let length = 0.002 + 0.010*(1-simd_smoothstep(Float(-0.023),0.033,outer))
                let shift = cuff*(length-roll-0.45*max(0,along-0.065))
                fit.positions[i] += SIMD3(p.x < 0 ? -axis.x : axis.x,axis.y,0)*shift
                continue
            }
            guard p.y < 0.881 else { continue }
            let pull = 1 - simd_smoothstep(Float(0.801),0.881,p.y)
            let fall = 1 - simd_smoothstep(Float(0.844),0.881,p.y)
            let back = max(0, -p.z/0.062)
            let side = abs(p.x)/0.073
            fit.positions[i].x *= 1 - 0.020*pull
            fit.positions[i].z *= 1 - (p.z > 0 ? 0.075*pull + 0.076*fall : 0.125*pull)
            fit.positions[i].y -= (0.002 + 0.005*back*back - 0.002*side*side)*pull
            // A bias fold falls from under the arm into the side seam.
            // Roll its two lips into the jersey before recalculating normals.
            let angle = fit.uvs[i].x * (2 * Float.pi)
            let facing = cos(angle)
            if facing > 0 {
                let d = fit.uvs[i].y - 0.02 - 0.38*facing
                let amount = simd_smoothstep(Float(0.08),0.40,facing)*(1-simd_smoothstep(Float(0.68),0.99,facing))
                let fold = 0.0019*amount*(0.58*exp(-(d-0.077)*(d-0.077)/0.002)-exp(-d*d/0.0026))
                fit.positions[i] += SIMD3(sin(angle),0,facing)*fold*pull
            }
            // The deepest folds on the inside of the binding still need a few
            // millimetres of clearance over the 792 mm waist ring in tailor.py.
            let radial = SIMD2(fit.positions[i].x,fit.positions[i].z+0.002)
            let radius = simd_length(radial/SIMD2(0.062,0.043))
            let ease = 0.75*max(0,1.14-radius)*(1-simd_smoothstep(Float(0.799),0.822,p.y))
            fit.positions[i].x += radial.x*ease
            fit.positions[i].z += radial.y*ease
            // Share the waist's motion near the turned edge. Keep the four
            // directional springs active, with less travel at the narrowest ring.
            let follow = 0.90 * (1 - simd_smoothstep(Float(0.809),0.831,p.y))
            guard follow > 0, let upper = (0..<4).first(where: { fit.joints[i][$0] == chest }) else { continue }
            // Match the waist panel's Spine to Spine1 interpolation (tailor.py).
            // Fold the least influence into Spine1 to stay within four weights.
            let blend = simd_smoothstep(Float(0.784),0.831,fit.positions[i].y)
            var w = fit.weights[i]*(1-follow)
            var slot = upper == 0 ? 1 : 0
            for k in 0..<4 where k != upper && w[k] < w[slot] { slot = k }
            w[upper] += w[slot]+follow*blend
            w[slot] = follow*(1-blend)
            fit.joints[i][slot] = waist
            fit.weights[i] = w
        }
        updateNormals(&fit.normals,from:before,to:faceNormals(fit.positions,triangles))
    }

    private static func readPattern(_ url: URL, on body: GarmentBody, trousers: Bool) -> GarmentFit? {
        guard body.key == "builtin", let data = try? Data(contentsOf:url),
              let pattern = try? PropertyListDecoder().decode(Pattern.self,from:data),
              pattern.faceCount == body.parts.first?.geometry.elements.first?.primitiveCount,
              pattern.hidden.count == (pattern.faceCount+7)/8 else { return nil }
        let map = pattern.bones.compactMap { name in
            body.boneNames.firstIndex { $0 == "mixamorig:"+name || $0 == name }.map(UInt16.init)
        }
        let count = pattern.vertices.count/32
        guard map.count == pattern.bones.count, pattern.joints.count == count*8,
              pattern.weights.count == count*16, count > 0 else { return nil }
        let vertices = pattern.vertices.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
        var joints = pattern.joints.withUnsafeBytes { Array($0.bindMemory(to:SIMD4<UInt16>.self)) }
        for v in joints.indices {
            for k in 0..<4 {
                let index = Int(joints[v][k])
                guard map.indices.contains(index) else { return nil }
                joints[v][k] = map[index]
            }
        }
        let parts = pattern.parts.map { panel in
            GarmentMesh.Part(triangles:panel.indices.withUnsafeBytes { Array($0.bindMemory(to:UInt32.self)) },
                             material:material(panel.finish))
        }
        var hidden = IndexSet()
        for t in 0..<pattern.faceCount where pattern.hidden[t/8] & (1 << (t%8)) != 0 { hidden.insert(t) }
        let rows = stride(from:0,to:count*8,by:8)
        var positions = rows.map { SIMD3(vertices[$0],vertices[$0+1],vertices[$0+2]) }
        var normals = rows.map { SIMD3(vertices[$0+3],vertices[$0+4],vertices[$0+5]) }
        let uvs = rows.map { SIMD2(vertices[$0+6],vertices[$0+7]) }
        if trousers, let denim = parts.first(where: { $0.material.name == "denim" }) {
            liftSeat(&positions,&normals,uvs:uvs,triangles:denim.triangles)
        }
        return GarmentFit(positions:positions,normals:normals,
                          uvs:uvs,parts:parts,joints:joints,
                          weights:pattern.weights.withUnsafeBytes { Array($0.bindMemory(to:SIMD4<Float>.self)) },
                          anchors:[],hidden:[0:hidden],covers:[:],hidesLining:trousers,follow:.limbs,weightSource:.own)
    }

    /// Rise and depth in metres for upright jeans. Use only lateral position and
    /// chart coordinates so DenimPose can remove this offset exactly at flexion.
    static func standingOffset(x: Float, uv: SIMD2<Float>, fitted: Bool = false) -> SIMD3<Float> {
        let h = 750 - 635*uv.y
        guard h > 375, h < 722 else { return .zero }
        let column = ((uv.x*1024).truncatingRemainder(dividingBy:512)-0.5)*64/511
        let turn = 32-abs(column-32)
        let rear = simd_smoothstep(Float(16),30,turn)
        func bell(_ centre: Float, _ width: Float) -> Float {
            let d = (h-centre)/width
            return exp(-d*d)
        }
        // The seat turns in below the pockets. Below that turn the thigh
        // stays nearly straight in profile before easing into the knee.
        let angle = column*Float.pi/32
        let side = sin(angle)
        let outer = max(0,side)
        let end = simd_smoothstep(Float(480),520,h)*(1-simd_smoothstep(Float(714),722,h))
        let hip = (2.15*bell(600,36) - 4.7*bell(671,37))*outer*outer*end
        let outseam = 1.1*simd_smoothstep(Float(375),460,h)*(1-simd_smoothstep(Float(534),595,h))
        let inseam = 1.25*bell(438,43)*simd_smoothstep(Float(375),415,h)*(1-simd_smoothstep(Float(510),540,h))
        let width = hip + side*(side > 0 ? outseam : inseam)
        // DenimPose reads the fitted mesh. Recover the same lateral distance
        // used for the depth and rise before adding the width above.
        let across = abs(x)*1000 - (fitted ? width : 0)
        let panel = simd_smoothstep(Float(0),34,across)
        let crown = 9.65*bell(629,26)*panel + 4.2*bell(610,17)
        let seam = 11.8*bell(618,31)*(1-panel)
        // Round the outer half of the panel towards the pocket corner.
        let shoulder = 12.8*bell(628,32)*simd_smoothstep(Float(32),68,across)
        let yoke = 5.6*bell(694,19) - 1.6*bell(676,16)
        let thigh = (6.7*bell(548,52) + 3.35*bell(592,17))*panel
        let front = (1-simd_smoothstep(Float(0),16,turn))*7.8*bell(596,85)
        // Lower the join of the two inseams, fading to zero at the side seams.
        let drop = 6.4*bell(610,55)*(1-simd_smoothstep(Float(24),84,across))
        let depth = (yoke + seam - crown - shoulder - thigh)*rear + front
        let facing = cos(angle)
        let legDepth = facing > 0
            ? 8.7*simd_smoothstep(Float(375),444,h)*(1-simd_smoothstep(Float(466),605,h))
            : 11.5*simd_smoothstep(Float(375),466,h)*(1-simd_smoothstep(Float(470),574,h))
        return SIMD3(x < 0 ? -width : width,-drop*end,depth*end + legDepth*facing)*0.001
    }

    /// Carry each horizontal section forward as a unit, including the belt
    /// hardware and the exposed waist. Fade out below the tee and above the seat.
    private struct WaistShift {
        let depth: Float
        let slope: Float

        init?(_ y: Float) {
            let centre: Float = 0.733, radius: Float = 0.048, travel: Float = 0.0111
            let t = 1 - abs(y-centre)/radius
            guard t > 0 else { return nil }
            depth = travel*t*t*(3-2*t)
            slope = travel*6*t*(1-t)/(y < centre ? radius : -radius)
        }

        // Inverse transpose for z' = z + depth(y), preserving split normals.
        func normal(_ n: SIMD3<Float>) -> SIMD3<Float> {
            simd_normalize(SIMD3(n.x,n.y-slope*n.z,n.z))
        }
    }

    private static func shiftWaist(_ positions: inout [SIMD3<Float>], _ normals: inout [SIMD3<Float>],
                                   indices: some Sequence<Int>) {
        for i in indices {
            guard let shift = WaistShift(positions[i].y) else { continue }
            positions[i].z += shift.depth
            normals[i] = shift.normal(normals[i])
        }
    }

    /// The base lift matches seat_offset in bake_hips.py. Apply the standing
    /// contour separately so seated and flexed poses retain their solved shape.
    private static func liftSeat(_ positions: inout [SIMD3<Float>], _ normals: inout [SIMD3<Float>],
                                 uvs: [SIMD2<Float>], triangles: [UInt32]) {
        func ease(_ lo: Float, _ hi: Float, _ t: Float) -> Float {
            let s = min(1,max(0,(t-lo)/(hi-lo))); return s*s*(3-2*s)
        }
        // Front-to-back extent of the cloth in 10 mm bands, in millimetres.
        var back = [Int:Float](), front = [Int:Float]()
        let cloth = Set(triangles).map(Int.init)
        for i in cloth {
            let p = positions[i]*1000, band = Int((p.y/10).rounded())
            back[band] = min(back[band] ?? p.z, p.z); front[band] = max(front[band] ?? p.z, p.z)
        }
        func offset(_ q: SIMD3<Float>) -> SIMD3<Float> {
            let p = q*1000, band = Int((p.y/10).rounded())
            guard p.y > 540, p.y < 745, let b = back[band], let f = front[band], f-b > 1 else { return .zero }
            let centre = (b+f)*0.5
            let rear = ease(0.15,1,(centre-p.z)/(centre-b))
            // Fullest over each cheek, still rounded across the centre seam, none at the side seams.
            let across = abs(p.x)
            let cheek = 0.62+0.38*ease(0,40,across)-ease(62,98,across)
            let swell = ease(605,655,p.y)*(1-ease(690,742,p.y))
            let tuck = ease(548,590,p.y)*(1-ease(608,636,p.y))
            let weight = rear*rear*max(0,cheek)
            return SIMD3(0,3.0*tuck,-10.0*swell)*weight/1000
        }
        let before = faceNormals(positions,triangles)
        for i in positions.indices { positions[i] += offset(positions[i]) }
        for i in cloth {
            positions[i] += standingOffset(x:positions[i].x,uv:uvs[i])
        }
        updateNormals(&normals,from:before,to:faceNormals(positions,triangles))
        shiftWaist(&positions,&normals,indices:positions.indices)
    }

    private static func updateNormals(_ normals: inout [SIMD3<Float>], from before: [SIMD3<Float>], to after: [SIMD3<Float>]) {
        // Add the change in curvature to the authored normals, keeping their hard seams.
        for i in normals.indices {
            let change = after[i]-before[i]
            guard simd_length_squared(change) > 0 else { continue }
            normals[i] = simd_normalize(normals[i]+change)
        }
    }

    /// Area-weighted vertex normals shared by coincident vertices, zero where no triangle uses a vertex.
    private static func faceNormals(_ positions: [SIMD3<Float>], _ triangles: [UInt32]) -> [SIMD3<Float>] {
        var key = [SIMD3<Int32>:SIMD3<Float>]()
        func id(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3<Int32>((p*1e5).rounded(.toNearestOrAwayFromZero)) }
        for t in stride(from:0,to:triangles.count-2,by:3) {
            let a = positions[Int(triangles[t])], b = positions[Int(triangles[t+1])], c = positions[Int(triangles[t+2])]
            let n = simd_cross(b-a,c-a)
            for p in [a,b,c] { key[id(p),default:.zero] += n }
        }
        let used = Set(triangles)
        return positions.indices.map { i in
            guard used.contains(UInt32(i)), let n = key[id(positions[i])], simd_length_squared(n) > 0 else { return .zero }
            return simd_normalize(n)
        }
    }

    /// Sample the turned lip of the actual trouser pattern, including the
    /// chair pose. The two half charts share their front and back columns.
    struct VestWaist {
        private var rim = [SIMD3<Float>](repeating: .zero, count: 64)
        private var tilt = [SIMD3<Float>](repeating: .zero, count: 64)

        init?(_ pants: GarmentLibrary.Dressed) {
            let fit = pants.fit
            let denim = pants.item == jeans
            guard let panel = fit.parts.first(where: { $0.material.name == (denim ? "denim" : "fleece") }),
                  let data = seatData(joggers: !denim, count: fit.positions.count) else { return nil }
            data.withUnsafeBytes { raw in
                let seat = raw.bindMemory(to: Float.self)
                for index in panel.triangles {
                    let i = Int(index), uv = fit.uvs[i]
                    guard uv.y < 0.0001 else { continue }
                    let u = uv.x * 1024 - (uv.x >= 0.5 ? 512 : 0)
                    let column = Int(((u - 0.5) * 64 / 511).rounded())
                    guard (0...32).contains(column) else { continue }
                    let k = uv.x >= 0.5 ? column : (64 - column) % 64
                    rim[k] = fit.positions[i]
                    tilt[k] = SIMD3(seat[i*6],seat[i*6+1],seat[i*6+2]) - rim[k]
                }
            }
            guard rim.allSatisfy({ $0.y > 0.73 && $0.y < 0.77 }) else { return nil }
        }

        private static func azimuth(_ p: SIMD3<Float>) -> Float {
            atan2(p.x / 0.078, (p.z + 0.005) / 0.056)
        }

        // The original rib rises 22 mm from the front to the back.
        private static func hemHeight(_ cosine: Float) -> Float {
            0.701 - 0.011*cosine
        }

        static func belowHem(_ p: SIMD3<Float>) -> Bool {
            guard p.y > 0.64, p.y < 0.712, abs(p.x) < 0.12 else { return false }
            return p.y < hemHeight(cos(azimuth(p))) - 0.0015
        }

        private func sample(_ p: SIMD3<Float>) -> (rim: SIMD3<Float>, tilt: SIMD3<Float>, angle: Float) {
            let angle = Self.azimuth(p)
            let u = angle * (32 / Float.pi) + 64
            let a = Int(u) % 64, b = (a + 1) % 64, t = u - floor(u)
            return (rim[a] + (rim[b]-rim[a])*t, tilt[a] + (tilt[b]-tilt[a])*t, angle)
        }

        // The middle of the rib turns into the belt. Release the cloth
        // across the front pockets, keeping the side seams and back loose.
        func tuck(_ p: SIMD3<Float>) -> (point: SIMD3<Float>, anchor: Float) {
            let (edge, _, a) = sample(p)
            let c = cos(a), s = sin(a)
            let d = p.y - (0.731 - 0.006*c)
            let roll = simd_smoothstep(Float(-0.009), 0.019, d)
            let free = simd_smoothstep(Float(0.014), 0.078, d)
            let ripple = 0.0016*sin(a*5+0.7) + 0.0011*cos(a*9-0.3)
            let height = edge.y + 0.70*d + ripple*roll
            let radial = SIMD3(s, Float(0), c)
            let relief = simd_dot(p - edge, radial) - 0.006
            // Less slack at the side seams. Let the front gather softly
            // over the fastening without making a shelf above the hips.
            let slack = 0.0078 + 0.0022*c*c
            let ease = -0.0065 + slack*roll + (0.08 + 0.28*roll)*max(-0.014,min(0.014,relief))
            var folded = edge + radial*(ease + roll*ripple)
            folded.y = height
            let tucked = folded + (p - folded)*free

            // Lift the rib to the lip before turning it out over each pocket.
            let rise = p.y - Self.hemHeight(c)
            let angle = abs(a - 0.018)
            let release = simd_smoothstep(Float(0.235), 0.60, angle)
            let crown = 0.010 * simd_smoothstep(Float(0.68), 0.95, c)
            let fall = 0.684 + (edge.y - 0.682)*pow(max(0,c), 2.45) + crown
            let hanging = fall + rise + ripple
            let lip = simd_smoothstep(Float(0.105), 0.315, angle)
            let opening = lip + (release-lip)*simd_smoothstep(Float(0), 0.069, rise)
            let fade = simd_smoothstep(Float(0.001), 0.109, rise)
            let y = hanging + (p.y-hanging)*fade
            let low = 1 - simd_smoothstep(Float(0.666), 0.783, y)
            let folds = max(-0.002, min(0.004, relief*0.30))
            let rib = 1 - simd_smoothstep(Float(0), 0.018, rise)
            let width = 0.079 + 0.030*low + folds - 0.0028*rib
            let depth = 0.064 + 0.015*low + folds - 0.0035*rib
            var drape = SIMD3(s*width, y, c*depth - 0.005 - 0.006*low)
            let blend = simd_smoothstep(Float(0.751), 0.812, y)
            drape += (p-drape)*blend
            var q = tucked + (drape-tucked)*release
            q.y = tucked.y + (y-tucked.y)*opening
            let anchor = 1 - simd_smoothstep(Float(0.008), 0.054, q.y - edge.y)
            return (q, anchor)
        }

        func deltas(_ p: SIMD3<Float>) -> (bent: SIMD3<Float>, seated: SIMD3<Float>) {
            guard abs(p.x) < 0.12, p.y > 0.66, p.y < 0.835 else { return (.zero, .zero) }
            let (edge, tilt, a) = sample(p)
            let d = p.y - edge.y
            let anchored = 1 - simd_smoothstep(Float(0.008), 0.072, d)
            let gather = simd_smoothstep(Float(0.002), 0.020, d)*anchored*max(0,cos(a))
            let bend = SIMD3<Float>(0,0.004,-0.002)*gather
            let seat = tilt*anchored + bend*0.5
            let loose = loungeDeltas(p)
            let release = simd_smoothstep(Float(0.22), 0.74, abs(a - 0.018))
            return (bend + (loose.bent-bend)*release, seat + (loose.seated-seat)*release)
        }
    }

    // Let the loose sides and back of both tops lift over
    // the hip in a squat, clearing the crossed thigh while seated.
    static func loungeDeltas(_ p: SIMD3<Float>) -> (bent: SIMD3<Float>, seated: SIMD3<Float>) {
        let t = 1-simd_smoothstep(Float(0.687),0.790,p.y)
        guard t>0 else { return (.zero,.zero) }
        let f = simd_smoothstep(Float(-0.045),0.055,p.z)
        let out = SIMD3(p.x,0,p.z+0.008)
        let bend = (SIMD3<Float>(0,0.021-0.009*f,0)+out*0.025)*t
        let seat = (SIMD3<Float>(0,0.019+0.014*f,0)+out*0.05)*t
        return (bend,seat)
    }

    /// Both tops leave the sides loose over the hip.
    static func seatedRib(_ fit: GarmentFit, on node: SCNNode, waist: VestWaist? = nil) -> SCNMorpher? {
        guard let geometry=node.geometry else { return nil }
        var bent=fit.positions, seated=fit.positions
        var changed = false
        for i in fit.positions.indices {
            let p = fit.positions[i]
            let deltas = waist?.deltas(p) ?? loungeDeltas(p)
            guard simd_length_squared(deltas.bent) > 0 || simd_length_squared(deltas.seated) > 0 else { continue }
            bent[i] = p + deltas.bent
            seated[i] = p + deltas.seated
            changed = true
        }
        guard changed else { return nil }
        let morph=SCNMorpher()
        morph.calculationMode = .normalized
        morph.targets=[bent,seated].map { positions in
            let v=SCNGeometrySource(data:positions.withUnsafeBytes { Data($0) },semantic:.vertex,
                                    vectorCount:positions.count,usesFloatComponents:true,componentsPerVector:3,
                                    bytesPerComponent:4,dataOffset:0,dataStride:MemoryLayout<SIMD3<Float>>.stride)
            return SCNGeometry(sources:[v],elements:geometry.elements)
        }
        node.morpher=morph
        return morph
    }

    /// Re-index only the retained faces. The old skirt is sewn to the waist and legs,
    /// so even exposed border vertices may carry some skirt weight. Pin that share to
    /// the pelvis and only reshape the vest when it is paired with trousers.
    static func separateBody(_ body: GarmentBody, hidden: IndexSet, waist: VestWaist?,
                             retainedFace: (Int) -> Void = { _ in }) -> GarmentFit? {
        guard let surface = GarmentLibrary.shared.bodySurfaces(body)?.first,
              let texture = body.parts.first?.geometry.sources(for:.texcoord).first,
              let hips = body.boneNames.firstIndex(of:"mixamorig:Hips") else { return nil }
        let uv = MeshReader.vectors(texture)
        let target = body.boneNames.indices.map { UInt16(GarmentFitter.isSkirtBone(body.boneNames[$0]) ? hips : $0) }
        let upperTarget = body.boneNames.indices.map { i -> UInt16 in
            let name = body.boneNames[i]
            if GarmentFitter.isSkirtBone(name) ||
               name == "mixamorig:LeftUpLeg" || name == "mixamorig:RightUpLeg" ||
               name == "mixamorig:LeftLeg" || name == "mixamorig:RightLeg" {
                return UInt16(hips)
            }
            return UInt16(i)
        }
        var original = [Int](), triangles = [UInt32]()
        var lookup = [UInt32](repeating:.max,count:surface.positions.count)
        for t in 0..<surface.triangles.count/3 where !hidden.contains(t) {
            let face = surface.triangles[3*t..<3*t+3]
            // Small detached pleat fragments below the hem are left by
            // the colour mask. Never pull them out over the trousers.
            if waist != nil && face.allSatisfy({ VestWaist.belowHem(surface.positions[Int($0)]) }) { continue }
            retainedFace(t)
            for index in face {
                let v = Int(index)
                if lookup[v] == .max {
                    lookup[v] = UInt32(original.count)
                    original.append(v)
                }
                triangles.append(lookup[v])
            }
        }
        var joints = original.map { v -> SIMD4<UInt16> in
            var indices = surface.joints[v]
            let map = (waist != nil && surface.positions[v].y > 0.640) ? upperTarget : target
            for k in 0..<4 { indices[k] = map[Int(indices[k])] }
            return indices
        }
        var positions = original.map { surface.positions[$0] }
        var normals = original.map { surface.normals[$0] }
        var weights = original.map { surface.weights[$0] }
        if let waist {
            let before = faceNormals(positions, triangles)
            for i in positions.indices {
                let p = positions[i]
                guard p.y > 0.640, p.y < 0.820, abs(p.x) < 0.120 else { continue }
                let (point, anchor) = waist.tuck(p)
                positions[i] = point
                // The hidden rib and the waistband must turn as one. Fade
                // back to the original spine weights above the gathered knit.
                guard anchor > 0 else { continue }
                if let slot = (0..<4).first(where: { joints[i][$0] == UInt16(hips) }) {
                    weights[i] *= 1-anchor
                    weights[i][slot] += anchor
                } else {
                    let slot = (0..<4).min { weights[i][$0] < weights[i][$1] }!
                    joints[i][slot] = UInt16(hips)
                    weights[i][slot] = 0
                    weights[i] *= (1-anchor)/max(0.001, weights[i].sum())
                    weights[i][slot] = anchor
                }
            }
            let after = faceNormals(positions, triangles)
            for i in normals.indices {
                let change = after[i] - before[i]
                if simd_length_squared(change) > 0 {
                    normals[i] = simd_normalize(normals[i] + change)
                }
            }
        }
        return GarmentFit(positions:positions,normals:normals,
                          uvs:original.map { SIMD2(uv[$0].x,uv[$0].y) },
                          parts:[.init(triangles:triangles,material:body.parts[0].geometry.materials[0])],
                          joints:joints,weights:weights,anchors:[],hidden:[:],
                          covers:[:],hidesLining:true,follow:.limbs)
    }
}

/// Blender corrective in original vertex order. Only the skirt body and
/// its cropped-tee panel get a key. Jeans have their own independent morphs.
struct SchoolBend: Decodable {
    let body, tee, thigh: Data
    let bodyCount, teeCount: Int
    static let shared: Self? = {
        guard let data = try? Data(contentsOf:BuiltinClothing.folder.appendingPathComponent("school-bend.bin")) else { return nil }
        return try? PropertyListDecoder().decode(Self.self,from:data)
    }()
}

extension BuiltinClothing {
    /// Keep the uniform's rest mesh, UVs and materials. Running needs different
    /// influences at the hem, where a few thigh points follow the skirt springs.
    static func schoolRun(_ original: SCNSkinner) -> SCNSkinner? {
        struct Patch: Decodable {
            let count: Int
            let vertices, joints, weights: Data
        }
        guard let data = try? Data(contentsOf:folder.appendingPathComponent("school-run.bin")),
              let patch = try? PropertyListDecoder().decode(Patch.self,from:data),
              patch.count == original.boneIndices.vectorCount, patch.count == original.boneWeights.vectorCount,
              !patch.vertices.isEmpty, patch.vertices.count % 4 == 0,
              patch.joints.count == patch.vertices.count*2, patch.weights.count == patch.vertices.count*4
        else { return nil }
        var joints = MeshReader.integers(original.boneIndices)
        var weights = MeshReader.vectors(original.boneWeights)
        guard joints.count == patch.count, weights.count == patch.count else { return nil }
        let ids = patch.vertices.withUnsafeBytes { Array($0.bindMemory(to:UInt32.self)) }
        let bones = patch.joints.withUnsafeBytes { Array($0.bindMemory(to:SIMD4<UInt16>.self)) }
        let values = patch.weights.withUnsafeBytes { Array($0.bindMemory(to:SIMD4<Float>.self)) }
        let boneCount = original.bones.count
        for (i, vertex) in ids.enumerated() {
            guard vertex < patch.count, bones[i].max() < boneCount,
                  values[i].min() >= 0, abs(values[i].sum()-1) < 0.0001 else { return nil }
            joints[Int(vertex)] = bones[i]
            weights[Int(vertex)] = values[i]
        }
        let indices = SCNGeometrySource(data:joints.withUnsafeBytes { Data($0) },semantic:.boneIndices,
            vectorCount:patch.count,usesFloatComponents:false,componentsPerVector:4,bytesPerComponent:2,dataOffset:0,dataStride:8)
        let influences = SCNGeometrySource(data:weights.withUnsafeBytes { Data($0) },semantic:.boneWeights,
            vectorCount:patch.count,usesFloatComponents:true,componentsPerVector:4,bytesPerComponent:4,dataOffset:0,dataStride:16)
        return SCNSkinner(baseGeometry:original.baseGeometry,bones:original.bones,
                          boneInverseBindTransforms:original.boneInverseBindTransforms,boneWeights:influences,boneIndices:indices)
    }

    /// Copy on write. Only the school skin uses the corrected thigh bindings.
    static func bindSchoolLegs(_ indices: inout Data, boneCount: Int) throws {
        guard let key=SchoolBend.shared, key.bodyCount == indices.count/8, key.thigh.count%20 == 0 else {
            throw PetError("校裙腿部蒙皮数据不完整")
        }
        try indices.withUnsafeMutableBytes { dest in
            try key.thigh.withUnsafeBytes { src in
                let ids=dest.bindMemory(to:UInt16.self), patch=src.bindMemory(to:UInt32.self)
                for i in stride(from:0,to:patch.count,by:5) {
                    let vertex=Int(patch[i])
                    guard vertex<key.bodyCount else { throw PetError("校裙腿部顶点越界") }
                    for slot in 0..<4 {
                        let bone=patch[i+1+slot]
                        guard bone<boneCount else { throw PetError("校裙腿部骨骼越界") }
                        ids[vertex*4+slot]=UInt16(bone)
                    }
                }
            }
        }
    }

    static func schoolBend(on node: SCNNode, tee: Bool) -> SCNMorpher? {
        guard let key = SchoolBend.shared, let geometry=node.geometry,
              let source=geometry.sources(for:.vertex).first else { return nil }
        var positions = MeshReader.vectors(source)
        let rows: Data
        if tee && geometry.material(named:"ivory") != nil {
            guard let data = try? Data(contentsOf:folder.appendingPathComponent("lounge-bend.bin"),options:.mappedIfSafe) else { return nil }
            rows = data
        } else {
            guard source.vectorCount == (tee ? key.teeCount : key.bodyCount) else { return nil }
            rows = tee ? key.tee : key.body
        }
        guard rows.count % 16 == 0, rows.withUnsafeBytes({ bytes in
            for row in bytes.bindMemory(to:SIMD4<Float>.self) {
                guard let i=Int(exactly:row.x), positions.indices.contains(i) else { return false }
                positions[i] = SIMD4(row.y,row.z,row.w,0)
            }
            return true
        }) else { return nil }
        let vertices=SCNGeometrySource(data:positions.withUnsafeBytes { Data($0) },semantic:.vertex,
            vectorCount:positions.count,usesFloatComponents:true,componentsPerVector:3,
            bytesPerComponent:4,dataOffset:0,dataStride:MemoryLayout<SIMD4<Float>>.stride)
        let morph=SCNMorpher()
        morph.calculationMode = .normalized
        morph.targets = [SCNGeometry(sources:[vertices],elements:geometry.elements)]
        node.morpher=morph
        return morph
    }

    struct SchoolSeat {
        let morph: SCNMorpher
        let low, high: Float
    }

    /// The two targets share the original school indices, UVs and materials.
    /// Only the points touching the seat differ between the breathing extremes.
    static func schoolSeat(_ geometry: SCNGeometry) -> SchoolSeat? {
        guard let source = geometry.sources(for:.vertex).first,
              let normal = geometry.sources(for:.normal).first,
              source.dataStride == 32, source.dataOffset == 0,
              normal.dataStride == 32, normal.dataOffset == 12, normal.vectorCount == source.vectorCount,
              source.data.count == source.vectorCount*32,
              let data = try? Data(contentsOf:folder.appendingPathComponent("school-seat.bin")),
              data.count > 12, (data.count-12)%40 == 0 else { return nil }
        return data.withUnsafeBytes { raw -> SchoolSeat? in
            let rows = raw.bindMemory(to:UInt32.self)
            let low = Float(bitPattern:rows[1]), high = Float(bitPattern:rows[2])
            let entries = stride(from:3,to:rows.count,by:10)
            guard rows[0] == source.vectorCount, low.isFinite, high.isFinite, low < high,
                  entries.allSatisfy({ rows[$0] < source.vectorCount }) else { return nil }
            func target(_ offset: Int, _ name: String) -> SCNGeometry {
                var buffer = source.data.withUnsafeBytes { Data($0) }
                buffer.withUnsafeMutableBytes { dest in
                    let values = dest.bindMemory(to:UInt32.self)
                    for row in entries {
                        let i = Int(rows[row])*8
                        for axis in 0..<3 {
                            values[i+axis] = rows[row+offset+axis]
                            values[i+3+axis] = rows[row+7+axis]
                        }
                    }
                }
                func channel(_ semantic: SCNGeometrySource.Semantic, _ start: Int) -> SCNGeometrySource {
                    SCNGeometrySource(data:buffer,semantic:semantic,vectorCount:source.vectorCount,usesFloatComponents:true,
                        componentsPerVector:3,bytesPerComponent:4,dataOffset:start,dataStride:32)
                }
                let shape = SCNGeometry(sources:[channel(.vertex,0),channel(.normal,12)],elements:geometry.elements)
                shape.name = name
                return shape
            }
            let morph = SCNMorpher()
            morph.calculationMode = .normalized
            morph.targets = [target(1,"SchoolSideSit"), target(4,"SchoolSideSitInhale")]
            return SchoolSeat(morph:morph,low:low,high:high)
        }
    }
}
