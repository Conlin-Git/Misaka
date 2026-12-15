import SceneKit

enum FaceMood: String, CaseIterable {
    case neutral, smile, angry, shy, pout, confident, focused, delighted

    init(action: PetAction?) {
        guard let action else { self = .neutral; return }
        switch action.rawValue {
        case "Annoyed", "VendingKick", "Roundhouse_Kick": self = .angry
        case "CrossPeace", "Jump", "Clap", "Standing_Clap", "Waving", "Waving_2", "Hand_Raising",
             "Standing_Thumbs_Up", "Agreeing", "Quick_Formal_Bow", "Happy_Idle", "Happy_Hand_Gesture",
             "Victory_Idle", "Thankful", "Weight_Shift": self = .smile
        case "Cheering", "Laughing", "Victory", "Excited", "Happy", "Singing", "Guitar_Playing",
             "Silly_Dancing", "Silly_Dancing_2", "Chicken_Dance", "Ymca_Dance": self = .delighted
        case "Bashful", "HairBrush", "Blow_A_Kiss": self = .shy
        case "Pouting", "Dismissing_Gesture", "Shrugging": self = .pout
        case "Being_Cocky", "Cocky_Head_Turn", "Catwalk_Idle", "Catwalk_Idle_01", "Catwalk_Walk",
             "CoinToss", "Salute", "Rapping", "Playing_Drums": self = .confident
        case "Pointing_Forward", "Crouch_Idle_02_Looking_Around", "Throwing_Dice",
             "Thinking", "Texting", "Casting_Spell", "CoinFlick", "Arm_Gesture": self = .focused
        case "SideSit": self = .smile
        case "Yawn": self = .neutral
        default:
            if action.rawValue.hasPrefix("Thriller_") { self = .focused; return }
            switch action.category.id {
            case "sport", "breaking": self = .focused
            case "hiphop", "pose": self = .confident
            case "jazz", "latin", "fun", "otherDance": self = .smile
            default: self = .neutral
            }
        }
    }
}

struct Blink {
    private var next: Double?
    mutating func amount(at now: Double) -> Double {
        guard let next else {
            self.next = now + Double.random(in: 2.6...5.5)
            return 0
        }
        let t = now - next
        if t < 0 { return 0 }
        if t < 0.09 { return simd_smoothstep(0,0.09,t) }
        if t < 0.125 { return 1 }
        if t < 0.27 { return 1-simd_smoothstep(0.125,0.27,t) }
        self.next = now + Double.random(in: 2.6...5.5)
        return 0
    }
}

// Two channels for each pair of lids and brows. A smile raises the lower
// lids while concentration mostly lowers the upper ones.
struct Expression {
    var eyes: SIMD4<Float>    // upper lid, lower lid, inner brow drop, cheek warmth
    var lips: SIMD4<Float>    // curve, half-width, opening, asymmetry
    init(_ mood:FaceMood) {
        switch mood {
        case .neutral:   eyes = .zero; lips = SIMD4(6,37,0,0)
        case .smile:     eyes = SIMD4(0.09,0.16,-0.12,0.40); lips = SIMD4(11,41,0,0)
        case .delighted: eyes = SIMD4(0.18,0.30,-0.20,0.62); lips = SIMD4(13,41,0.68,0)
        case .angry:     eyes = SIMD4(0.19,0.04,1,0.20); lips = SIMD4(-6,27,0,0)
        case .focused:   eyes = SIMD4(0.11,0.01,0.46,0); lips = SIMD4(-1,28,0,0)
        case .confident: eyes = SIMD4(0.14,0.04,0.22,0.10); lips = SIMD4(8,35,0,4)
        case .shy:       eyes = SIMD4(0.32,0.07,-0.49,0.94); lips = SIMD4(5,24,0,1)
        case .pout:      eyes = SIMD4(0.18,0.10,0.59,0.64); lips = SIMD4(-4,16,0,0)
        }
    }
}

