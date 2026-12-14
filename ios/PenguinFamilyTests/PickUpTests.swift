import CoreGraphics
import Foundation
import Testing
@testable import PenguinFamily

/// 拎起來與放下（A1 第 15 項，ADR 0014）：
/// - 模擬：什麼時候拎得起來（待機、走路中可以；打瞌睡、沒有資料不行；耐心不夠不給拎、播不耐煩、不扣耐心）；拎起來轉成斜前、
///   捏的地方追上手指送來的點、離地；落點避開家具與別隻；晃得小正常放下、落在最近的地板空格；晃得大甩出去、扣耐心、記一筆；
///   拎著時點牠不理；不會用掉開心哈囉。
/// - 鐘擺（`HeldSwing`）：照加速度往反方向落後、不超過最大角度、停下來會靜止。
/// - 畫面準備：拎得起來就拎、不捲動，送地板上的點（捏的地方對到手指）；不給拎、不行就捲動；模擬沒接受就放掉；拎著時不縮放；
///   靠近邊緣時鏡頭捲、照樣送點；拎著的畫在最前面、以捏的地方為中心轉、不算觸控；落點的特效緊接在背景後面。
@MainActor
struct PickUpTests {
    static let id = TapReactionTests.id

    /// 和兩隻的資料相同：捏後頸、離地 10、斜 10°；擺動每秒 1.1 次。
    static let hold = CharacterMotions.Hold(x: 33, y: 21, hang: 10, tilt: 10, turnIn: 0.25,
                                            swing: .init(hz: 1.1, damping: 1.6, maxDegrees: 35, length: 13, gain: 0.2))
    static let empty = MotionClip(tracks: [:])
    static let line = CharacterMotions.Travel(from: .release, to: .landing,
                                              keys: [.init(time: 0, ratio: 0, lift: 0), .init(time: 0.2, ratio: 1, lift: 0)])

    /// 點一下的反應（見 `TapReactionTests`）加上拎起來的四個動作；模擬只看長度、分段與位移。
    static let motions: CharacterMotions = {
        var motions = TapReactionTests.motions
        motions.motions["liftOff"] = .init(duration: 0.5)
        motions.motions["held"] = .init(duration: 2, cycle: 2, hold: hold)
        motions.motions["dropped"] = .init(duration: 1.2, stages: [.init(duration: 0.2, clip: empty, travel: line),
                                                                   .init(duration: 1, clip: empty)])
        motions.motions["flung"] = .init(duration: 2.1, stages: [.init(duration: 0.4, clip: empty, travel: .init(
            from: .release, to: .landing, keys: [.init(time: 0, ratio: 0, lift: 0), .init(time: 0.2, ratio: 0.5, lift: 10),
                                                 .init(time: 0.4, ratio: 1, lift: 0)]), spin: 30),
                                                                 .init(duration: 1.2, clip: empty), .init(duration: 0.5, clip: empty)])
        return motions
    }()

    /// 和 App 預設相同的 `pickUp`：晃到 20° 甩出去 1～2 格，扣 25 耐心。
    static let config: InteractionConfig = {
        var config = TapReactionTests.config
        config.version = 3
        config.pickUp = .init(fling: .init(aboveDegrees: 20, tiles: [1, 2], patience: 25))
        return config
    }()

    static func simulation(_ interactions: InteractionConfig? = config, motions: CharacterMotions = motions,
                           at position: TilePosition = TilePosition(i: 4.5, j: 4.5)) -> Simulation {
        var sim = Simulation(room: .indoor, cast: [.init(id: id, motions: motions, interactions: interactions)], seed: 1)
        sim.send(.enter(id, at: position))
        _ = sim.step()
        return sim
    }

