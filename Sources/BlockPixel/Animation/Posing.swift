import Foundation
import simd

extension Project {
    /// Pose de una animación en `time`, con la cinemática inversa ya resuelta.
    func pose(animation: Animation, time: Double, muted: Set<String> = []) -> Pose {
        var pose = Pose()
        add(animation, time: time, to: &pose, muted: muted)
        solveIK(animation, &pose)
        return pose
    }

    /// Suma varias animaciones a la vez.
    func pose(animations: [Animation], time: Double) -> Pose {
        var pose = Pose()
        for animation in animations { add(animation, time: time, to: &pose) }
        for animation in animations { solveIK(animation, &pose) }
        return pose
    }

    private func add(_ animation: Animation, time: Double, to pose: inout Pose, muted: Set<String> = []) {
        // Una animación de una sola pasada deja de actuar al terminar.
        guard animation.loop != .once || animation.length == 0 || time <= animation.length else { return }
        let context = Molang.Context(time: animation.localTime(time), length: animation.length)
        let weight = animation.blendWeight.isEmpty ? 1 : max(0, Molang.evaluate(animation.blendWeight, context))
        let loops = animation.loop == .loop
        for animator in animation.animators where nodes[animator.id] != nil && !muted.contains(animator.id) {
            var offset = animation.override ? Pose.Offset() : pose.offsets[animator.id] ?? Pose.Offset()
            func sample(_ channel: Channel) -> V3? { animator.sample(channel, time: context.time, loops: loops, context: context) }
            if let value = sample(.rotation) { offset.rotation += value * weight }
            if let value = sample(.position) { offset.position += value * weight }
            if let value = sample(.scale) {
                let scale = 1 + (value - 1) * weight
                // Una escala exactamente nula deja la matriz sin inversa.
                for axis in 0..<3 { offset.scale[axis] *= scale[axis] == 0 ? 0.00001 : scale[axis] }
            }
            offset.globalRotation = offset.globalRotation || animator.rotationGlobal
            pose.offsets[animator.id] = offset
        }
    }

    // MARK: Cinemática inversa

    /// Huesos que mueve un objeto nulo, de la raíz a la punta, sin incluir el objetivo.
    func ikChain(_ id: NodeID) -> [NodeID] {
        guard let ik = nodes[id]?.ik, let target = nodes[ik.target] else { return [] }
        // Sin origen elegido, la cadena llega hasta el grupo que contiene al objeto nulo.
        let stop = ik.source.isEmpty ? nodes[id]!.parent : ik.source
        guard stop == nil || isDescendant(ik.target, of: stop!) else { return [] }
        var chain: [NodeID] = [], current = target.parent
        while let bone = current, bone != stop {
            chain.append(bone)
            current = nodes[bone]?.parent
        }
        if !ik.source.isEmpty { chain.append(ik.source) }
        return chain.reversed()
    }

    /// Los controles que dependen de otra cadena se resuelven después que ella.
    private func sortedControls(_ animation: Animation) -> [NodeID] {
        var remaining = animation.animators.filter { !$0.keyframes.isEmpty && nodes[$0.id]?.ik != nil && !ikChain($0.id).isEmpty }.map(\.id), sorted: [NodeID] = []
        let chains = Dictionary(uniqueKeysWithValues: remaining.map { ($0, ikChain($0) + [nodes[$0]!.ik!.target]) })
        func depends(_ a: NodeID, _ b: NodeID) -> Bool {
            let anchors = [a, nodes[a]!.ik!.pole, chains[a]![0]]
            return a != b && anchors.contains { anchor in chains[b]!.contains { isDescendant(anchor, of: $0) } }
        }
        while !remaining.isEmpty {
            let next = remaining.first { a in !remaining.contains { depends(a, $0) } } ?? remaining[0]
            sorted.append(next)
            remaining.removeAll { $0 == next }
        }
        return sorted
    }

    private func solveIK(_ animation: Animation, _ pose: inout Pose) {
        for control in sortedControls(animation) {
            guard let ik = nodes[control]?.ik else { continue }
            var world = worldMatrices(pose: pose)
            guard let goal = world[control]?.translation, let targetRotation = world[ik.target]?.rotation else { continue }
            // Los huesos de la cadena parten de su reposo: sus propios keyframes de giro no cuentan.
            var chain = ikChain(control)
            for bone in chain + [ik.target] { pose.offsets[bone]?.rotation = .zero }
            world = worldMatrices(pose: pose)
            // Un hueso sin largo no tiene hacia dónde girar.
            chain = chain.enumerated().filter { i, bone in
                let next = i + 1 < chain.count ? chain[i + 1] : ik.target
                return (world[bone]!.translation - world[next]!.translation).length > 1e-4
            }.map(\.element)
            guard !chain.isEmpty else { continue }

            /// Dirección de un punto vista desde el hueso, en el espacio de su padre.
            func direction(_ bone: NodeID, to point: V3) -> V3 {
                let parent = nodes[bone]!.parent.flatMap { world[$0] } ?? .identity
                return (parent.inverse.point(point) - parent.inverse.point(world[bone]!.translation)).normalizedOrZero
            }
            var joints = (chain + [ik.target]).map { world[$0]!.translation }
            let before = chain.indices.map { direction(chain[$0], to: joints[$0 + 1]) }
            // El pequeño corrimiento es el del original: evita que el polo quede justo sobre el eje.
            let pole = ik.pole.isEmpty ? nil : world[ik.pole].map { $0.translation + V3(0.0017, 0, 0.0017) }
            Project.fabrik(&joints, target: goal, pole: pole)

            for (i, bone) in chain.enumerated() {
                let turn = Quat(shortestFrom: before[i], to: direction(bone, to: joints[i + 1]))
                pose.rotations[bone] = (turn * nodes[bone]!.orientation()).normalized
                world = worldMatrices(pose: pose)
            }
            if ik.lockTargetRotation, nodes[ik.target]?.kind.canHaveChildren == true, let parent = nodes[ik.target]?.parent, let matrix = world[parent] {
                pose.rotations[ik.target] = (matrix.rotation.inverse * targetRotation).normalized
            }
        }
    }