struct FaceMotion {
    private var previous: Double?
    private var current: Expression
    init(initial: FaceMood = .neutral) { current=Expression(initial) }
    mutating func sample(_ mood: FaceMood, action: PetAction?, clipTime: Double?, at time: Double,
                         blink: Double, opening: Double, speaking: Bool, music: MusicState? = nil, snap: Bool = false) -> Expression {
        var target = Expression(mood)
        let activeMusic = (!speaking && music?.rhythmActive == true) ? music : nil
        if !speaking, let t=clipTime, let action {
            let rate: Double
            switch action.category.id {
            case "latin": rate=1.93
            case "jazz": rate=1.77
            case "sport": rate=1.38
            default: rate=1.60
            }
            let beat: Float
            if let m = activeMusic {
                beat = Float(0.5 - 0.5 * cos(m.beatPhase * 2.0 * Double.pi))
            } else {
                beat = Float(0.5-0.5*cos(t*2*Double.pi*rate))
            }
            switch action.rawValue {
            case "Jump", "Cheering":
                // Peak lift is at frame 25. Start the smile before it so the
                // eased response coincides with the highest part of the jump.
                target.lips.z = action == .jump ? Float(0.84*exp(-pow((t-0.77)/0.24,2))) : 0.52+0.3*beat
                target.eyes.y += 0.17*target.lips.z
            case "Laughing":
                // Rhythmic joyful laugh with wide-open smiling mouth and squinted happy eyes.
                let laugh = Float(0.5-0.5*cos(t*2*Double.pi*2.65))
                target.lips.z = 0.56+0.36*laugh
                target.lips.x = 15+2*laugh
                target.eyes.x += 0.14+0.12*laugh
                target.eyes.y += 0.18+0.14*laugh
                target.eyes.w = 0.78
            case "Victory", "Excited", "Happy":
                target.lips.z = 0.44+0.36*beat
                target.eyes.y += 0.14*target.lips.z
            case "Singing", "Rapping":
                let phrase = Float(0.5-0.5*cos(t*2*Double.pi*2.3))
                target.lips.z = 0.24+0.52*phrase
                target.eyes.y += 0.08*phrase
            case "Guitar_Playing", "Playing_Drums":
                target.lips.z = 0.26+0.34*beat
                target.eyes.y += 0.10*beat
            case "Yawn":
                // Smooth wide-open yawn peaking in the middle of the clip with sleepy droopy eyelids.
                let peak = Float(exp(-pow((t-3.6)/1.35,2)))
                target.lips.z = 0.88*peak
                target.lips.x = 2-4*peak
                target.lips.y = 35-13*peak
                target.eyes.x += 0.46*peak
                target.eyes.y += 0.12*peak
            case "Blow_A_Kiss":
                let kiss = Float(exp(-pow((t-1.9)/0.55,2)))
                target.lips.y = 24-8*kiss
                target.lips.z = 0.22*kiss
                target.eyes.x += 0.35*kiss
                target.eyes.w = 0.96
            case "Air_Squat":
                target.lips.z=Float(0.25*exp(-pow((t-0.97)/0.29,2)))
                target.eyes.z+=0.42*target.lips.z
            case "Run", "Warming_Up", "Jumping_Jacks", "Backflip", "Cartwheel", "Neck_Stretching":
                target.lips.z=0.12+0.16*beat
                target.eyes.z += 0.12*beat
            case "Waving", "Waving_2", "Hand_Raising", "Clap", "Standing_Clap", "Standing_Thumbs_Up",
                 "Happy_Hand_Gesture", "Happy_Idle", "Victory_Idle", "Thankful", "Quick_Formal_Bow":
                target.lips.z = 0.14+0.22*beat
                target.eyes.y += 0.07*beat
            case "Bashful", "HairBrush":
                target.eyes.x += Float(0.55*exp(-pow((t-0.70)/0.24,2)))
            case "Annoyed", "VendingKick", "Roundhouse_Kick":
                target.eyes.z *= 0.84+0.16*beat
                target.lips.z = 0.18*beat
            case "Shrugging", "Dismissing_Gesture":
                target.lips.w = 4.5
                target.lips.z = 0.10+0.14*beat
                target.eyes.z += 0.15*beat
            case "Thinking", "Texting", "Casting_Spell":
                target.eyes.z += 0.14*beat
                target.lips.z = 0.06*beat
            default:
                if action.isDance {
                    if let m = activeMusic {
                        let pulse = Float(min(1, max(0, m.beatPulse)))
                        let drop = Float(min(1, max(0, m.dropPulse)))
                        let hum = Float(min(0.48, max(0, (m.midLevel - 0.10) * 0.85)))
                        // Smile brightens on strong beats & chorus drops; mouth softly hums along with vocal mids.
                        target.lips.x += 1.8 * beat + 2.2 * pulse + 2.5 * drop
                        target.eyes.y += 0.08 * beat + 0.11 * pulse + 0.12 * drop
                        if m.energy == .hype || drop > 0.2 {
                            target.eyes.w = max(target.eyes.w, 0.55 + 0.25 * drop)
                        }
                        let baseOpen: Float = (mood == .smile || mood == .delighted) ? (0.10 + 0.14 * beat) : (0.04 + 0.08 * beat)
                        target.lips.z = max(target.lips.z, max(baseOpen, hum))
                    } else {
                        target.lips.x += 1.6*beat
                        target.eyes.y += 0.08*beat
                        if mood == .smile || mood == .delighted {
                            target.lips.z = max(target.lips.z, 0.12+0.18*beat)
                        } else if mood == .confident {
                            target.lips.z = max(target.lips.z, 0.06+0.10*beat)
                        }
                    }
                }
            }
        }
        let elapsed = time-(previous ?? time)
        previous = time
        let f:Float = (snap || elapsed < 0 || elapsed > 0.5) ? 1 : Float(1-exp(-elapsed*14))
        current.eyes += (target.eyes-current.eyes)*f
        current.lips += (target.lips-current.lips)*f
        var pose=current
        let shut=Float(min(1,max(0,blink)))
        pose.eyes.x += (0.62-pose.eyes.x)*shut
        pose.eyes.y += (0.38-pose.eyes.y)*shut
        // Speech timing is already eased by TextScore, including closed consonants.
        if speaking || opening>0 { pose.lips.z=Float(min(1,max(0,opening))) }
        return pose
    }
}

