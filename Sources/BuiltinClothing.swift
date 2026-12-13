import SceneKit
import simd

enum BuiltinClothing {
    static let tee = "misaka-cotton-tee"
    static let jeans = "misaka-straight-jeans"
    static let maryJanes = "misaka-patent-mary-janes"
    static let folder = Bundle.main.resourceURL!.appendingPathComponent("Clothing")
    static let denimSet = [
        WardrobeItem(id:tee,folder:folder,spec:.init(name:"纯白圆领短款 T 恤",slot:.top,mesh:"tee.mesh")),
        WardrobeItem(id:jeans,folder:folder,spec:.init(name:"水洗蓝直筒九分牛仔裤",slot:.bottom,mesh:"jeans.mesh")),
        WardrobeItem(id:maryJanes,folder:folder,spec:.init(name:"漆皮厚底玛丽珍鞋",slot:.shoes,mesh:"mary-janes.mesh"))
    ]
    static let items = denimSet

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

    // The fitted target shares the original panel topology and UVs. SceneKit
    // blends it before skinning, so the knees still follow the animated joints.
    static func seatCorrection(for node: SCNNode, coveredWaist: Bool) -> SCNMorpher? {
        guard let geometry = node.geometry, let count = geometry.sources(for:.vertex).first?.vectorCount,
              let data = try? Data(contentsOf:folder.appendingPathComponent("jeans-seat.bin"),options:.mappedIfSafe),
              data.count == count*24 else { return nil }
        func source(_ semantic: SCNGeometrySource.Semantic, _ offset:Int) -> SCNGeometrySource {
            SCNGeometrySource(data:data,semantic:semantic,vectorCount:count,usesFloatComponents:true,
                              componentsPerVector:3,bytesPerComponent:4,dataOffset:offset,dataStride:24)
        }
        let correction = SCNMorpher()
        correction.calculationMode = .normalized
        correction.targets = [SCNGeometry(sources:[source(.vertex,0),source(.normal,12)],elements:geometry.elements)]
        // Per-view copy: the studio and desktop can be in different poses.
        // The second map is a diffuse layer. Route it through the spare
        // emission sampler, clearing emission before SceneKit lights the cloth.
        if let i = geometry.materials.firstIndex(where: { $0.name == "denim" }),
           let fabric = geometry.materials[i].copy() as? SCNMaterial,
           let seated = OutfitPainter.image(folder.appendingPathComponent("denim-seat.jpg")) {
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
                float detail = 1.0 - smoothstep(0.27,0.64,fwidth(pitch));
                float ridges = sin(pitch*6.283185 + 0.48*sin(yarn.y*3.14159));
                float fiber = cos(6.283185*yarn.y);
                float weave = 0.086*ridges + 0.038*min(ridges,0.0) + 0.045*fiber;
                float fade = 1.0 - smoothstep(0.016,0.24,uv.y);
                float seam = abs(fract(uv.x*4.0+0.5)-0.5);
                float welting = exp(-seam*seam*2500.0);
                float facing = abs(dot(normalize(_surface.view), normalize(_surface.normal)));
                float fuzz = (1.0-facing)*(1.0-facing);
                float shade = \(coveredWaist ? "0.30" : "0.0") * (1.0-smoothstep(0.025,0.066,uv.y));
                _surface.diffuse.rgb *= 1.0 + detail*weave - 0.038*welting - shade;
                _surface.diffuse.rgb += float3(0.013,0.017,0.024)*fuzz*(1.0-0.38*fade);
                """]
            for key in ["seatFold","kneeLeft","kneeRight","hipLeft","hipRight"] { fabric.setValue(Float(0),forKey:key) }
            geometry.materials[i] = fabric
        }
        node.morpher = correction
        return correction
    }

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

    private static func material(_ finish: String) -> SCNMaterial {
        let m = SCNMaterial()
        m.name = finish
        m.lightingModel = .blinn
        m.isDoubleSided = true
        func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
            NSColor(srgbRed:r/255,green:g/255,blue:b/255,alpha:1)
        }
        switch finish {
        case "denim", "loops":
            m.diffuse.contents = OutfitPainter.image(folder.appendingPathComponent("denim.jpg"))
            m.diffuse.mipFilter = .linear
            m.diffuse.maxAnisotropy = 8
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
            m.diffuse.contents = color(233,232,236)
            let cloth = OutfitPainter.dress(m,with:jersey)
            cloth.diffuse.wrapS = .repeat
            cloth.diffuse.mipFilter = .linear
            cloth.diffuse.maxAnisotropy = 8
            cloth.normal.intensity = 0.55
            cloth.shaderModifiers = [.surface:cottonFinish(thread:finish=="thread")]
            return cloth
        case "sock": m.diffuse.contents = color(231,228,225)
        case "midriff":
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
            m.diffuse.contents = color(183,146,127)
            m.shaderModifiers = [.surface:"""
                #pragma body
                float2 uv = _surface.diffuseTexcoord;
                float phase = uv.x * 108.0;
                float aa = 1.0 - smoothstep(0.22, 0.63, fwidth(phase));
                float loop = cos(phase * 6.283185);
                float ribs = 1.0 + aa * (0.091*loop - 0.065*cos(phase*12.56637));
                _surface.diffuse.rgb *= ribs * uv.y;
                """]
        case "waistband": m.diffuse.contents = color(72,65,60)
        default: m.diffuse.contents = color(233,190,168)
        }
        return m
    }

    // The neck, seams and turnbacks are cut from the same jersey. Share
    // the atlas and fibre maps, including in simultaneous studio previews.
    private static let jersey: OutfitTexture? = {
        guard let atlas = OutfitPainter.image(folder.appendingPathComponent("cotton.png")) else { return nil }
        let m = SCNMaterial()
        m.diffuse.contents = atlas
        let fabric = WardrobeItem.Spec(name:"cotton",slot:.top,fabric:.cotton,fabricScale:0.94)
        return OutfitPainter.paintGarment(m,spec:fabric)
    }()

    private static func cottonFinish(thread: Bool) -> String {
        // Match the physical stitch pitch across the body and sleeve charts.
        // The second ply at a turned edge is the same white as the cloth.
        let stitching = thread ? """
        float run = _surface.diffuseTexcoord.x * 170.0;
        float strand = smoothstep(0.03,0.22,abs(fract(run)-0.5));
        float filtered = mix(strand,0.75,smoothstep(0.14,0.55,fwidth(run)));
        _surface.diffuse.rgb *= 0.79 + 0.19*filtered;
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

    // Keep the hem shadow for either outfit. Only the jeans cast a second
    // shadow along their higher, scooped waistband.
    private static func waistShadow(denim: Bool) -> String {
        """
        #pragma body
        float2 uv = _surface.diffuseTexcoord;
        float a = (uv.x - 0.5) * 6.283185;
        float c = cos(a), front = max(c, 0.0);
        float y = 766.0 + (uv.y - 0.5) * 128.0;
        float rim = 750.0 - 4.0*c - 3.0*front*front*front + 0.6*sin(3.0*a + 0.5);
        float shade = 0.24 * smoothstep(780.0, 797.0, y - 3.0*c);
        shade += \(denim ? "0.21" : "0.0") * (1.0 - smoothstep(0.0, 6.5, abs(y - rim)));
        _surface.diffuse.rgb *= 1.0 - shade;
        """
    }

    /// Adapt only the exposed panels, keeping the cached fits intact. The original
    /// legs have white socks and a lower skirt waist. Jeans include bare ankles.
    static func layer(_ garments: [GarmentLibrary.Dressed]) -> [GarmentLibrary.Dressed] {
        let denim = garments.contains { $0.item == jeans }
        return garments.map { garment in
            if !denim && garment.item == tee {
                // Carry the band over the cut edges of the pleats. The
                // lower rim is tucked in and the upper one stays on the
                // same hip joint as the exposed waist during a bend.
                var fit = garment.fit
                let edges = fit.parts.filter { ["waistband","waistExtension"].contains($0.material.name ?? "") }
                for id in Set(edges.flatMap(\.triangles)) {
                    let i=Int(id), p=fit.positions[i]
                    switch Int((p.y*1000).rounded()) {
                    case 682:
                        fit.positions[i]=SIMD3(p.x*1.10,0.683,(p.z+0.010)*1.17-0.016)
                    case 694:
                        fit.positions[i]=SIMD3(p.x*1.045,0.705,(p.z+0.009)*1.085-0.012)
                    case 708:
                        fit.positions[i].y=0.711
                    default: break
                    }
                }
                return .init(item:tee,fit:fit,materials:garment.materials)
            }
            if denim && garment.item == tee {
                var fit = garment.fit
                fit.parts.removeAll { $0.material.name == "waistExtension" || $0.material.name == "waistband" }
                var materials = garment.materials
                if let body = fit.parts.first(where: { $0.material.name == "midriff" })?.material,
                   let shaded = body.copy() as? SCNMaterial {
                    shaded.shaderModifiers = [.surface:waistShadow(denim:true)]
                    materials[ObjectIdentifier(body)] = shaded
                }
                return .init(item:tee,fit:fit,materials:materials)
            }
            if !denim && garment.item == maryJanes,
               let instep = garment.fit.parts.first(where: { $0.material.name == "instep" }) {
                var materials = garment.materials
                materials[ObjectIdentifier(instep.material)] = material("sock")
                return .init(item:maryJanes,fit:garment.fit,materials:materials)
            }
            return garment
        }
    }

    static func fit(_ item: WardrobeItem, on body: GarmentBody) -> GarmentFit? {
        guard body.key == "builtin", let url = item.file(item.spec.mesh),
              let data = try? Data(contentsOf:url),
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
        if item.id == jeans, let denim = parts.first(where: { $0.material.name == "denim" }) {
            liftSeat(&positions,&normals,triangles:denim.triangles)
        }
        return GarmentFit(positions:positions,normals:normals,
                          uvs:rows.map { SIMD2(vertices[$0+6],vertices[$0+7]) },parts:parts,joints:joints,
                          weights:pattern.weights.withUnsafeBytes { Array($0.bindMemory(to:SIMD4<Float>.self)) },
                          anchors:[],hidden:[0:hidden],covers:[:],hidesLining:item.id == jeans,follow:.limbs,weightSource:.own)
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

    // The knit follows the pelvis over the belt. Its turned lower edge stays
    // forward of the fly, tapering up a little where the lap folds in a seat.
    private static func addRibbing(_ fit: inout GarmentFit, hips: UInt16) {
        let sections = 128
        let profile: [(Float, Float, Float, Float)] = [
            // Height fraction, radial allowance (mm), normal pitch, fabric shade
            (0.94,-1.95,0.95,0.60), (1.0,-1.6,0.72,0.80),
            (1.00,0.0,0.38,0.90), (0.96,1.4,0.08,1.00),
            (0.91,1.6,0.02,0.98), (0.84,1.1,0.05,0.94),
            (0.76,1.0,0.05,1.00), (0.28,0.8,0.08,1.00),
            (0.12,1.05,0.03,0.96), (0.05,1.1,-0.22,1.00),
            (0.0,0.25,-0.65,0.89), (0.02,-1.1,-0.87,0.75),
            (0.12,-1.7,-0.80,0.62)
        ]
        var triangles = [UInt32]()
        for (row,s) in profile.enumerated() {
            for column in 0...sections {
                let u = Float(column)/Float(sections)
                let a = 2*Float.pi*u, x = sin(a), z = cos(a)
                let front = max(z,0)
                let wave = 1.3*sin(3*a+0.8)+0.75*cos(5*a)
                let bottom:Float = 721+2*front+wave
                let h = bottom+(747+5*front+wave-bottom)*s.0
                let dr = s.1+0.5*sin(a*8)+0.38*cos(a*11)
                let rx:Float = 91.0-5.1*s.0+dr
                let rz:Float = 67.5-4.8*s.0+dr
                let offset:Float = -7.2+1.5*s.0
                let position = SIMD3(x*rx,h,offset+z*rz)*0.001
                let normal = simd_normalize(SIMD3(x*rz/rx,s.2,z))
                let i = UInt32(fit.positions.count)
                fit.positions.append(position)
                fit.normals.append(normal)
                fit.joints.append(SIMD4(hips,0,0,0))
                fit.weights.append(SIMD4(1,0,0,0))
                fit.uvs.append(SIMD2(u,s.3))
                if column>0 && row>0 {
                    let a = i-UInt32(sections+1)
                    triangles += [a-1,i-1,i,a-1,i,a]
                }
            }
        }
        fit.parts.append(.init(triangles:triangles,material:material("vestRib")))
    }

    /// Three forms share the same topology. Gather the front as either thigh
    /// rises, then shorten the left side over the crossed knee when seated.
    static func seatedRib(_ fit: GarmentFit, on node: SCNNode) -> SCNMorpher? {
        guard let band=fit.parts.first(where: { $0.material.name == "vestRib" }),
              let geometry=node.geometry else { return nil }
        var bent=fit.positions, seated=fit.positions
        for index in Set(band.triangles) {
            let i=Int(index), p=bent[i]
            let a=fit.uvs[i].x*(2*Float.pi)
            let front=max(cos(a),0)
            let wave=1.3*sin(3*a+0.8)+0.75*cos(5*a)
            let top:Float = 747+5*front+wave
            let bottom:Float = 721+2*front+wave
            let vertical=(top-p.y*1000)/(top-bottom)
            bent[i].y+=0.013*front*vertical
            let normal=simd_normalize(SIMD2(p.x/0.092,(p.z+0.006)/0.066))
            let pressure=max(0,0.71*(normal.x+normal.y))
            seated[i].y=bent[i].y+0.012*pressure*pressure*min(1,max(0.3,(0.758-bent[i].y)/0.027))
        }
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
    /// the pelvis. The source mesh remains available for switching back to uniform.
    static func separateBody(_ body: GarmentBody, hidden: IndexSet, uniformTop: Bool) -> GarmentFit? {
        guard let surface = GarmentLibrary.shared.bodySurfaces(body)?.first,
              let texture = body.parts.first?.geometry.sources(for:.texcoord).first,
              let hips = body.boneNames.firstIndex(of:"mixamorig:Hips") else { return nil }
        let uv = MeshReader.vectors(texture)
        let target = body.boneNames.indices.map { UInt16(GarmentFitter.isSkirtBone(body.boneNames[$0]) ? hips : $0) }
        var original = [Int](), triangles = [UInt32]()
        var lookup = [UInt32](repeating:.max,count:surface.positions.count)
        for t in 0..<surface.triangles.count/3 where !hidden.contains(t) {
            for index in surface.triangles[3*t..<3*t+3] {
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
            for k in 0..<4 { indices[k] = target[Int(indices[k])] }
            return indices
        }
        var positions = original.map { surface.positions[$0] }
        var weights = original.map { surface.weights[$0] }
        // Expand the original jersey over the belt, then gather it under
        // the top of the rib. The spine regains control above the waistband.
        for i in positions.indices where uniformTop {
            let p = positions[i]
            guard p.y < 0.801, p.y > 0.675, abs(p.x)<0.125 else { continue }
            let t = simd_smoothstep(Float(0.762),0.801,p.y)
            let depth = p.z+0.006
            let radius = simd_length(SIMD2(p.x/0.084,depth/0.061))
            let fullness = simd_smoothstep(Float(0.740),0.751,p.y)
            let target = 0.95 + 0.08*fullness + 0.36*(radius-0.93)
            let k = 1+(target/max(0.1,radius)-1)*(1-t)
            positions[i] = SIMD3(p.x*k,p.y,depth*k-0.006)
            if t < 0.001 {
                weights[i] = SIMD4(1,0,0,0)
                joints[i] = SIMD4(UInt16(hips),0,0,0)
            } else {
                var sum = Float(0)
                for k in 0..<4 {
                    if Int(joints[i][k]) == hips {sum += weights[i][k];weights[i][k] = 0}
                    else {sum += (1-t)*weights[i][k]; weights[i][k] *= t}
                }
                let slot = (0..<4).min { weights[i][$0] < weights[i][$1] }!
                joints[i][slot] = UInt16(hips)
                weights[i][slot] += sum
            }
        }
        var fit = GarmentFit(positions:positions,normals:original.map { surface.normals[$0] },
                          uvs:original.map { SIMD2(uv[$0].x,uv[$0].y) },
                          parts:[.init(triangles:triangles,material:body.parts[0].geometry.materials[0])],
                          joints:joints,weights:weights,anchors:[],hidden:[:],
                          covers:[:],hidesLining:true,follow:.limbs)
        if uniformTop { addRibbing(&fit,hips:UInt16(hips)) }
        return fit
    }
}
