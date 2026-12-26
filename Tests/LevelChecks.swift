import Foundation

@main
enum LevelChecks {
    static func edge(_ degrees: Double, _ pose: ContactPose = .bottom) -> Measurement {
        let r = LevelMath.degreesToRadians(degrees)
        let vector = pose.downAxis.scaled(cos(r)) - pose.rightAxis.scaled(sin(r))
        let g = Gravity(x: vector.x, y: vector.y, z: 0)
        return Measurement(pose: LevelMath.contact(for: g, previous: nil), gravity: g)
    }
    static func flat(_ degrees: Double, azimuth: Double) -> Measurement {
        let a = LevelMath.degreesToRadians(degrees), b = LevelMath.degreesToRadians(azimuth)
        return Measurement(pose: .faceUp, gravity: Gravity(x: -sin(a)*sin(b), y: -sin(a)*cos(b), z: -cos(a)))
    }
    static func close(_ actual: Double?, _ expected: Double, line: UInt = #line) {
        precondition(abs((actual ?? .infinity) - expected) < 1e-8, "Unexpected value at line " + String(line))
    }
    static func main() {
        checkAccessPolicy()
        checkDelivery()
        checkScreenProjection()
        let name = "inlevel.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(-2.0, forKey: "portraitEdgeCalibration")
        defaults.set(-3.347, forKey: "matchPortraitEdge")
        defaults.set(true, forKey: "matchPortraitEdgeSaved")
        let store = LevelSettings(defaults: defaults)
        let a = edge(5.347), b = edge(5.475)
        close(LevelMath.absoluteAngle(store.legacy[.bottom]!), 5.347)
        close(LevelMath.level(a, zero: store.zeros[.bottom], screen: .portrait).valueDegrees, 3.347)
        store.save(a, mode: .match)
        store.save(b, mode: .level)
        let loaded = LevelSettings(defaults: defaults)
        for screen in ScreenOrientation.allCases {
            let result = LevelMath.match(b, reference: loaded.reference, screen: screen)
            close(result.valueDegrees, 0.128)
            precondition(result.target != result.live && result.status == "Match Error")
            close(LevelMath.match(a, reference: b, screen: screen).valueDegrees, -0.128)
            let exact = LevelMath.match(a, reference: loaded.reference, screen: screen)
            precondition(exact.status == "Matched" && exact.target == exact.live)
            close(LevelMath.level(b, zero: loaded.zeros[b.pose], screen: screen).valueDegrees, 0)
        }
        let f = flat(34, azimuth: 90), shifted = flat(34.128, azimuth: 90)
        close(LevelMath.match(shifted, reference: f, screen: .portrait).valueDegrees, 0.128)
        close(LevelMath.level(shifted, zero: f.gravity, screen: .portrait).valueDegrees, 0.128)
        precondition(LevelMath.match(flat(34, azimuth: 0), reference: f, screen: .portrait).valueDegrees! > 40)
        precondition(LevelMath.match(f, reference: a, screen: .portrait).valueDegrees == nil)
        precondition(LevelMath.match(a, reference: nil, screen: .portrait).target == nil)
        close(LevelMath.match(edge(94), reference: a, screen: .portrait).valueDegrees, 94-5.347)
        close(LevelMath.shortestAngle(359.5), -0.5)
        close(LevelMath.slopePercent(degrees: -45), -100)
        precondition(LevelMath.slopePercent(degrees: 90) == nil)
        precondition(LevelMath.degreesText(-0.00001) == "0.000°")
        precondition(LevelMath.degreesText(0.128) == "+0.128°")
        for pose in ContactPose.allCases {
            let sample = pose.isFlat ? Measurement(pose: pose, gravity: Gravity(x: 0, y: 0, z: pose == .faceUp ? -1 : 1)) : edge(3, pose)
            var filter = MotionFilter()
            precondition(filter.update(sample.gravity, at: 10)?.pose == pose)
            precondition(filter.update(sample.gravity, at: 9) == nil)
            store.save(sample, mode: .level)
            let persisted = LevelSettings(defaults: defaults)
            close(LevelMath.level(sample, zero: persisted.zeros[pose], screen: .portrait).valueDegrees, 0)
        }
        store.save(f, mode: .match)
        precondition(LevelSettings(defaults: defaults).reference?.pose == .faceUp)

        store.resetCalibration()
        precondition(store.zeros.isEmpty)
        let reset = LevelSettings(defaults: defaults)
        precondition(reset.zeros.isEmpty && reset.reference == store.reference && reset.legacy == store.legacy)
        close(LevelMath.level(b, zero: reset.zeros[b.pose], screen: .portrait).valueDegrees, 5.475)
        reset.save(b, mode: .level)
        let recalibrated = LevelSettings(defaults: defaults)
        precondition(recalibrated.zeros.count == 1)
        close(LevelMath.level(b, zero: recalibrated.zeros[b.pose], screen: .portrait).valueDegrees, 0)
        precondition(LevelMath.match(f, reference: a, screen: .portrait).status.isEmpty)

        recalibrated.resetReference()
        let clearedReference = LevelSettings(defaults: defaults)
        precondition(recalibrated.reference == nil && recalibrated.legacy.isEmpty)
        precondition(clearedReference.reference == nil && clearedReference.legacy.isEmpty)
        precondition(clearedReference.zeros == recalibrated.zeros)

        print("Level, Match and purchase access regression checks passed.")
    }
    static func checkScreenProjection() {
        // High side on screen should remain rightward as we rotate onto each edge.
        let cases: [(ScreenOrientation, ContactPose)] = [
            (.portrait, .bottom), (.upsideDown, .top), (.landscapeLeft, .right), (.landscapeRight, .left)
        ]
        for (orientation, pose) in cases {
            let reading = LevelMath.level(edge(3, pose), zero: nil, screen: orientation)
            close(reading.direction?.x, 3)
            close(reading.direction?.y, 0)
            let target = LevelMath.match(edge(5.475, pose), reference: edge(5.347, pose), screen: orientation)
            close(target.valueDegrees, 0.128)
            close(target.target?.x, 5.347)
            close(target.live?.x, 5.475)
        }
        precondition(LevelMath.slopeText(45) == "+100.00%")
        precondition(LevelMath.slopeText(-90) == "Vertical")
        close(LevelMath.shortestAngle(-359.875), 0.125)
    }

