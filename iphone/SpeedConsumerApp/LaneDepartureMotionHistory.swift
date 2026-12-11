import Foundation

/// Bounded, serial-use history. Times must share the camera's monotonic clock.
/// Record measured three-axis angular-speed magnitude, not a boolean guess.
final class LaneDepartureMotionHistory {
    private struct Fix {
        let time: Double
        let speed: Double
        let course: Double
        let accuracy: Double
    }
    private struct Rotation { let time: Double; let rate: Double }
    private var fixes: [Fix] = []
    private var rotations: [Rotation] = []

    func reset() { fixes.removeAll(); rotations.removeAll() }

    func recordFix(timeSeconds: Double, speed: Double, course: Double, courseAccuracy: Double) {
        guard timeSeconds.isFinite, timeSeconds >= 0 else { fixes.removeAll(); return }
        if let previous = fixes.last, timeSeconds < previous.time { fixes.removeAll() }
        if fixes.last?.time == timeSeconds { fixes.removeLast() }
        fixes.append(Fix(time: timeSeconds, speed: speed, course: course, accuracy: courseAccuracy))
        fixes.removeAll { timeSeconds - $0.time > 6 }
        if fixes.count > 64 { fixes.removeFirst(fixes.count - 64) }
    }

    func recordRotation(timeSeconds: Double, rateDegreesPerSecond: Double) {
        guard timeSeconds.isFinite, timeSeconds >= 0 else { rotations.removeAll(); return }
        if let previous = rotations.last, timeSeconds < previous.time { rotations.removeAll() }
        if rotations.last?.time == timeSeconds { rotations.removeLast() }
        rotations.append(Rotation(time: timeSeconds, rate: rateDegreesPerSecond))
        rotations.removeAll { timeSeconds - $0.time > 2 }
        if rotations.count > 128 { rotations.removeFirst(rotations.count - 128) }
    }

    func motion(at time: Double) -> LaneDepartureMotion? {
        guard time.isFinite, time >= 0,
              let currentIndex = fixes.lastIndex(where: { $0.time <= time }), currentIndex > 0 else { return nil }
        let current = fixes[currentIndex]
        let prior = fixes[currentIndex - 1]
        let interval = current.time - prior.time
        guard time - current.time <= 1.1, interval >= 0.2, interval <= 2,
              valid(current), valid(prior),
              let rotationIndex = rotations.lastIndex(where: { $0.time <= time }) else { return nil }
        let latestRotation = rotations[rotationIndex]
        guard time - latestRotation.time <= 0.35, valid(latestRotation) else { return nil }
        var stable = false
        var oldestRotationTime = latestRotation.time
        if latestRotation.rate <= 5 {
            var samples = 1
            if rotationIndex > 0 {
                for index in stride(from: rotationIndex - 1, through: 0, by: -1) {
                    let rotation = rotations[index]
                    guard valid(rotation), rotation.rate <= 5, oldestRotationTime - rotation.time <= 0.15 + 1e-9 else { break }
                    oldestRotationTime = rotation.time
                    samples += 1
                    if latestRotation.time - oldestRotationTime + 1e-9 >= 0.3, samples >= 3 { stable = true; break }
                }
            }
        }
        var delta = current.course - prior.course
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        return LaneDepartureMotion(timeSeconds: min(prior.time, oldestRotationTime),
                                   speedMetersPerSecond: current.speed,
                                   headingAccuracyDegrees: max(current.accuracy, prior.accuracy),
                                   turnRateDegreesPerSecond: delta / interval, cameraStable: stable)
    }

    private func valid(_ fix: Fix) -> Bool {
        fix.speed.isFinite && fix.speed >= 0 && fix.speed <= 80 && fix.course.isFinite && fix.course >= 0 &&
        fix.course < 360 && fix.accuracy.isFinite && fix.accuracy >= 0 && fix.accuracy <= 15
    }

    private func valid(_ rotation: Rotation) -> Bool { rotation.rate.isFinite && rotation.rate >= 0 }
}