    static func me(_ sim: Simulation) throws -> SimulationSnapshot.Character { try #require(sim.snapshot.character(id)) }
    static func intent(_ sim: Simulation) -> CharacterBehavior.Intent? { sim.behavior(of: id)?.intent }

    @discardableResult
    static func pick(_ sim: inout Simulation) -> [Simulation.Output] {
        sim.send(.pickUp(id, at: .now))
        return sim.step()
    }

    static func run(_ sim: inout Simulation, for seconds: Double, holdingAt target: ((Double) -> TilePosition)? = nil)
        -> [Simulation.Output] {
        let end = sim.time + seconds
        var outputs: [Simulation.Output] = []
        while sim.time < end - 1e-9 {
            if let target { sim.send(.holdAt(id, target(sim.time))) }
            outputs += sim.step()
        }
        return outputs
    }

    // MARK: - 模擬：拎不拎得起來

    @Test func canBePickedUpOnlyWithTheDataAndWhenFree() throws {
        #expect(try Self.me(Self.simulation()).pickUp == .allowed)
        #expect(try Self.me(Self.simulation(TapReactionTests.config)).pickUp == .no)            // 沒寫 pickUp
        var missing = Self.motions
        missing.motions["flung"] = nil
        #expect(try Self.me(Self.simulation(motions: missing)).pickUp == .no)                     // 少一個動作
        var dozing = Self.simulation()
        dozing.send(.input(Self.id, .dozeRequested))
        _ = dozing.step()
        #expect(Self.intent(dozing) == .sitDown)
        #expect(try Self.me(dozing).pickUp == .no)                                                // 睡著（含坐下途中）拎不起來
        dozing.send(.pickUp(Self.id, at: .now))
        #expect(dozing.step().isEmpty && Self.intent(dozing) == .sitDown)
    }

    @Test func notEnoughPatienceRefusesWithTheAnnoyedFaceAndSpendsNothing() throws {
        var sim = Self.simulation()
        for _ in 0..<4 { TapReactionTests.tap(&sim) }                // 100 → 0
        _ = Self.run(&sim, for: 2.5)                                 // 反應、不耐煩播完，回升到約 12.5
        #expect(Self.intent(sim) == .idle)
        #expect(try Self.me(sim).pickUp == .refused)
        let before = try #require(sim.patience(of: Self.id))
        let outputs = Self.pick(&sim)
        #expect(Self.intent(sim) == .react("annoyed"))
        #expect(!outputs.contains { if case .pickedUp = $0 { true } else { false } })
        #expect(abs(try #require(sim.patience(of: Self.id)) - (before + 5.0 / 30)) < 1e-9)    // 只照常回升一個節拍
    }

    // MARK: - 模擬：拎著

    @Test func pickingUpTurnsToTheFrontLeftAndFollowsTheFinger() throws {
        var sim = Self.simulation()
        let pickedAt = sim.time
        let outputs = Self.pick(&sim)
        #expect(outputs.contains { if case .pickedUp(Self.id, _) = $0 { true } else { false } })
        #expect(Self.intent(sim) == .liftOff)
        #expect(try Self.me(sim).facing == .frontLeft)                                           // 正面被拎起來轉成左前
        let target = TilePosition(i: 6.5, j: 3.5)
        _ = Self.run(&sim, for: 0.3, holdingAt: { _ in target })
        let held = try Self.me(sim)
        #expect(held.position == target && held.height == Self.hold.hang)                         // 追上手指、離地
        #expect(held.landing == Tile(i: 6, j: 3))                                                 // 落點：正下方那一格
        #expect(held.pickUp == .no)                                                               // 已經拎著了
        _ = Self.run(&sim, for: 0.3, holdingAt: { _ in target })
        #expect(Self.intent(sim) == .held)
        // 剛拎起來播完，從循環的第 0.5 秒接著播：循環的開頭對到拎起來那一刻
        if case .motion(.held, let since) = try Self.me(sim).activity {
            #expect(abs(since - pickedAt) < 1e-9)
        } else {
            Issue.record("應該在播被拎著")
        }
        // 跳過來那一下會擺；停下來後往臉那邊斜 10°（左前是逆時針，負的）
        _ = Self.run(&sim, for: 6, holdingAt: { _ in target })
        #expect(abs(try Self.me(sim).rotation - -10) < 0.5)
        TapReactionTests.tap(&sim)
        #expect(Self.intent(sim) == .held)                                                        // 拎著時點牠不理
    }

    @Test func facingRightTurnsToTheFrontRight() throws {
        var sim = Self.simulation()
        sim.send(.input(Self.id, .standRequested(facing: .backRight, seconds: 10)))
        _ = sim.step()
        Self.pick(&sim)
        #expect(try Self.me(sim).facing == .frontRight)
        _ = Self.run(&sim, for: 0.5)
        #expect(try Self.me(sim).rotation > 0)                                                    // 右前往臉那邊斜是順時針
    }

    @Test func landingAvoidsFurnitureAndOthersButNotTheHeldOne() throws {
        let other = CharacterID("other")
        var sim = Simulation(room: .indoor, cast: [.init(id: Self.id, motions: Self.motions, interactions: Self.config),
                                                    .init(id: other, motions: Self.motions, interactions: Self.config)], seed: 1)
        sim.send(.enter(Self.id, at: TilePosition(i: 4.5, j: 4.5)))
        sim.send(.enter(other, at: TilePosition(i: 6.5, j: 4.5)))
        _ = sim.step()
        Self.pick(&sim)
        _ = Self.run(&sim, for: 0.2, holdingAt: { _ in TilePosition(i: 6.5, j: 4.5) })            // 別隻站的格子上
        let mark = try #require(try Self.me(sim).landing)
        #expect(mark != Tile(i: 6, j: 4))
        #expect(abs(mark.i - 6) + abs(mark.j - 4) == 1)
        _ = Self.run(&sim, for: 0.2, holdingAt: { _ in TilePosition(i: 7.5, j: 7.5) })            // 沙發（7, 6～8）上
        #expect(try Self.me(sim).landing == Tile(i: 6, j: 7))
        _ = Self.run(&sim, for: 0.2, holdingAt: { _ in TilePosition(i: -3, j: 4.5) })             // 房間外
        #expect(try Self.me(sim).landing == Tile(i: 0, j: 4))
    }

    // MARK: - 模擬：放開

    @Test func smallSwingDropsOnTheNearestFreeTile() throws {
        var sim = Self.simulation(at: TilePosition(i: 6.5, j: 7.5))
        Self.pick(&sim)
        _ = Self.run(&sim, for: 3, holdingAt: { _ in TilePosition(i: 7.5, j: 7.5) })              // 停在沙發上方，擺動慢慢停下來
        let before = try #require(sim.patience(of: Self.id))
        sim.send(.release(Self.id, at: .now))
        let outputs = sim.step()
        #expect(Self.intent(sim) == .dropped)
        #expect(!outputs.contains { if case .flung = $0 { true } else { false } })
        #expect(try Self.me(sim).landing == Tile(i: 6, j: 7))
        _ = Self.run(&sim, for: 1.3)
        let landed = try Self.me(sim)
        #expect(Self.intent(sim) == .idle)
        #expect(landed.position == TilePosition(i: 6.5, j: 7.5) && landed.height == 0)
        #expect(landed.rotation == 0 && landed.landing == nil)
        #expect(try #require(sim.patience(of: Self.id)) >= before)                                // 正常放下不扣耐心
    }

    @Test func shakingThenReleasingFlingsAndCostsPatience() throws {
        var sim = Self.simulation()
        Self.pick(&sim)
        // 沿畫面左右、照自己擺的快慢來回晃（i、j 反方向），擺動越來越大
        let wobble = { (t: Double) in
            let s = 0.6 * sin(2 * Double.pi * 1.1 * t)
            return TilePosition(i: 4.5 + s, j: 4.5 - s)
        }
        _ = Self.run(&sim, for: 2.5, holdingAt: wobble)
        let release = try Self.me(sim).position
        sim.send(.release(Self.id, at: .now))
        let outputs = sim.step()
        #expect(outputs.contains { if case .flung(Self.id, _) = $0 { true } else { false } })
        #expect(Self.intent(sim) == .flung)
        #expect(try #require(sim.patience(of: Self.id)) < 80)                                      // 扣 25
        let tile = try #require(try Self.me(sim).landing)
        let d = hypot(tile.center.i - release.i, tile.center.j - release.j)
        #expect(d >= 0.25 && d <= 3.2)                                                            // 往晃的方向一兩格
        _ = Self.run(&sim, for: 0.2)
        #expect(try Self.me(sim).height > 0)                                                      // 拋物線
        _ = Self.run(&sim, for: 2)
        let landed = try Self.me(sim)
        #expect(Self.intent(sim) == .idle && landed.position == tile.center)
    }

    @Test func pickingUpDoesNotUseTheGreeting() throws {
        var sim = Self.simulation()
        Self.pick(&sim)
        _ = Self.run(&sim, for: 3, holdingAt: { _ in TilePosition(i: 4.5, j: 4.5) })
        sim.send(.release(Self.id, at: .now))
        _ = Self.run(&sim, for: 1.5)
        #expect(Self.intent(sim) == .idle)
        TapReactionTests.tap(&sim, sinceLastTap: .infinity)
        #expect(Self.intent(sim) == .react("happyHello"))
    }

    // MARK: - 鐘擺

    @Test func swingLagsBehindTheFingerAndSettles() {
        var swing = HeldSwing()
        let spec = Self.hold.swing, dt = 1.0 / 30
        for k in 0..<10 { swing.step(x: 40 * Double(k * k) * dt * dt, dt: dt, spec: spec) }       // 往右加速
        #expect(swing.degrees > 0)                                                                // 重心往左落後（順時針）
        for k in 0..<90 {                                                                         // 猛晃
            swing.step(x: Double(k % 2) * 30, dt: dt, spec: spec)
            #expect(abs(swing.degrees) <= spec.maxDegrees + 1e-9)
        }
        for _ in 0..<600 { swing.step(x: 0, dt: dt, spec: spec) }                                // 停下來 20 秒
        #expect(swing.amplitude(spec) < 0.5)
    }

    // MARK: - 畫面準備

    static func builder(hold: CharacterMotions.Hold = hold) throws -> FrameBuilder {
        var motions = FrameBuilderTests.motions
        motions.motions["held"] = .init(duration: 2, cycle: 2, hold: hold)
        return try FrameBuilderTests.builder(motions: [motions, motions])
    }

    static func standing(_ pickUp: SimulationSnapshot.PickUp) -> SimulationSnapshot {
        var characters = FrameBuilderTests.standing.characters
        characters[0].pickUp = pickUp
        return FrameBuilderTests.snapshot(characters)
    }

    static func held(rotation: Double = 0, facing: Facing = .frontLeft, landing: Tile? = nil) -> SimulationSnapshot {
        var characters = FrameBuilderTests.standing.characters
        characters[0] = SimulationSnapshot.Character(id: FrameBuilderTests.ids[0], position: FrameBuilderTests.positions[0],
                                                     facing: facing, activity: .motion(.held, since: 0), height: hold.hang,
                                                     rotation: rotation, landing: landing)
        return FrameBuilderTests.snapshot(characters)
    }

    /// 拖曳會送出的東西。
    final class Sent {
        var picked: [CharacterID] = []
        var points: [TilePosition] = []
        var released: [CharacterID] = []

        init(_ builder: FrameBuilder) {
            builder.onPickUp = { [unowned self] in picked.append($0) }
            builder.onHoldAt = { [unowned self] in points.append($1) }
            builder.onRelease = { [unowned self] in released.append($0) }
        }
    }

    @Test func draggingAPickableCharacterHoldsItAboveTheFinger() throws {
        let builder = try Self.builder(), first = FrameBuilderTests.ids[0], sent = Sent(builder)
        FrameBuilderTests.build(builder, Self.standing(.allowed))
        let before = builder.camera
        let start = try FrameBuilderTests.onCharacter(builder, at: FrameBuilderTests.positions[0])
        builder.panChanged(translation: CGSize(width: 30, height: -20), startLocation: start, now: 0)
        #expect(sent.picked == [first] && builder.holding == first)
        #expect(builder.camera == before)                                                         // 拎著不捲動
        let point = try #require(sent.points.last)
        // 整隻掛在指尖上方：捏的地方（左前的 hold）在手指正上方，站直時的腳底比手指高 fingertipClearance
        let transform = try #require(builder.viewTransform), rig = try VectorRigTests.rig(VectorRigTests.walkingJSON)
        let feet = try #require(rig.drawn("frontLeft")).feet
        let finger = CGPoint(x: start.x + 30, y: start.y - 20)
        let grip = try #require(builder.gripPoint(finger: finger, id: first))
        #expect(grip.x == finger.x)
        #expect(abs(grip.y - (finger.y - (feet.y - Self.hold.y) * transform.pointsPerUnit - FrameBuilder.fingertipClearance)) < 1e-9)
        // 捏的地方往下到站直時的腳底，再往下 hang 是地板
        let gx = transform.topLeftX + grip.x / transform.pointsPerUnit
        let gy = transform.topLeftY + grip.y / transform.pointsPerUnit
        let floor = FrameBuilderTests.iso.feet(at: point)
        #expect(abs(floor.x - (gx + feet.x - Self.hold.x)) < 1e-9)
        #expect(abs(floor.y - (gy + feet.y - Self.hold.y + Self.hold.hang)) < 1e-9)
        let feetOnScreen = (gy + feet.y - Self.hold.y - transform.topLeftY) * transform.pointsPerUnit
        #expect(abs(finger.y - feetOnScreen - FrameBuilder.fingertipClearance) < 1e-9)            // 腳底在指尖上方
        builder.pinchChanged(magnification: 0.5, anchor: start, now: 0)
        #expect(builder.zoom == RoomZoom.maxPointsPerUnit)                                        // 拎著時不縮放
        builder.panEnded(now: 0)
        #expect(sent.released == [first] && builder.holding == nil)
    }

    @Test func holdingStillOnAPickableCharacterPicksItUp() throws {
        let builder = try Self.builder(), first = FrameBuilderTests.ids[0], sent = Sent(builder)
        FrameBuilderTests.build(builder, Self.standing(.allowed))
        let before = builder.camera
        let start = try FrameBuilderTests.onCharacter(builder, at: FrameBuilderTests.positions[0])
        builder.panChanged(translation: .zero, startLocation: start, now: 0)                       // 按下
        builder.panChanged(translation: CGSize(width: 3, height: 0), startLocation: start, now: 0.2) // 手指微微動不算拖曳
        FrameBuilderTests.build(builder, Self.standing(.allowed), now: 0.4)
        #expect(sent.picked.isEmpty && builder.holding == nil && !builder.longPressed)
        #expect(builder.camera == before)                                                         // 還沒決定，不捲動
        FrameBuilderTests.build(builder, Self.standing(.allowed), now: FrameBuilder.press.seconds)
        #expect(sent.picked == [first] && builder.holding == first && builder.longPressed)
        #expect(!sent.points.isEmpty)                                                             // 手指沒動也送點
        builder.panEnded(now: 1)
        #expect(sent.released == [first] && builder.longPressed)                                  // 放開時不算點一下
        builder.panChanged(translation: .zero, startLocation: start, now: 2)
        #expect(!builder.longPressed)                                                             // 下一次按下時清掉
    }

    @Test func holdingStillOnARefusingOrSleepingCharacterDoesNotPickItUp() throws {
        for state in [SimulationSnapshot.PickUp.refused, .no] {
            let builder = try Self.builder(), sent = Sent(builder)
            FrameBuilderTests.build(builder, Self.standing(state))
            let start = try FrameBuilderTests.onCharacter(builder, at: FrameBuilderTests.positions[0])
            builder.panChanged(translation: .zero, startLocation: start, now: 0)
            FrameBuilderTests.build(builder, Self.standing(state), now: 0.6)
            #expect(builder.holding == nil && builder.longPressed, "\(state)")
            #expect(sent.picked == (state == .refused ? [FrameBuilderTests.ids[0]] : []), "\(state)")   // 不給拎時播不耐煩
        }
    }

    @Test func aQuickTouchOrAPinchIsNotAHold() throws {
        let builder = try Self.builder(), sent = Sent(builder)
        FrameBuilderTests.build(builder, Self.standing(.allowed))
        let start = try FrameBuilderTests.onCharacter(builder, at: FrameBuilderTests.positions[0])
        builder.panChanged(translation: .zero, startLocation: start, now: 0)
        builder.panEnded(now: 0.1)
        FrameBuilderTests.build(builder, Self.standing(.allowed), now: 1)                         // 放開後不會再變成按住
        #expect(sent.picked.isEmpty && !builder.longPressed)
        builder.panChanged(translation: .zero, startLocation: start, now: 2)
        builder.pinchChanged(magnification: 0.9, anchor: start, now: 2.1)                          // 兩根手指不算按住
        FrameBuilderTests.build(builder, Self.standing(.allowed), now: 3)
        #expect(sent.picked.isEmpty && !builder.longPressed)
    }

    @Test func draggingScrollsOnlyAfterTheFingerMovesFarEnough() throws {
        let builder = try Self.builder()
        FrameBuilderTests.build(builder, Self.standing(.allowed))
        let before = try #require(builder.camera)
        builder.panChanged(translation: .zero, startLocation: .zero, now: 0)
        builder.panChanged(translation: CGSize(width: -6, height: 0), startLocation: .zero, now: 0.1)
        #expect(builder.camera == before)
        builder.panChanged(translation: CGSize(width: -30, height: 0), startLocation: .zero, now: 0.2)
        let after = try #require(builder.camera)
        #expect(abs(after.centerX - (before.centerX + 30 / builder.zoom)) < 1e-9)               // 從按下的地方算，整段都捲
    }

    @Test func refusedOrNotPickableCharactersScroll() throws {
        for state in [SimulationSnapshot.PickUp.refused, .no] {
            let builder = try Self.builder(), sent = Sent(builder)
            FrameBuilderTests.build(builder, Self.standing(state))
            let before = builder.camera
            builder.panChanged(translation: CGSize(width: 30, height: 0),
                               startLocation: try FrameBuilderTests.onCharacter(builder, at: FrameBuilderTests.positions[0]), now: 0)
            #expect(builder.holding == nil && builder.camera != before, "\(state)")
            #expect(sent.picked == (state == .refused ? [FrameBuilderTests.ids[0]] : []), "\(state)")   // 不給拎時模擬播不耐煩
            #expect(sent.points.isEmpty)
        }
    }

    @Test func holdIsDroppedWhenTheSimulationDoesNotAccept() throws {
        let builder = try Self.builder()
        FrameBuilderTests.build(builder, Self.standing(.allowed))
        builder.panChanged(translation: CGSize(width: 30, height: 0),
                           startLocation: try FrameBuilderTests.onCharacter(builder, at: FrameBuilderTests.positions[0]), now: 0)
        FrameBuilderTests.build(builder, Self.standing(.no), now: 0.1)
        #expect(builder.holding != nil)                                                           // 還在等模擬
        FrameBuilderTests.build(builder, Self.standing(.no), now: 1)
        #expect(builder.holding == nil)
        let before = builder.camera
        builder.panChanged(translation: CGSize(width: 80, height: 0), startLocation: .zero, now: 1)
        #expect(builder.camera != before)                                                         // 改成捲動
    }

    @Test func nearTheEdgeTheCameraFollowsAndThePointIsSentAgain() throws {
        let builder = try Self.builder(), sent = Sent(builder)
        FrameBuilderTests.build(builder, Self.standing(.allowed))
        let start = try FrameBuilderTests.onCharacter(builder, at: FrameBuilderTests.positions[0])
        builder.panChanged(translation: CGSize(width: builder.viewport.width - 4 - start.x, height: 0), startLocation: start, now: 0)
        let before = builder.camera, count = sent.points.count
        FrameBuilderTests.build(builder, Self.held(), now: 0.05)
        FrameBuilderTests.build(builder, Self.held(), now: 0.1)
        let after = try #require(builder.camera), was = try #require(before)
        #expect(after.centerX > was.centerX)                                                      // 往右捲
        #expect(sent.points.count > count)
    }

    @Test func nearTheTopTheCameraFollowsTheGripNotTheFinger() throws {
        var hold = Self.hold
        hold.y = 4                                                                                // 和真的角色一樣，捏的地方在腳底上面
        let builder = try Self.builder(hold: hold), first = FrameBuilderTests.ids[0]
        builder.resize(viewport: CGSize(width: 402, height: 300), displayScale: 3)               // 比房間矮，上下才捲得動
        FrameBuilderTests.build(builder, Self.standing(.allowed))
        let start = try FrameBuilderTests.onCharacter(builder, at: FrameBuilderTests.positions[0])
        builder.panChanged(translation: .zero, startLocation: start, now: 0)
        // 手指離上邊還很遠，但掛在手指上方的牠（捏的地方）已經到上邊
        let lift = start.y - (try #require(builder.gripPoint(finger: start, id: first))).y
        let fingerY = lift + 4
        #expect(fingerY > FrameBuilder.edgeScroll.margin)
        builder.panChanged(translation: CGSize(width: 0, height: fingerY - start.y), startLocation: start, now: 0)
        let before = try #require(builder.camera)
        FrameBuilderTests.build(builder, Self.held(), now: 0.05)
        FrameBuilderTests.build(builder, Self.held(), now: 0.1)
        let after = try #require(builder.camera)
        #expect(after.centerY < before.centerY)                                                   // 往上捲
    }

    @Test func heldCharacterIsDrawnLastTurnedAroundTheGripAndNotTouchable() throws {
        let builder = try Self.builder(), first = FrameBuilderTests.ids[0]
        let frame = FrameBuilderTests.build(builder, Self.held(rotation: 20, facing: .frontRight, landing: Tile(i: 3, j: 3)))
        let last = try #require(frame.sprites.last)
        #expect(last.key == .character(first))                                                    // 畫在最前面
        let rig = try VectorRigTests.rig(VectorRigTests.walkingJSON), feet = try #require(rig.drawn("frontLeft")).feet
        #expect(last.turn?.degrees == 20)
        #expect(last.turn?.pivot == VectorRig.Point(x: 2 * feet.x - Self.hold.x, y: Self.hold.y))   // 右前翻過去
        let items = try #require(frame.drawList).items
        guard case .effect("landingTile", _, 0.25) = items[1], case .effect("landingShadow", _, 0.28) = items[2] else {
            Issue.record("落點應該緊接在背景後面：\(items.prefix(3))")
            return
        }
        // 拎著的那隻不算觸控範圍
        let ground = FrameBuilderTests.iso.feet(at: FrameBuilderTests.positions[0])
        let transform = try #require(builder.viewTransform)
        let x = (ground.x - transform.topLeftX) * transform.pointsPerUnit, y = (ground.y - 30 - transform.topLeftY) * transform.pointsPerUnit
        #expect(builder.character(at: CGPoint(x: x, y: y)) != first)
    }
}