    static func checkDelivery() {
        precondition(LevelProduct.trial.rawValue == "au.h-v.in.level.trial")
        precondition(LevelProduct.full.rawValue == "au.h-v.in.level.full")
        precondition(LevelProduct.trial.accepts(price: 0, nonConsumable: true))
        precondition(!LevelProduct.trial.accepts(price: 1, nonConsumable: true))
        precondition(!LevelProduct.trial.accepts(price: 0, nonConsumable: false))
        precondition(LevelProduct.full.accepts(price: 5, nonConsumable: true))
        precondition(!LevelProduct.full.accepts(price: 5, nonConsumable: false))
        precondition(!LevelProduct.full.accepts(price: 0, nonConsumable: true))

        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = start.addingTimeInterval(1_209_600)
        let active = LevelAccessStatus.ready.delivering(.trial, originalDate: start, now: start)
        precondition(active == .trial(until: end))
        precondition(active.delivering(.trial, originalDate: end, now: end) == .expired)
        precondition(LevelAccessStatus.checking.delivering(.trial, originalDate: start, now: end) == .expired)
        let statuses: [LevelAccessStatus] = [.checking, .unavailable, .ready, active, .expired, .unlocked]
        for state in statuses {
            precondition(state.offersTrial == (state == .ready))
            precondition(state.canBuyFull == (state == .ready || state == .expired))
            let paid = state.delivering(.full, originalDate: end, now: end)
            precondition(paid == .unlocked)
            precondition(paid.delivering(.trial, originalDate: start, now: end) == .unlocked)
        }
        for malformed in ["", ".1", "0", "-1", "1.", "7.beta", "7..2", "1.2.3.4"] {
            precondition(!LevelAccessStatus.isLegacyPurchase(originalBuild: malformed))
        }
    }

    static func checkAccessPolicy() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = start.addingTimeInterval(14 * 24 * 60 * 60)

        precondition(LevelAccessStatus.isLegacyPurchase(originalBuild: "7"))
        precondition(LevelAccessStatus.isLegacyPurchase(originalBuild: "999.1"))
        precondition(!LevelAccessStatus.isLegacyPurchase(originalBuild: "1000"))
        precondition(!LevelAccessStatus.isLegacyPurchase(originalBuild: "1001"))
        precondition(!LevelAccessStatus.isLegacyPurchase(originalBuild: "unknown"))

        let activeTrial = LevelAccessStatus.resolve(
            hasFullAccess: false, originalPaidPurchase: false, trialStart: start,
            appVerified: true, now: end.addingTimeInterval(-1)
        )
        precondition(activeTrial == .trial(until: end) && activeTrial.allowsMeasurements)

        // A restored trial uses the same purchase date, even if the app transaction is unavailable.
        for appVerified in [false, true] {
            let expiredTrial = LevelAccessStatus.resolve(
                hasFullAccess: false, originalPaidPurchase: false, trialStart: start,
                appVerified: appVerified, now: end
            )
            precondition(expiredTrial == .expired && !expiredTrial.allowsMeasurements)
        }

        let boughtAfterExpiry = LevelAccessStatus.resolve(
            hasFullAccess: true, originalPaidPurchase: false, trialStart: start,
            appVerified: false, now: end
        )
        precondition(boughtAfterExpiry == .unlocked && boughtAfterExpiry.allowsMeasurements)
        precondition(LevelAccessStatus.resolve(
            hasFullAccess: false, originalPaidPurchase: true, trialStart: nil,
            appVerified: true, now: end
        ) == .unlocked)
        precondition(LevelAccessStatus.resolve(
            hasFullAccess: false, originalPaidPurchase: false, trialStart: nil,
            appVerified: true, now: end
        ) == .ready)
        precondition(LevelAccessStatus.resolve(
            hasFullAccess: false, originalPaidPurchase: false, trialStart: nil,
            appVerified: false, now: end
        ) == .unavailable)
    }
}
