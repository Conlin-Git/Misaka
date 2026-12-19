import AppKit
import SceneKit

/// Plays every action at 60 fps with spring bones and checks they stay stable, move, settle and never
/// sink the skirt or hair deeper into the legs, hands or head than the animation itself.
func checkSprings(_ view: PetView) throws {
    view.preview = true
    view.show(nil,profile:.original)
    guard let rig = view.springs else { throw PetError("验证失败 · 内置角色应有弹簧骨骼") }
    let names = Set(rig.names)
    // Only bones that carry mesh swing; the calf and waist skirt bones of the built-in model carry almost none.
    try check(["SkirtFollow_LeftUpLeg","SkirtBack_LeftUpLeg","SkirtFollow_RightUpLeg","SkirtBack_RightUpLeg",
               "SkirtFollow_Hips","SkirtBack_Hips","Fringe_R","HairSide_L","HairSide_R","HairBack"].allSatisfy(names.contains),"带动网格的裙摆和头发骨骼加入弹簧")
    try check(!names.contains("ShirtHem"),"一体校服不用分体上衣的下摆弹簧")
    try check(!names.contains { GarmentFitter.isBodyBone($0) },"身体骨骼不参与弹簧")
    try check(rig.capsules.count >= 7,"双腿、双手、头和胸口作为碰撞体")
    let player = view.player
    var time = 1000.0
    var widest: Float = 0, deepest: Float = 0, runSwing: Float = 0, runFrames = 0, broken = 0
    var moving = Set<String>()
    let limit = SpringRig.Settings.hair.maxAngle+0.001
    for action in PetAction.allCases {
        player.play(action,at:time)
        let end = time+player.character.duration(action)+player.entryDuration+0.6
        while time < end {
            time += 1.0/60
            view.tick(time)
            widest = max(widest,rig.lastSwing)
            if action == .run { moving.formUnion(rig.swings.compactMap { $0.value > 0.01 ? $0.key : nil }) }
            deepest = max(deepest,rig.extraDepth)
            if !rig.lastSwing.isFinite { broken += 1 }
            if action == .run && player.action == .run { runSwing += rig.lastSwing; runFrames += 1 }
        }
    }
    let skirtBones = rig.names.filter { $0.lowercased().contains("skirt") }
    player.returnToIdle(at:time)
    for _ in 0..<120 { time += 1.0/60; view.tick(time) }
    let settled = rig.lastSwing
    // Cost of the springs alone, per frame, while running.
    player.play(.run,at:time,repeating:true)
    var spent = 0.0
    for _ in 0..<600 {
        time += 1.0/60
        player.tick(time)
        let start = Date()
        rig.update(time)
        spent += Date().timeIntervalSince(start)
    }
    print(String(format:"弹簧每帧耗时 %.3f 毫秒（跑步，600 帧平均）",spent/600*1000))
    let degrees: (Float) -> Float = { $0*180/Float.pi }
    print(String(format:"弹簧骨骼 %d 根（裙摆 %d 根）：最大摆角 %.1f°，跑步平均摆角 %.1f°，静止 2 秒后 %.2f°，比动画多插进碰撞体最多 %.1f mm",
                 rig.names.count,skirtBones.count,degrees(widest),degrees(runSwing/Float(max(1,runFrames))),degrees(settled),deepest*1000))
    try check(["HairSide_L","HairSide_R","HairBack"].allSatisfy(moving.contains),"跑步时两侧发尾、后发均有独立摆动")
    try check(broken == 0,"全部动作中弹簧没有出现无效数值")
    try check(widest <= limit,"摆角不超过上限，没有失控")
    try check(runSwing/Float(max(1,runFrames)) > 2*Float.pi/180,"跑步时裙摆和头发有惯性摆动")
    try check(settled < 1*Float.pi/180,"停下 2 秒后回到动画姿势")
    try check(deepest <= 0.0031,"裙摆和头发插进腿、手、头的深度不超过动画本身 3 毫米")
}
