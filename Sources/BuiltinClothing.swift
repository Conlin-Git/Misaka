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
        guard let data = try? Data(contentsOf:file,options:.mappedIfSafe), data.count == count*24 else { return nil }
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
                _surface.diffuse.rgb = mix(_surface.diffuse.rgb, _surface.emission.rgb, seatFold);
                _surface.emission.rgb = float3(0.0);
                \(foldShader)
                // A three-over-one diagonal twill, aligned with each panel.
                // Fade the individual yarns before they alias at desktop scale.
                float2 uv = _surface.diffuseTexcoord;
                float2 yarn = uv * float2(612.0, 828.0);
                float pitch = yarn.x - yarn.y * 0.57;
                float detail = 1.0 - smoothstep(0.24,0.55,max(fwidth(pitch),fwidth(yarn.y)));
                float ridges = sin(pitch*6.283185 + 0.48*sin(yarn.y*3.14159));
                float fiber = cos(6.283185*yarn.y);
                float weave = 0.086*ridges + 0.038*min(ridges,0.0) + 0.045*fiber;
                float fade = 1.0 - smoothstep(0.016,0.24,uv.y);
                float seam = abs(fract(uv.x*4.0+0.5)-0.5);
                float welting = exp(-seam*seam*2500.0);
                float facing = abs(dot(normalize(_surface.view), normalize(_surface.normal)));
                float fuzz = (1.0-facing)*(1.0-facing);
                _surface.diffuse.rgb *= 1.0 + detail*weave - 0.038*welting;
                \(tuckedVest ? vestContact : "")
                _surface.diffuse.rgb += float3(0.013,0.017,0.024)*fuzz*(1.0-0.38*fade);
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
    /// Ring-spun yarn also leaves faint streaks along the warp.
    private static let foldShader = """
        float2 st = _surface.diffuseTexcoord;
        float side = st.x >= 0.5 ? 0.0 : 1.0;
        float h0 = 750.0 - 635.0*st.y;
        float col0 = (st.x*1024.0 - (side < 0.5 ? 512.0 : 0.0) - 0.5)*64.0/511.0;
        float bend = side < 0.5 ? kneeLeft : kneeRight;
        float lift = side < 0.5 ? hipLeft : hipRight;
        float knee = smoothstep(0.22, 1.30, bend)*(1.0 - seatFold);
        float flex = smoothstep(0.12, 1.10, lift)*(1.0 - seatFold);
        float stand = (1.0 - smoothstep(0.15, 0.75, lift))*(1.0 - seatFold);
        float foldF[3];
        for (int k = 0; k < 3; k++) {
            float h = h0 + (k == 1 ? 1.0 : 0.0);
            float col = col0 + (k == 2 ? 0.25 : 0.0);
            float a = col*0.0981748;
            float c = cos(a);
            float rear = smoothstep(0.05, 0.75, -c);
            float facing = smoothstep(0.25, 0.85, c);
            // Folds have broad crowns and narrow valleys: crest(p) is 1 on the crown, -1 in the valley.
            // Behind the knee: a few deep compression creases, bowed like a smile.
            float dk = h - 402.0 + 8.0*(1.0 + c);
            float pit = exp(-dk*dk/3000.0)*rear;
            float pk = (h - 398.0 - 6.0*sin(a*2.0))/(28.0 - 6.0*knee);
            float vk = pow(0.5 - 0.5*cos(6.283185*pk), 2.0);
            float f = 2.6*knee*pit*(0.45 - 1.45*vk);
            // Inner and outer knee: diagonal folds where the sides bunch.
            float flank = 1.0 - abs(c);
            float dk2 = h - 400.0;
            float pf = (h - 1.8*abs(col - 32.0))/30.0;
            float vf = pow(0.5 - 0.5*cos(6.283185*pf), 2.0);
            f += 2.0*knee*flank*exp(-dk2*dk2/2200.0)*(0.45 - 1.45*vf);
            // Front of the hip: whiskers fanning out from the crotch as the thigh lifts.
            float dw = h - 596.0;
            float whisk = flex*facing*exp(-dw*dw/1800.0);
            float pw = (h + 2.6*abs(col - (col > 32.0 ? 64.0 : 0.0)))/24.0;
            float vw = pow(0.5 - 0.5*cos(6.283185*pw), 2.0);
            f += 1.9*whisk*(0.45 - 1.45*vw);
            // Below the seat: one soft banana fold while the leg is straight.
            float du = h - 588.0 - 4.0*cos(a*2.0);
            f -= 1.6*stand*smoothstep(0.35, 0.9, -c)*exp(-du*du/45.0);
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
        _surface.diffuse.rgb *= 1.0 + 0.19*clamp(foldF[0], -2.6, 0.0) + 0.05*clamp(foldF[0], 0.0, 1.0);
        // A stretched knee shows more of the white weft.
        float dkf = h0 - 394.0;
        float tight = knee*smoothstep(0.35, 0.9, cos(col0*0.0981748))*exp(-dkf*dkf/2600.0);
        _surface.diffuse.rgb = mix(_surface.diffuse.rgb, _surface.diffuse.rgb*1.12 + float3(0.010,0.012,0.016), tight*0.6);
        // Slub: uneven yarn thickness, long along the warp, faded before it aliases.
        float sx = st.x*900.0;
        float sy = h0/48.0;
        float ix = floor(sx), fx = sx - ix, iy = floor(sy), fy = sy - iy;
        float r00 = fract(sin(ix*12.9898 + iy*78.233)*43758.5453);
        float r10 = fract(sin((ix + 1.0)*12.9898 + iy*78.233)*43758.5453);
        float r01 = fract(sin(ix*12.9898 + (iy + 1.0)*78.233)*43758.5453);
        float r11 = fract(sin((ix + 1.0)*12.9898 + (iy + 1.0)*78.233)*43758.5453);
        float ux = fx*fx*(3.0 - 2.0*fx), uy = fy*fy*(3.0 - 2.0*fy);
        float slub = mix(mix(r00, r10, ux), mix(r01, r11, ux), uy) - 0.5;
        float slubAA = 1.0 - smoothstep(0.35, 0.8, fwidth(sx));
        _surface.diffuse.rgb *= 1.0 + 0.075*slub*slubAA;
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
            m.shaderModifiers = [.surface:cottonFinish(thread:false)]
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
            cloth("cotton.png",cottonRelief)
            // Preserve the weave where raised sleeves face the key light.
            m.diffuse.intensity = 0.96
            m.diffuse.wrapS = .repeat
            m.normal.wrapS = .repeat
            m.specular.contents = color(42,42,44)
            m.shininess = 0.055
            m.shaderModifiers = [.surface:cottonFinish(thread:finish=="thread")]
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

    private static func cottonFinish(thread: Bool) -> String {
        // Match the physical stitch pitch across the body and sleeve charts.
        // The second ply at a turned edge is the same white as the cloth.
        let stitching = thread ? """
        float run = _surface.diffuseTexcoord.x * 170.0;
        float strand = smoothstep(0.03,0.22,abs(fract(run)-0.5));
        float filtered = mix(strand,0.75,smoothstep(0.14,0.55,fwidth(run)));
        _surface.diffuse.rgb *= 0.91 + 0.08*filtered;
        """ : ""
        return """
        #pragma body
        \(stitching)
        float facing = abs(dot(normalize(_surface.normal),normalize(_surface.view)));
        float nap = 0.020*(1.0-facing)*(1.0-facing);
        _surface.emission.rgb += _surface.diffuse.rgb * (0.19+nap);
        _surface.diffuse.rgb *= 0.80;
        """
    }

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
        float shade = 0.24 * smoothstep(780.0, 797.0, y - 3.0*c);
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
                var materials = garment.materials
                if let body = fit.parts.first(where: { $0.material.name == "midriff" })?.material,
                   let shaded = body.copy() as? SCNMaterial {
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
                    shaded.shaderModifiers = [.surface:cottonFinish(thread:false) + contact]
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
        guard let url = item.file(item.spec.mesh) else { return nil }
        return readPattern(url,on:body,trousers:isTrousers(item.id))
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
        if trousers, let denim = parts.first(where: { $0.material.name == "denim" }) {
            liftSeat(&positions,&normals,triangles:denim.triangles)
        }
        return GarmentFit(positions:positions,normals:normals,
                          uvs:rows.map { SIMD2(vertices[$0+6],vertices[$0+7]) },parts:parts,joints:joints,
                          weights:pattern.weights.withUnsafeBytes { Array($0.bindMemory(to:SIMD4<Float>.self)) },
                          anchors:[],hidden:[0:hidden],covers:[:],hidesLining:trousers,follow:.limbs,weightSource:.own)
    }

    /// Round the seat of the jeans a little further back above the gluteal fold and draw the fold
    /// up, in bind space. The offset depends on position only, so welded seams and the belt loops
    /// move together. The seated target keeps its own shape, so the seat flattens on a chair.
    private static func liftSeat(_ positions: inout [SIMD3<Float>], _ normals: inout [SIMD3<Float>], triangles: [UInt32]) {
        func ease(_ lo: Float, _ hi: Float, _ t: Float) -> Float {
            let s = min(1,max(0,(t-lo)/(hi-lo))); return s*s*(3-2*s)
        }
        // Front-to-back extent of the cloth in 10 mm bands, in millimetres.
        var back = [Int:Float](), front = [Int:Float]()
        for i in Set(triangles).map(Int.init) {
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
        let after = faceNormals(positions,triangles)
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
