import XCTest
@testable import ERoast

final class PIDTunerEngineTests: XCTestCase {

    private func makeDefaultParams() -> MachineParams {
        var params = MachineParams(from: nil)
        params.pidCycle = 1000
        params.paramP = 6
        params.paramI = 1
        params.paramD = 8
        params.windDelay = 30
        params.minWindPower = 45
        params.hotPowerLimit = 100
        return params
    }

    /// 用风火双输入热风炉物理模型（火力加热 + 风力增大加速散热/降低热增益）端到端验证全部 5 阶段收敛。
    func testFullWindAndFireTakeoverConvergesAndProfilesWindSensitivity() {
        var engine = PIDTunerEngine()
        let orig = makeDefaultParams()
        var config = PIDTunerEngine.Config()
        config.setpointTemp = 160
        config.style = .balanced

        let startCmds = engine.start(config: config, originalParams: orig, hardwareMinWindPercent: 55)
        // 起步阶段应锁定安全低风（max(50%, R28=55%) = 55%）配高火快升
        XCTAssertEqual(engine.minSafeWindPercent, 55, accuracy: 0.01)
        XCTAssertEqual(startCmds, [.startHeating(windRaw: 550, fireRaw: 850)])

        var temp = 20.0
        var fireQueue = Array(repeating: 85.0, count: 3)
        var commandedFire = 85.0
        var commandedWind = 55.0
        var pidEnabled = false
        var pidTarget = 160.0
        var activeParams = orig
        var integral = 0.0
        var prevError = 0.0
        let firmwareScaleP = 0.6

        var sawWindProbe = false
        var sawWindCommands = 0
        var sawStopHeating = false
        var completedResult: PIDTunerEngine.Result?

        for _ in 1...480 {
            let delayedFire = fireQueue.removeFirst()
            // 风火双输入热力学（贴合实机空锅）：55%风力 K=2.15℃/%，每+10%风力散热增强约 12%
            let windFactor = max(0.55, 1.0 - 0.012 * (commandedWind - 55.0))
            let eqTemp = 20.0 + 2.15 * windFactor * delayedFire
            temp += (eqTemp - temp) / 24.0

            if pidEnabled {
                let err = pidTarget - temp
                integral = max(-35, min(40, integral + err * 0.06 * Double(activeParams.paramI)))
                let deriv = (err - prevError) * Double(activeParams.paramD) * 0.2
                prevError = err
                let kp = Double(activeParams.paramP) * firmwareScaleP
                commandedFire = min(100.0, max(0.0, 68.0 + kp * err + integral + deriv))
            }
            fireQueue.append(commandedFire)

            let cmds = engine.tick(beanTemp: temp, currentFirePower: commandedFire, currentWindPower: commandedWind)
            if case .probingWind = engine.phase {
                sawWindProbe = true
            }
            for cmd in cmds {
                switch cmd {
                case .setFirePower(let raw):
                    pidEnabled = false
                    commandedFire = Double(raw) / 10.0
                case .setWindPower(let raw):
                    commandedWind = Double(raw) / 10.0
                    sawWindCommands += 1
                    // 任何时刻风力都不得低于安全下限 R28
                    XCTAssertGreaterThanOrEqual(commandedWind, 55.0)
                case .enablePID(let targetRaw):
                    pidEnabled = true
                    pidTarget = Double(targetRaw) / 10.0
                    integral = 0
                    prevError = pidTarget - temp
                case .writePIDParams(let next):
                    activeParams = next
                case .setTargetTemp(let raw):
                    pidTarget = Double(raw) / 10.0
                    integral = 0
                    prevError = pidTarget - temp
                case .stopHeating:
                    sawStopHeating = true
                    pidEnabled = false
                    commandedFire = 0
                default:
                    break
                }
            }

            if case .completed(let result) = engine.phase {
                completedResult = result
                break
            }
            if case .aborted(let reason, _) = engine.phase {
                XCTFail("Wind+Fire takeover simulation should not abort: \(reason)")
                break
            }
        }

        XCTAssertTrue(sawWindProbe, "Must execute Stage 2 wind thermal sensitivity sweep")
        XCTAssertGreaterThanOrEqual(sawWindCommands, 3, "Must actively control wind across preheat, wind sweep, relay, and disturbance verification")
        XCTAssertTrue(sawStopHeating)
        let result = try? XCTUnwrap(completedResult)
        XCTAssertNotNil(result)
        if let result {
            XCTAssertGreaterThan(result.thermalProfile.tempDropPer10PctWind, 1.0)
            XCTAssertGreaterThan(result.thermalProfile.fireCompensationPer10PctWind, 1.0)
            XCTAssertGreaterThan(result.thermalProfile.ultimateGain, 0.5)
            XCTAssertGreaterThan(result.thermalProfile.ultimatePeriod, 8.0)
            XCTAssertTrue((2...45).contains(result.recommendedParams.paramP))
            XCTAssertTrue((1...15).contains(result.recommendedParams.paramI))
            XCTAssertTrue((2...35).contains(result.recommendedParams.paramD))
            XCTAssertEqual(result.originalParams, orig)
        }
    }

