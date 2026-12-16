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

    /// 用一阶惯性 + 纯滞后热风炉仿真器（FOPDT）端到端验证整个 4 阶段在线 PID 自整定闭环收敛。
    func testFullOnlineTuningConvergesOnSimulatedHotAirRoaster() {
        var engine = PIDTunerEngine()
        let orig = makeDefaultParams()
        var config = PIDTunerEngine.Config()
        config.setpointTemp = 160
        config.windPercent = 40 // 刻意低于 50% 下限，检验安全钳制
        config.style = .balanced

        let startCmds = engine.start(config: config, originalParams: orig, hardwareMinWindPercent: 55)
        // 风力必须被钳制到 max(50%, R28=55%) = 55% (550)
        XCTAssertEqual(engine.effectiveWindPercent, 55, accuracy: 0.01)
        XCTAssertEqual(startCmds, [.startHeating(windRaw: 550, fireRaw: 800)])

        // 模拟一台真实热风炉：环境 25℃，增益 K=3.2℃/%，时间常数 tau=50s，滞后 L=4s
        var temp = 148.0
        var fireQueue = Array(repeating: 45.0, count: 4)
        var commandedFire = 70.0
        var pidEnabled = false
        var pidTarget = 160.0
        var activeParams = orig
        var integral = 0.0
        var prevError = 0.0
        let firmwareScaleP = 0.6

        var completedResult: PIDTunerEngine.Result?
        var sawStopHeating = false

        for _ in 1...360 {
            let delayedFire = fireQueue.removeFirst()
            // 热风炉一阶热力学：稳态温升 = 25 + 3.2 * fire，tau = 50s
            let eqTemp = 25.0 + 3.2 * delayedFire
            temp += (eqTemp - temp) / 50.0

            if pidEnabled {
                let err = pidTarget - temp
                integral = max(-30, min(30, integral + err * 0.05 * Double(activeParams.paramI)))
                let deriv = (err - prevError) * Double(activeParams.paramD) * 0.25
                prevError = err
                let kp = Double(activeParams.paramP) * firmwareScaleP
                commandedFire = min(100.0, max(0.0, 42.0 + kp * err + integral + deriv))
            }
            fireQueue.append(commandedFire)

            let cmds = engine.tick(beanTemp: temp, currentFirePower: commandedFire)
            for cmd in cmds {
                switch cmd {
                case .setFirePower(let raw):
                    pidEnabled = false
                    commandedFire = Double(raw) / 10.0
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
                XCTFail("Simulation should not abort: \(reason)")
                break
            }
        }

        let result = try? XCTUnwrap(completedResult)
        XCTAssertNotNil(result)
        XCTAssertTrue(sawStopHeating)
        if let result {
            XCTAssertGreaterThan(result.ultimateGain, 0.5)
            XCTAssertGreaterThan(result.ultimatePeriod, 8.0)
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

        let cmds = engine.tick(beanTemp: 215.1, currentFirePower: 60)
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
            // 持续 90% 高火且远低于目标 160℃，豆温几乎不动（+0.02℃/s < 1.5℃）
            lastCmds = engine.tick(beanTemp: 100.0 + Double(sec) * 0.02, currentFirePower: 90)
        }
        XCTAssertEqual(lastCmds, [.stopHeating])
        if case .aborted(let reason, let emergency) = engine.phase {
            XCTAssertTrue(emergency)
            XCTAssertTrue(reason.contains("温升不足"))
        } else {
            XCTFail("Expected stuck heater abort")
        }
    }

    /// 复现实机空锅高风场景（60%风力下 58%火力仅稳在 134℃，需 ~71% 火力才能达到 160℃）：
    /// 检验自适应 PI 预热不会卡在 134℃，能够平滑爬上 160℃ 并完成全部 4 阶段校准。
    func testEmptyDrumHighWindConvergesTo160CWithoutStallingAt134C() {
        var engine = PIDTunerEngine()
        let orig = makeDefaultParams()
        var config = PIDTunerEngine.Config()
        config.setpointTemp = 160
        config.windPercent = 60
        _ = engine.start(config: config, originalParams: orig, hardwareMinWindPercent: 45)

        // 真实空锅 60% 风力参数：环境 20℃，K = 1.97 ℃/%（58% 火力平衡 134.3℃，71% 火力平衡 160℃），tau = 22s，滞后 3s
        var temp = 20.0
        var fireQueue = Array(repeating: 80.0, count: 3)
        var commandedFire = 80.0
        var pidEnabled = false
        var pidTarget = 160.0
        var activeParams = orig
        var integral = 0.0
        var prevError = 0.0
        var completed = false

        for _ in 1...400 {
            let delayedFire = fireQueue.removeFirst()
            let eqTemp = 20.0 + 1.97 * delayedFire
            temp += (eqTemp - temp) / 22.0

            if pidEnabled {
                let err = pidTarget - temp
                integral = max(-30, min(35, integral + err * 0.06 * Double(activeParams.paramI)))
                let deriv = (err - prevError) * Double(activeParams.paramD) * 0.2
                prevError = err
                commandedFire = min(100.0, max(0.0, 71.0 + Double(activeParams.paramP) * 0.6 * err + integral + deriv))
            }
            fireQueue.append(commandedFire)

            let cmds = engine.tick(beanTemp: temp, currentFirePower: commandedFire)
            for cmd in cmds {
                switch cmd {
                case .setFirePower(let raw):
                    pidEnabled = false
                    commandedFire = Double(raw) / 10.0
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
                    pidEnabled = false
                    commandedFire = 0
                default:
                    break
                }
            }
            if case .completed = engine.phase {
                completed = true
                break
            }
            if case .aborted(let reason, _) = engine.phase {
                XCTFail("Empty drum high-wind simulation should not abort: \(reason)")
                break
            }
        }
        XCTAssertTrue(completed, "Empty drum at 60% wind must reach 160℃ and complete all 4 tuning stages")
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
}