final class PaintedFace {
    private final class Layer {
        let node: SCNNode
        private let material: SCNMaterial
        private var previous: SIMD4<Float>?
        init(geometry: SCNGeometry, material: SCNMaterial) {
            self.material=material
            let copy = geometry.copy() as! SCNGeometry
            copy.materials = [material]
            node = SCNNode(geometry: copy)
            node.renderingOrder = 1
            node.isHidden = true
        }
        convenience init(sharing original: Layer) {
            // Uniforms belong to each independent preview, desktop or thumbnail.
            self.init(geometry:original.node.geometry!,material:original.material.copy() as! SCNMaterial)
        }
        func bind(bones: [SCNNode], inverses: [NSValue], weights: SCNGeometrySource, indices: SCNGeometrySource) {
            node.skinner = SCNSkinner(baseGeometry:node.geometry, bones:bones, boneInverseBindTransforms:inverses,
                                      boneWeights:weights, boneIndices:indices)
        }
        func set(_ values: SIMD4<Float>, hidden: Bool) {
            node.isHidden=hidden
            guard !hidden, previous != values else { return }
            previous=values
            material.setValue(NSValue(scnVector4:SCNVector4(values)),forKey:"expressionPose")
        }
    }
    private var motion=FaceMotion()
    private let eyes: Layer, mouth: Layer
    let root = SCNNode()