    func testEmergencyOverTempTriggersImmediateStop() {
        var engine = PIDTunerEngine()
        let orig = MachineParams(from: nil)
        _ = engine.start(config: .init(), originalParams: orig, hardwareMinWindPercent: 45)

        let cmds = engine.tick(beanTemp: 215.1, currentFirePower: 60, currentWindPower: 50)
        XCTAssertEqual(cmds, [.stopHeating])
        if case .aborted(_, let emergency) = engine.phase {
            XCTAssertTrue(emergency)
        } else {
            XCTFail("Expected emergency abort at >= 215℃")
        }
    }

    func testStuckHeaterOrDetachedSensorTriggersEmergencyAbortAfter45s() {
        var engine = PIDTunerEngine()
        _ = engine.start(config: .init(), originalParams: MachineParams(from: nil), hardwareMinWindPercent: 50)

        var lastCmds: [PIDTunerEngine.Command] = []
        for sec in 1...45 {
            lastCmds = engine.tick(beanTemp: 100.0 + Double(sec) * 0.02, currentFirePower: 90, currentWindPower: 50)
        }
        XCTAssertEqual(lastCmds, [.stopHeating])
        if case .aborted(let reason, let emergency) = engine.phase {
            XCTAssertTrue(emergency)
            XCTAssertTrue(reason.contains("温升不足"))
        } else {
            XCTFail("Expected stuck heater abort")
        }
    }

    func testSynthesizeParamsOrdersConservativeBelowBalancedBelowResponsive() {
        let orig = makeDefaultParams()
        let conservative = PIDTunerEngine.synthesizeParams(ku: 12.0, tu: 24.0, scaleP: 0.6, style: .conservative, original: orig)
        let balanced = PIDTunerEngine.synthesizeParams(ku: 12.0, tu: 24.0, scaleP: 0.6, style: .balanced, original: orig)
        let responsive = PIDTunerEngine.synthesizeParams(ku: 12.0, tu: 24.0, scaleP: 0.6, style: .responsive, original: orig)

        XCTAssertLessThanOrEqual(conservative.paramP, balanced.paramP)
        XCTAssertLessThanOrEqual(balanced.paramP, responsive.paramP)
        XCTAssertEqual(balanced.pidCycle, 1000)
    }

    func testWindThermalProfileCodableRoundTrip() throws {
        let profile = WindThermalProfile(
            calibratedAt: Date(timeIntervalSince1970: 1_700_000_000),
            referenceTemp: 160,
            baseWindPercent: 60,
            equilibriumFirePercent: 71,
            tempDropPer10PctWind: 8.5,
            fireCompensationPer10PctWind: 4.3,
            ultimateGain: 10.2,
            ultimatePeriod: 26,
            estimatedFirmwareScale: 0.62
        )
        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(WindThermalProfile.self, from: data)
        XCTAssertEqual(decoded, profile)
    }
}
