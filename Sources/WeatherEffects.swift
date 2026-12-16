import SceneKit
import simd

/// Local animation tuning, in km/h. A wind from the west blows towards screen right.
struct Breeze: Equatable {
    let speed, gust, from: Double
    static let calm = Breeze(speed:0,gust:0,from:0)
    static let demo = Breeze(speed:56,gust:83,from:270)
    var strong: Bool { speed >= 40 || gust >= 55 }
    var direction: SIMD3<Float> {
        let azimuth = Float(from * .pi/180)
        return SIMD3(-sin(azimuth),0,cos(azimuth))
    }
    func pressure(at time: Double) -> Float {
        let phase = time.truncatingRemainder(dividingBy:5.8)
        let surge = simd_smoothstep(0.3,1.12,phase)*(1-simd_smoothstep(1.35,3.3,phase))
        let base = min(0.8,max(0,(speed-8)/60))
        let peak = min(1,max(base,(gust-8)/62))
        return Float(min(1,(base+(peak-base)*surge)*(0.92+0.08*sin(time*7.8)+0.06*sin(time*12.1))))
    }
}

/// Camera-local weather follows the pet, including when the user orbits the model.
/// Precipitation stays behind the character and never extends beyond her own panel.
final class WeatherEffects {
    private typealias V = SIMD3<Float>
    private let group = SCNNode()
    private var cloud: SCNNode?, sun: SCNNode?, bolt: SCNNode?
    private var drops = [SCNNode](), streaks = [SCNNode]()
    private var state: Sky?
    private var windy = false
    private var epoch = 0.0
    private static func tint(_ rgb: Int) -> NSColor {
        NSColor(srgbRed:CGFloat(rgb>>16)/255,green:CGFloat((rgb>>8)&255)/255,blue:CGFloat(rgb&255)/255,alpha:1)
    }
    @discardableResult private func shape(_ geometry: SCNGeometry, _ rgb:Int, _ p:V, on root:SCNNode,
                                          lit:Bool = false) -> SCNNode {
        let material = SCNMaterial()
        material.lightingModel = lit ? .lambert : .constant
        material.diffuse.contents = Self.tint(rgb)
        material.writesToDepthBuffer = lit
        geometry.materials = [material]
        let node = SCNNode(geometry:geometry)
        node.simdPosition = p
        root.addChildNode(node)
        return node
    }
    private func link(_ a:V,_ b:V,_ radius:CGFloat,_ rgb:Int,on root:SCNNode) {
        let length = CGFloat(simd_distance(a,b))
        let node = shape(SCNCapsule(capRadius:radius,height:length+2*radius),rgb,(a+b)*0.5,on:root)
        node.simdOrientation = simd_quatf(from:V(0,1,0),to:simd_normalize(b-a))
    }
    private func build(_ sky: Sky?, strong: Bool) {
        group.childNodes.forEach { $0.removeFromParentNode() }
        cloud = nil; sun = nil; bolt = nil
        drops = []; streaks = []
        if sky == .clear {
            let disk = SCNNode()
            disk.name = "weather-sun"
            group.addChildNode(disk)
            sun = disk
            shape(SCNSphere(radius:0.068),0xffb435,.zero,on:disk)
            shape(SCNSphere(radius:0.058),0xffdf65,V(-0.004,0.004,0.019),on:disk)
            for i in 0..<10 {
                let a = Float(i)*Float.pi/5
                let ray = V(cos(a),sin(a),0)
                link(ray*0.088,ray*0.108,0.0065,0xffbb38,on:disk)
            }
        }
        if sky == .cloudy || sky?.raining == true || sky == .snow || sky == .gale {
            let bank = SCNNode()
            bank.name = "weather-cloud"
            group.addChildNode(bank)
            cloud = bank
            if sky?.raining == true { bank.simdScale = V(0.95,0.62,1) }
            let dark = sky == .thunder || sky == .gale
            let rgb = dark ? 0x535879 : sky == .snow ? 0xc2def2 : 0x8192b4
            for p in [V(-0.105,-0.008,0),V(-0.054,0.014,0),V(0.022,0.032,0),V(0.098,-0.004,0),
                      V(-0.006,-0.017,0.025)] {
                let puff = shape(SCNSphere(radius:0.064),rgb,p,on:bank,lit:true)
                puff.simdScale = p.z > 0 ? V(1.78,0.72,1) : V(1,1,1)
            }
            if sky == .thunder {
                let flash = SCNNode()
                flash.name = "weather-lightning"
                bank.addChildNode(flash)
                bolt = flash
                flash.simdPosition.x = -0.102
                flash.simdScale.y = 1.5
                let points = [V(0.02,-0.037,0.05),V(-0.04,-0.12,0.05),V(0.013,-0.112,0.05),V(-0.043,-0.21,0.05)]
                for (a,b) in zip(points,points.dropFirst()) {
                    link(a,b,0.012,0xffab32,on:flash)
                    let front = V(0,0,0.016)
                    link(a+front,b+front,0.006,0xfff7ad,on:flash)
                }
            }
        }
        if sky?.raining == true || sky == .snow {
            let snow = sky == .snow
            let geometry: SCNGeometry = snow ? SCNSphere(radius:0.006) : SCNCapsule(capRadius:0.003,height:0.045)
            let template = shape(geometry,snow ? 0xddefff : 0x75c9fa,.zero,on:group)
            template.name = "weather-drop"
            drops = [template]
            for i in 1..<(sky == .thunder ? 52 : 36) {
                let copy = template.clone()
                copy.simdScale = V(repeating:0.65+Float(i%6)*0.09)
                group.addChildNode(copy)
                drops.append(copy)
            }
        }
        if strong {
            // Rounded, tapered streamlines, with a curled leading edge on alternate gusts.
            for i in 0..<7 {
                let node = SCNNode()
                node.name = "weather-streak"
                group.addChildNode(node)
                var previous = V(-0.105,0,0)
                for j in 1...8 {
                    let u = Float(j)/8
                    let p = V(-0.105+u*0.17,0.012*sin(u * .pi),0)
                    link(previous,p,CGFloat(0.001+u*0.0023),0x89bdde,on:node)
                    previous = p
                }
                if i % 2 == 0 {
                    for j in 1...12 {
                        let a = Float(j)*0.41
                        let p = V(0.065+0.024*sin(a),0.024*(1-cos(a)),0)
                        link(previous,p,0.003,0x89bdde,on:node)
                        previous = p
                    }
                }
                streaks.append(node)
            }
        }
    }
    func update(sky: Sky?, wind: Breeze, camera: SCNNode, time: Double) {
        if sky != state || windy != wind.strong {
            state = sky; windy = wind.strong; epoch = time
            build(sky,strong:windy)
            if group.childNodes.isEmpty { group.removeFromParentNode() }
            else if group.parent == nil { camera.addChildNode(group) }
        }
        guard group.parent != nil else { return }
        let t = Float((time-epoch).truncatingRemainder(dividingBy:120))
        let pressure = wind.pressure(at:time)
        let push = wind.direction.x*pressure
        sun?.simdPosition = V(0.285,0.62+0.014*sin(t*1.4),-3.5)
        sun?.simdEulerAngles.z = t*0.22
        let drift = 0.02*sin(t*0.86)
        cloud?.simdPosition = sky?.raining == true
            ? V(-0.20+drift,0.728+0.004*sin(t*2),-3.5)
            : V(-0.335+drift,0.652+0.01*sin(t*2),-3.5)
        if let bolt {
            let phase = t.truncatingRemainder(dividingBy:6)
            bolt.opacity = CGFloat(1-simd_smoothstep(Float(0.9),1.55,phase))
        }
        let snow = sky == .snow
        for (i,drop) in drops.enumerated() {
            let speed:Float = (snow ? 0.18 : 0.91)+Float(i%4)*(snow ? 0.017 : 0.085)
            let phase = (Float(i)*0.618+t*speed).truncatingRemainder(dividingBy:1)
            let x = Float((i*29)%53)/53 - 0.5
            let drift = snow ? 0.041*sin(phase*7+Float(i)) : -0.054*phase
            drop.simdPosition = V(x+push*0.28*(phase-0.5)+drift,0.654-phase*1.34,-3.46)
            drop.simdEulerAngles.z = push*0.25-0.045
            drop.opacity = CGFloat(0.83*min(1,phase*12,(1-phase)*9))
        }
        for (i,node) in streaks.enumerated() {
            let phase = (t*(0.91+Float(i%3)*0.21)+Float(i)*0.317).truncatingRemainder(dividingBy:1)
            let side: Float = wind.direction.x < 0 ? -1 : 1
            node.simdScale = V(side,1,1)
            node.simdPosition = V((phase-0.5)*1.08*side,-0.56+Float(i)*0.16+0.025*sin(phase*6),-3.5)
            node.opacity = CGFloat(pressure*0.82*max(0,sin(phase * .pi)))
        }
    }
}