    init(raw: Data, shaped: Data, triangles _: Data, weights _: Data, boneIDs _: Data, bones: [SCNNode], inverses: [NSValue], resources _: URL) throws {
        let vertices = raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let figure = shaped.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard let head=bones.firstIndex(where:{$0.name?.hasSuffix(":Head")==true}) else { throw PetError("表情缺少头部骨骼") }
        // Recover the head's uniform scale and vertical lift in the fitted rig.
        // A smooth surface over the baked eyelashes avoids jagged gaps along
        // the old ink when a lid moves or the eye follows the pointer.
        var extent: Float = 0, scale: Float = 1, lift: Float = 0
        for i in stride(from:0,to:vertices.count,by:8) where vertices[i+1]>1 && abs(vertices[i])>extent {
            extent=abs(vertices[i])
            scale=figure[i]/vertices[i]
            lift=figure[i+1]-scale*vertices[i+1]
        }
        func layer(_ name:String, _ rect:CGRect) -> Layer {
            var points = [SCNVector3](), normals = [SCNVector3](), uv = [CGPoint]()
            var faces=[Int32](), skinWeights=[Float](), skinIDs=[UInt16]()
            let nx=36, ny=18
            for j in 0...ny {
                for i in 0...nx {
                    let u=Float(i)/Float(nx), v=Float(j)/Float(ny)
                    let x=Float(rect.minX)+Float(rect.width)*u-240
                    let y=Float(rect.minY)+Float(rect.height)*v
                    // Extra clearance at the raised outer lash line.
                    let corner = max(0,abs(x)-95)*0.17*max(0,1-abs(y-287)/35)
                    let z = name=="eye" ? 60.5-0.00143*x*x-0.105*(y-225)+corner : 53.55-0.00344*x*x-0.206*(y-404)
                    let position = SIMD3(x/2400,1.17-y/2400,z/1000)*scale+SIMD3(0,lift,0)
                    points.append(SCNVector3(position))
                    let normal = simd_normalize(SIMD3(position.x*3,name=="eye" ? -0.06 : -0.18,1))
                    normals.append(SCNVector3(normal))
                    uv.append(CGPoint(x:CGFloat(u),y:CGFloat(v)))
                    skinIDs += [UInt16(head),0,0,0]
                    skinWeights += [1,0,0,0]
                    if i>0 && j>0 {
                        let k=Int32(points.count-1), t=k-Int32(nx+1)
                        faces += [t-1,k-1,k,t-1,k,t]
                    }
                }
            }
            let geo = SCNGeometry(sources: [.init(vertices:points), .init(normals:normals), .init(textureCoordinates:uv)],
                                  elements: [.init(indices:faces,primitiveType:.triangles)])
            let material = SCNMaterial()
            material.lightingModel = .blinn
            material.isDoubleSided = false
            material.writesToDepthBuffer = false
            material.diffuse.contents = NSColor.white
            material.shaderModifiers = [.surface:name == "eye" ? Self.lids : Self.lips]
            material.setValue(NSValue(scnVector4:SCNVector4Zero),forKey:"expressionPose")
            let layer=Layer(geometry:geo,material:material)
            let weights = SCNGeometrySource(data:skinWeights.withUnsafeBytes { Data($0) }, semantic:.boneWeights,
                vectorCount:points.count, usesFloatComponents:true, componentsPerVector:4, bytesPerComponent:4, dataOffset:0, dataStride:16)
            let ids = SCNGeometrySource(data:skinIDs.withUnsafeBytes { Data($0) }, semantic:.boneIndices,
                vectorCount:points.count, usesFloatComponents:false, componentsPerVector:4, bytesPerComponent:2, dataOffset:0, dataStride:8)
            layer.bind(bones:bones, inverses:inverses, weights:weights, indices:ids)
            return layer
        }
        eyes = layer("eye", CGRect(x:100,y:222,width:274,height:132))
        mouth = layer("mouth", CGRect(x:181,y:382,width:119,height:52))
        root.addChildNode(eyes.node)
        root.addChildNode(mouth.node)
    }
    init(sharing face: PaintedFace, bones: [SCNNode]) {
        eyes = Layer(sharing:face.eyes)
        mouth = Layer(sharing:face.mouth)
        for (copy,original) in [(eyes,face.eyes),(mouth,face.mouth)] {
            let skin = original.node.skinner!
            copy.bind(bones:bones,inverses:skin.boneInverseBindTransforms!,weights:skin.boneWeights,indices:skin.boneIndices)
            root.addChildNode(copy.node)
        }
    }
    func animate(_ mood: FaceMood, action: PetAction?, clipTime: Double?, at time: Double,
                 blink: Double, opening: Double, speaking: Bool, music: MusicState? = nil, snap: Bool = false) {
        set(motion.sample(mood,action:action,clipTime:clipTime,at:time,blink:blink,opening:opening,speaking:speaking,music:music,snap:snap))
    }
    func apply(_ mood: FaceMood, blink: Double, opening: Double) {
        var still = FaceMotion(initial:mood)
        set(still.sample(mood,action:nil,clipTime:nil,at:1,blink:blink,opening:opening,speaking:false))
    }
    private func set(_ pose:Expression) {
        eyes.set(pose.eyes,hidden:simd_length_squared(pose.eyes)<0.000001)
        mouth.set(pose.lips,hidden:simd_length_squared(pose.lips-Expression(.neutral).lips)<0.0001)
    }