    /// Lleva la punta de la cadena a `target` conservando los largos.
    private static func fabrik(_ joints: inout [V3], target: V3, pole: V3?) {
        let n = joints.count, root = joints[0], lengths = (1..<n).map { (joints[$0] - joints[$0 - 1]).length }
        let reach = lengths.reduce(0, +), distance = (target - root).length
        func step(_ from: V3, _ to: V3, _ length: Double) -> V3 { from + (to - from) * (length / max((to - from).length, 0.0001)) }
        /// Parte de `v` perpendicular a la recta que va de la raíz al objetivo.
        func perpendicular(_ v: V3, _ axis: V3) -> V3 { v - axis * simd_dot(v, axis) }

        if distance > reach {
            for i in 0..<(n - 1) { joints[i + 1] = step(joints[i], target, lengths[i]) }
            return
        }
        let axis = (target - root).normalizedOrZero
        let bend = (1..<max(1, n - 1)).map { perpendicular(joints[$0] - root, axis).length }.max() ?? 0
        if n > 2, axis != .zero {
            // Una cadena recta hacia el objetivo no se doblaría sola: se inclina hacia el polo, o hacia un lado si no hay.
            var side = V3.zero
            if let pole { if bend <= reach * 0.05 { side = perpendicular(pole - root, axis).normalizedOrZero } }
            else if bend < 1e-6, distance < reach - 1e-6 { side = simd_cross(axis, abs(axis.y) < 0.9 ? V3.unitY : V3.unitX).normalizedOrZero }
            for i in 1..<(n - 1) { joints[i] += side * min(lengths[i - 1], lengths[i]) * 0.25 }
        }
        for _ in 0..<100 where (target - joints[n - 1]).length > 0.001 {
            joints[n - 1] = target
            for i in stride(from: n - 2, through: 0, by: -1) { joints[i] = step(joints[i + 1], joints[i], lengths[i]) }
            joints[0] = root
            for i in 0..<(n - 1) { joints[i + 1] = step(joints[i], joints[i + 1], lengths[i]) }
        }
        guard let pole, n > 2, distance < reach else { return }
        let line = (joints[n - 1] - root).normalizedOrZero
        let current = perpendicular(joints[(n - 1) / 2] - root, line).normalizedOrZero, wanted = perpendicular(pole - root, line).normalizedOrZero
        guard current != .zero, wanted != .zero else { return }
        let turn = Quat(shortestFrom: current, to: wanted)
        for i in 1..<(n - 1) { joints[i] = root + turn.act(joints[i] - root) }
    }

    /// Convierte la cinemática inversa en keyframes de rotación normales.
    func bakingIK(_ animation: Animation, rate: Double) -> Animation {
        var result = animation
        let controllers = animation.animators.filter { nodes[$0.id]?.ik != nil && !$0.keyframes.isEmpty }.map(\.id)
        let bones = Set(controllers.flatMap(ikChain))
        guard !bones.isEmpty, rate > 0 else { return animation }
        let steps = max(1, Int(saturating: (animation.length * rate).rounded()))
        for bone in bones.sorted() {
            guard let node = nodes[bone] else { continue }
            let index = result.animatorIndex(for: node)
            result.animators[index].keyframes.removeAll { $0.channel == .rotation }
            var previous = V3.zero
            for step in 0...steps {
                let time = min(animation.length, Double(step) / rate)
                guard let rotation = pose(animation: animation, time: time).rotations[bone] else { continue }
                let value = rotation.eulerZYX(near: node.rotation + previous) - node.rotation
                previous = value
                result.animators[index].keyframes.append(Keyframe(channel: .rotation, time: roundTo(time, 4), value: roundTo(value, 4)))
            }
        }
        result.animators.removeAll { controllers.contains($0.id) }
        return result
    }

    /// Vértices de una malla en el mundo, deformados por los huesos de su armature.
    func skinnedPoints(_ id: NodeID, pose: Pose) -> [V3] {
        guard let mesh = nodes[id]?.mesh else { return [] }
        let world = worldMatrices(pose: pose), matrix = world[id] ?? .identity
        guard let armature = armature(of: id) else { return mesh.points.map(matrix.point) }
        let rest = worldMatrices(), root = world[armature]!, rootRest = rest[armature]!
        let bones = subtree(armature).filter { nodes[$0]?.bone != nil }
        let joints = bones.map { world[$0]! * rest[$0]!.inverse * rootRest * root.inverse }
        return mesh.points.indices.map { i in
            let p = matrix.point(mesh.points[i]), key = Bone.weightKey(mesh: id, vertex: mesh.keys[i])
            let weights = bones.enumerated().compactMap { j, bone in nodes[bone]!.bone!.weights[key].map { (j, $0) } }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(4)
            let total = weights.reduce(0) { $0 + $1.1 }
            return total > 0 ? weights.reduce(V3.zero) { $0 + joints[$1.0].point(p) * ($1.1 / total) } : p
        }
    }
}