    // Coordinates are pixels in the original frontal bind projection.
    // Fade ink towards profile views where the actual face silhouette takes over.
    // The iris never scales: move both lid margins over the original artwork.
    private static let lids = """
        #pragma arguments
        float4 expressionPose;
        #pragma transparent
        #pragma body
        float2 p = _surface.diffuseTexcoord * float2(274,132) + float2(100,222);
        float u = (abs(p.x-240.0)-78.0)/37.5;
        float d = abs(u);
        float y = p.y;
        float upper=expressionPose.x, lower=expressionPose.y;
        float brow=expressionPose.z, blush=expressionPose.w;
        float arch = sqrt(max(0.0,1.0-u*u));
        float close = clamp(upper+lower,0.0,1.0);
        float center = 307.0-5.0*u;
        float seam = 306.0+11.0*u*u-2.0*u;
        float top = center-31.0*arch+upper*54.0-8.0*brow*(u-0.3);
        float bottom = center+31.0*arch-lower*54.0;
        float shut = smoothstep(0.50,1.0,close);
        top=mix(top,seam,shut);
        bottom=mix(bottom,seam,shut);
        float side=1.0-smoothstep(1.10,1.34,d);
        float mask = smoothstep(254.0,268.0,y)*(1.0-smoothstep(335.0,352.0,y))*side;
        float coverage = 1.0-smoothstep(top-0.5,top+0.5,y)*(1.0-smoothstep(bottom-0.5,bottom+0.5,y));
        float3 skin = mix(float3(0.83,0.46,0.34),float3(0.88,0.51,0.39),smoothstep(270.0,345.0,y));
        float thick = mix(4.15,2.1,shut)*(1.0+0.32*u);
        float lash = 1.0-smoothstep(thick-0.5,thick+0.65,abs(y-top));
        lash *= 1.0-smoothstep(0.82,1.065,d);
        float tail = smoothstep(0.75,0.92,u)*(1.0-smoothstep(0.92,1.12,u));
        float wing = tail*(1.0-smoothstep(1.5,3.2,abs(y-285.0+42.0*(u-0.94)-upper*44.0)))*(1.0-shut);
        lash=max(lash,wing);
        float rim = (1.0-smoothstep(0.25,1.1,abs(y-bottom)))*(1.0-shut)*(1.0-smoothstep(0.50,0.91,d));
        lash = max(lash,0.42*rim);
        float3 col=mix(skin,float3(0.027,0.009,0.006),lash);
        float opacity = max(coverage*mask,lash);
        float crease=(1.0-smoothstep(0.1,1.45,abs(y-top+10.0)))*(1.0-smoothstep(0.33,0.74,d))*(1.0-shut);
        col*=1.0-0.15*crease;
        float cheek = (1.0-smoothstep(0.08,1.0,length(float2((u-0.16)*1.15,(y-341.0)/15.0))))*blush;
        col = mix(col,float3(0.95,0.27,0.25),cheek*0.79);
        opacity=max(opacity,cheek*0.5);
        float b = (u+1.09)/2.015;
        float arc = 264.0-25.0*b-8.0*sin(3.14159*b)+brow*(16.0-19.0*b);
        float width = 2.55*sqrt(max(0.0,sin(3.14159*clamp(b,0.0,1.0))));
        float line = (1.0-smoothstep(width-0.55,width+0.55,abs(y-arc)))*smoothstep(0.0,0.05,b)*(1.0-smoothstep(0.94,1.0,b));
        float band = smoothstep(222.0,231.0,y)*(1.0-smoothstep(260.0,274.0,y))*side;
        opacity=max(opacity,max(line,band));
        col=mix(col,float3(0.064,0.018,0.011),line);
        float boundary=length(float2(u*0.72,(y-296.0)/83.0));
        opacity*=1.0-smoothstep(0.88,1.10,boundary);
        float gleam=1.0-smoothstep(2.2,3.65,length(float2(p.x-(p.x<240.0 ? 161.0:305.0),y-300.0)));
        gleam*=smoothstep(top+3.0,top+6.0,y)*(1.0-smoothstep(bottom-5.0,bottom-3.0,y));
        col=mix(col,float3(1.0,0.96,0.91),gleam);
        opacity=max(opacity,gleam*0.96);
        opacity*=smoothstep(0.0,0.085,close+abs(brow)*0.3+blush*0.1);
        opacity*=smoothstep(0.65,0.78,dot(_surface.normal,_surface.view));
        _surface.diffuse = float4(col*opacity,opacity);
        """
    private static let lips = """
        #pragma arguments
        float4 expressionPose;
        #pragma transparent
        #pragma body
        float2 p = _surface.diffuseTexcoord*float2(119,52)+float2(181,382);
        float curve=expressionPose.x, w=expressionPose.y, opening=expressionPose.z;
        float u=(p.x-240.0)/(w-2.5*opening);
        float d=abs(u), y=p.y;
        float taper=max(0.0,1.0-u*u);
        float seam=408.0+curve*(taper-0.57)-u*expressionPose.w;
        float top=seam-(1.28+9.6*opening)*taper;
        float bottom=seam+(1.28+13.0*opening)*taper;
        float mask=smoothstep(top-0.8,top+0.8,y)*(1.0-smoothstep(bottom-0.8,bottom+0.8,y))*(1.0-smoothstep(0.92,1.02,d));
        float3 skin=float3(0.86,0.51,0.392)-0.032*min(1.0,abs(p.x-240.0)/40.0);
        float tongue=smoothstep(bottom-8.0*opening-1.0,bottom-8.0*opening+1.0,y)*opening;
        float3 ink=mix(float3(0.115,0.022,0.026),float3(0.68,0.17,0.19),tongue);
        float teeth=smoothstep(0.35,0.9,opening)*smoothstep(0.0,9.0,curve)*smoothstep(top+0.4,top+1.4,y)*(1.0-smoothstep(top+3.0*taper,top+3.0*taper+0.8,y));
        ink=mix(ink,float3(0.94,0.86,0.79),teeth);
        float shine=(1.0-smoothstep(0.0,1.0,length(float2(u*2.7,(y-bottom-3.0)*0.62))));
        float3 col = mix(skin,ink,mask)+float3(0.05,0.09,0.08)*shine;
        float alpha = max(mask,1.0-smoothstep(0.62,1.0,length(float2((p.x-240.0)/56.0,(y-408.0)/13.5))));
        alpha*=smoothstep(0.0,0.16,abs(curve-6.0)+opening+abs(w-37.0));
        alpha*=smoothstep(0.64,0.78,dot(_surface.normal,_surface.view));
        _surface.diffuse=float4(col*alpha,alpha);
        """
}
