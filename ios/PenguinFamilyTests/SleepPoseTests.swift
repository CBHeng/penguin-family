import Foundation
import Testing
@testable import PenguinFamily

/// 換睡姿、揍到同伴（ADR 0013）：模擬怎麼排定翻身、什麼時候換、誰會揍人、打到的那一刻同伴才被揍到；
/// 動作資料的事件標記與 `wander.json` 第 5 版；真實角色包有每個睡姿的動作。
struct SleepPoseTests {
    // MARK: - 假資料

    /// `SleepTests` 的動作加上：大字的睡覺循環（2 秒）、揍人（1 秒，0.4 秒打到）、兩個睡姿的被揍到（1 秒）。都用假的姿勢 `lie`。
    static let motionJSON = SleepTests.motionJSON
        .replacingOccurrences(of: "\"version\": 4", with: "\"version\": 5")
        .replacingOccurrences(of: "\"wakeTapped\":", with: """
        "sleepSpread": { "cycle": 2, "look": "lie", "clips": { "lie": { "tracks": {} } } },
        "kick": { "duration": 1, "look": "lie", "clips": { "lie": { "tracks": {} } }, "cues": { "hit": 0.4 } },
        "bumped": { "duration": 1, "look": "lie", "clips": { "lie": { "tracks": {} } } },
        "bumpedSpread": { "duration": 1, "look": "lie", "clips": { "lie": { "tracks": {} } } },
        "nudged": { "duration": 1, "look": "lie", "clips": { "lie": { "tracks": {} } } },
        "annoyed": { "duration": 1, "facing": "front", "clips": {} },
        "wakeTapped":
        """)
    static let motions = try! CharacterMotions.decode(Data(motionJSON.utf8))

    /// 睏意 100、降到 1 才醒（測試的時間內一直睡）；睡姿是 `poses`，翻身固定 3 秒後（循環 2 秒，所以是 4 秒後換）；
    /// `kick` 是揍到同伴的機率（nil 不揍）。
    static func config(poses: [String], kick: Double? = nil) -> WanderConfig {
        var config = SleepTests.config(wakeBelow: 1)
        config.version = 5
        config.sleepiness?.sleep?.poses = poses.map { .init(motion: $0, bumped: $0 == "sleep" ? "bumped" : "bumpedSpread", weight: 1) }
        config.sleepiness?.sleep?.switchSeconds = 3...3
        if let kick { config.sleepiness?.sleep?.kick = .init(motion: "kick", then: "sleepSpread", chance: kick) }
        return config
    }

    /// 第一隻從靠牆的床位那側上床（床位 0），第二隻從靠鏡頭那側（床位 1，揍得到床位 0）。上床 2.5 秒，所以都從 2.5 秒開始睡。
    static func simulation(_ configs: [WanderConfig]) -> Simulation {
        SleepTests.simulation(Array([Tile(i: 3, j: 1), Tile(i: 3, j: 3)].prefix(configs.count)), wander: configs, motions: motions)
    }

    static func intent(_ sim: Simulation, _ i: Int = 0) -> CharacterBehavior.Intent? { SleepTests.intent(sim, i) }

    // MARK: - 換睡姿

    /// 上床一律先仰睡；睡 3 秒後翻身，但等循環（2 秒）播完，所以是 4 秒後；換成另一個睡姿，換完再排下一次。
    @Test func turnsOverAtTheEndOfTheLoopAfterAWhile() throws {
        var sim = Self.simulation([Self.config(poses: ["sleep", "sleepSpread"])])
        DozeTests.run(&sim, until: 2.6)
        #expect(Self.intent(sim) == .firstSleep)
        #expect(SleepTests.character(sim)?.upcoming == [.sleep("sleepSpread")])      // 先挑好，畫面先畫（ADR 0012）
        DozeTests.run(&sim, until: 6.4)
        #expect(Self.intent(sim) == .firstSleep)                                      // 3 秒到了，等循環播完
        DozeTests.run(&sim, until: 6.6)
        #expect(Self.intent(sim) == .sleep("sleepSpread"))
        #expect(SleepTests.character(sim)?.upcoming == [.firstSleep])                // 不會挑到現在這個
        DozeTests.run(&sim, until: 10.6)
        #expect(Self.intent(sim) == .firstSleep)
    }

    /// 沒有別的睡姿可以換（或資料沒寫 `poses`）就一直睡仰睡。
    @Test func staysOnTheBackWithoutOtherPoses() {
        var sim = Self.simulation([Self.config(poses: ["sleep"])])
        DozeTests.run(&sim, until: 20)
        #expect(Self.intent(sim) == .firstSleep && SleepTests.character(sim)?.upcoming == [])
        var plain = SleepTests.simulation([Tile(i: 3, j: 1)], wander: [SleepTests.config(wakeBelow: 1)], motions: Self.motions)
        DozeTests.run(&plain, until: 20)
        #expect(Self.intent(plain) == .firstSleep)
    }

    // MARK: - 揍到同伴

    /// 靠鏡頭床位那隻翻身時改成揍人；0.4 秒打到時同伴才被揍到；揍完是大字，同伴播完接著睡原本的睡姿。
    @Test func theFrontOneKicksAndThePartnerIsBumpedAtTheCue() throws {
        var sim = Self.simulation([Self.config(poses: ["sleep"], kick: 1), Self.config(poses: ["sleep", "sleepSpread"], kick: 1)])
        DozeTests.run(&sim, until: 3)
        #expect(SleepTests.character(sim, 0)?.support != nil && SleepTests.character(sim, 1)?.support != nil)
        #expect(SleepTests.character(sim, 1)?.upcoming == [.stir("kick", then: "sleepSpread"), .sleep("sleepSpread")])
        #expect(SleepTests.character(sim, 0)?.upcoming == [])                       // 靠牆那隻不會揍人，也沒有別的睡姿
        DozeTests.run(&sim, until: 6.6)
        #expect(Self.intent(sim, 1) == .stir("kick", then: "sleepSpread"))
        #expect(Self.intent(sim, 0) == .firstSleep)                                   // 還沒打到
        DozeTests.run(&sim, until: 6.95)
        #expect(Self.intent(sim, 0) == .stir("bumped", then: "sleep"))
        DozeTests.run(&sim, until: 7.6)
        #expect(Self.intent(sim, 1) == .sleep("sleepSpread"))                         // 揍完停在大字
        DozeTests.run(&sim, until: 8)
        #expect(Self.intent(sim, 0) == .firstSleep)
    }

    /// 揍完、被揍到之後，睡姿從片段播完的那一刻接著播（呼吸、Z 接得上）：揍人 1 秒、循環 2 秒，所以從循環的第 1 秒接著。
    @Test func theLoopResumesWhereTheStirEnded() throws {
        var sim = Self.simulation([Self.config(poses: ["sleep"]), Self.config(poses: ["sleep", "sleepSpread"], kick: 1)])
        DozeTests.run(&sim, until: 7.6)
        guard case .motion(.sleep("sleepSpread"), let since)? = SleepTests.character(sim, 1)?.activity else {
            Issue.record("揍完沒有睡大字")
            return
        }
        #expect(abs(since - 6.5) < 1e-9)
    }

    /// 同伴不在睡（被點醒下床）時不揍，直接換成揍完要睡的大字。
    @Test func noKickWhenThePartnerIsAwake() {
        var sim = Self.simulation([Self.config(poses: ["sleep"]), Self.config(poses: ["sleep", "sleepSpread"], kick: 1)])
        DozeTests.run(&sim, until: 5)
        sim.send(.ownerTapped(SleepTests.ids[0], at: .now))
        DozeTests.run(&sim, until: 6.6)
        #expect(Self.intent(sim, 0) == .wakeTapped)
        #expect(Self.intent(sim, 1) == .sleep("sleepSpread"))
    }

    /// 靠牆床位那隻機率是 1 也不會揍人。
    @Test func theBackOneNeverKicks() {
        var sim = Self.simulation([Self.config(poses: ["sleep", "sleepSpread"], kick: 1), Self.config(poses: ["sleep"])])
        DozeTests.run(&sim, until: 6.6)
        #expect(Self.intent(sim, 0) == .sleep("sleepSpread") && Self.intent(sim, 1) == .firstSleep)
    }

    /// 揍人、被揍到時被點：沒有 `asleep` 的資料時一點就醒，和睡覺時被點一樣（有的話照機率，見下面）。
    @Test func tapDuringKickOrBumpWakesUp() {
        var sim = Self.simulation([Self.config(poses: ["sleep"]), Self.config(poses: ["sleep", "sleepSpread"], kick: 1)])
        DozeTests.run(&sim, until: 7)
        #expect(Self.intent(sim, 0) == .stir("bumped", then: "sleep") && Self.intent(sim, 1) == .stir("kick", then: "sleepSpread"))
        sim.send(.ownerTapped(SleepTests.ids[0], at: .now))
        sim.send(.ownerTapped(SleepTests.ids[1], at: .now))
        _ = sim.step()
        #expect(Self.intent(sim, 0) == .wakeTapped && Self.intent(sim, 1) == .wakeTapped)
    }

    /// 狀態機：睡著時才接受翻身與一次性的動作；一次性的動作播完接著睡指定的睡姿；睡飽要等回到睡姿。
    @Test func behaviorTurnsOverOnlyWhileAsleep() {
        var behavior = CharacterBehavior()
        let awake = behavior.handle(.turnOver("sleepSpread"))
        #expect(!awake)
        for input in [CharacterBehavior.Input.sleepRequested, .motionFinished] { behavior.handle(input) }
        #expect(behavior.intent == .firstSleep)
        let stirred = behavior.handle(.stirRequested("kick", then: "sleepSpread"))
        #expect(stirred)
        let rested = behavior.handle(.sleepEnded), turned = behavior.handle(.turnOver("sleepBelly"))
        #expect(!rested && !turned)
        let back = behavior.handle(.motionFinished)
        #expect(back && behavior.intent == .sleep("sleepSpread"))
        let again = behavior.handle(.turnOver("sleepBelly"))
        #expect(again && behavior.intent == .sleep("sleepBelly"))
        #expect(behavior.intent.isInBed && behavior.intent.isAsleep && behavior.intent.rests)
    }

    // MARK: - 睡著時被點（作者 2026-12-01 決定）

    /// 睡著時被點：醒來的機率 `wake`；耐心滿 100、每點扣 25、幾乎不回升，低於 20 就不耐煩。
    static func tapConfig(wake: Double) -> InteractionConfig {
        InteractionConfig(version: 2, reactions: .init(facingOwner: [.init(motions: ["hello"], weight: 1)]),
                          patience: .init(motion: "annoyed", max: 100, perTap: 25, recoverPerSecond: 0.001, below: 20),
                          asleep: .init(wakeChance: wake))
    }

    /// 一隻從靠牆那側上床（2.5 秒睡著），只有仰睡、不換睡姿。`nudged` 是被點沒醒時播的動作（nil 時用被揍到）。
    static func sleeper(wake: Double, nudged: String? = nil) -> Simulation {
        var wander = config(poses: ["sleep"])
        wander.sleepiness?.sleep?.poses?[0].nudged = nudged
        var sim = Simulation(room: .indoor, cast: [.init(id: SleepTests.ids[0], motions: motions,
                                                        wander: wander, interactions: tapConfig(wake: wake))], seed: 1)
        sim.send(.enter(SleepTests.ids[0], at: Tile(i: 3, j: 1).center))
        DozeTests.run(&sim, until: 3)
        return sim
    }

    static func tap(_ sim: inout Simulation) {
        sim.send(.ownerTapped(SleepTests.ids[0], at: .now))
        _ = sim.step()
    }

    /// 沒醒：像被揍到一樣跳一下、冒「!」，播完接著睡；每一下都扣耐心。
    @Test func aTapUsuallyJustStartlesTheSleeper() throws {
        var sim = Self.sleeper(wake: 0)
        Self.tap(&sim)
        #expect(Self.intent(sim) == .stir("bumped", then: "sleep"))
        #expect(abs(try #require(sim.patience(of: SleepTests.ids[0])) - 75) < 0.1)
        DozeTests.run(&sim, until: 4.2)
        #expect(Self.intent(sim) == .firstSleep)
    }

    /// 有被點嚇到的動作時用它（身體不跳不抖，作者 2026-12-01），被揍到只給被同伴揍的時候。
    @Test func aTapUsesTheNudgeWhenThereIsOne() {
        var sim = Self.sleeper(wake: 0, nudged: "nudged")
        Self.tap(&sim)
        #expect(Self.intent(sim) == .stir("nudged", then: "sleep"))
    }

    /// 照機率醒：揉眼睛下床。
    @Test func aTapWakesWithTheChance() {
        var sim = Self.sleeper(wake: 1)
        Self.tap(&sim)
        #expect(Self.intent(sim) == .wakeTapped)
    }

    /// 被揍到的時候再點：沒醒就不另外反應（不重來），照樣扣耐心。
    @Test func aTapWhileStartledDoesNotRestartIt() throws {
        var sim = Self.sleeper(wake: 0)
        Self.tap(&sim)
        DozeTests.run(&sim, until: 3.5)
        guard case .motion(_, let since)? = SleepTests.character(sim)?.activity else {
            Issue.record("沒有在播被揍到")
            return
        }
        Self.tap(&sim)
        #expect(Self.intent(sim) == .stir("bumped", then: "sleep"))
        guard case .motion(_, let again)? = SleepTests.character(sim)?.activity else { return }
        #expect(again == since)
        #expect(abs(try #require(sim.patience(of: SleepTests.ids[0])) - 50) < 0.1)
    }

    /// 一直戳到耐心低於門檻：一定醒，醒來（下床）後不耐煩。
    @Test func pokingUntilImpatientWakesItGrumpy() {
        var sim = Self.sleeper(wake: 0)
        for k in 0..<4 {                                       // 100 → 75 → 50 → 25 → 0，都沒醒
            Self.tap(&sim)
            DozeTests.run(&sim, until: 3 + 1.5 * Double(k + 1))
        }
        #expect(Self.intent(sim) == .firstSleep)
        Self.tap(&sim)                                         // 點下去時已經是 0：一定醒
        #expect(Self.intent(sim) == .wakeTapped)
        DozeTests.run(&sim, until: sim.time + 3.1)             // 下床 3 秒
        #expect(Self.intent(sim) == .react("annoyed"))
    }

    /// 打瞌睡（坐下 1 秒、2 秒一個循環）時被點：沒醒播坐著被嚇到（1.5 秒）。
    static func dozer(wake: Double) -> Simulation {
        let extra: [String: CharacterMotions.Motion] = ["dozeBumped": .init(duration: 1.5), "annoyed": .init(duration: 1, facing: .front)]
        let motions = CharacterMotions(motions: DozeTests.motions.motions.merging(extra) { a, _ in a }, gaits: CharacterMotions.defaultGaits)
        var interactions = tapConfig(wake: wake)
        interactions.asleep?.dozing = "dozeBumped"
        var sim = Simulation(room: .indoor, cast: [.init(id: DozeTests.id, motions: motions, wander: DozeTests.config(), interactions: interactions)], seed: 1)
        sim.send(.enter(DozeTests.id, at: TilePosition(i: 4.5, j: 4.5)))
        sim.send(.input(DozeTests.id, .standRequested(facing: .frontLeft, seconds: 0)))
        return sim
    }

    static func tapDozer(_ sim: inout Simulation) {
        sim.send(.ownerTapped(DozeTests.id, at: .now))
        _ = sim.step()
    }

    /// 打瞌睡被點沒醒：坐著嚇一跳，播完從片段播完的那一刻接著打瞌睡（1.5 秒、循環 2 秒：從循環的第 1.5 秒接著）；扣耐心。
    @Test func aDozerUsuallyJustStartles() throws {
        var sim = Self.dozer(wake: 0)
        DozeTests.run(&sim, until: 1.5)
        #expect(DozeTests.intent(sim) == .doze)
        Self.tapDozer(&sim)
        #expect(DozeTests.intent(sim) == .dozeStir("dozeBumped"))
        #expect(abs(try #require(sim.patience(of: DozeTests.id)) - 75) < 0.1)
        let tapped = sim.time
        DozeTests.run(&sim, until: tapped + 1.6)
        guard case .motion(.doze, let since)? = sim.snapshot.character(DozeTests.id)?.activity else {
            Issue.record("嚇一跳之後沒有接著打瞌睡")
            return
        }
        #expect(abs(since - (tapped - 1 / 30.0)) < 2 * SimulationTests.tick)   // 被點的那個節拍開始播，接著播時往前推 1.5 秒
    }

    @Test func aDozerWakesWithTheChance() {
        var sim = Self.dozer(wake: 1)
        DozeTests.run(&sim, until: 1.5)
        Self.tapDozer(&sim)
        #expect(DozeTests.intent(sim) == .wakeStartled)
    }

    /// 一直戳到耐心低於門檻：一定醒，驚醒揉眼睛後不耐煩。
    @Test func pokingADozerUntilImpatientWakesItGrumpy() {
        var sim = Self.dozer(wake: 0)
        DozeTests.run(&sim, until: 1.5)
        for k in 0..<4 {
            Self.tapDozer(&sim)
            DozeTests.run(&sim, until: 1.5 + 1.8 * Double(k + 1))
        }
        #expect(DozeTests.intent(sim) == .doze)
        Self.tapDozer(&sim)
        #expect(DozeTests.intent(sim) == .wakeStartled)
        DozeTests.run(&sim, until: sim.time + 1.1)
        #expect(DozeTests.intent(sim) == .react("annoyed"))
    }

    /// 坐下途中被點：照舊一點就醒，不扣耐心。
    @Test func aTapWhileSittingDownStillWakes() throws {
        var sim = Self.dozer(wake: 0)
        DozeTests.run(&sim, until: 0.5)
        #expect(DozeTests.intent(sim) == .sitDown)
        Self.tapDozer(&sim)
        #expect(DozeTests.intent(sim) == .wakeStartled)
        #expect(abs(try #require(sim.patience(of: DozeTests.id)) - 100) < 0.1)
    }

    // MARK: - 資料

    /// 事件標記（`motion.json` 第 5 版）：只給一次性的動作、時間在動作裡面。
    @Test func cuesAreReadAndChecked() throws {
        #expect(Self.motions.motion(named: "kick")?.cues == ["hit": 0.4])
        func problem(_ old: String, _ new: String) -> CharacterMotionsError? {
            do {
                _ = try CharacterMotions.decode(Data(Self.motionJSON.replacingOccurrences(of: old, with: new).utf8))
                return nil
            } catch { return error as? CharacterMotionsError }
        }
        #expect(problem("\"hit\": 0.4", "\"hit\": 1.5") == .invalid("kick.cues.hit"))
        #expect(problem("\"clips\": { \"lie\": { \"tracks\": {} } } },\n\"kick\"",
                        "\"clips\": { \"lie\": { \"tracks\": {} } }, \"cues\": { \"hit\": 1 } },\n\"kick\"") == .invalid("sleepSpread.cues.hit"))
        #expect(problem("\"version\": 5", "\"version\": 6") == .unsupportedVersion(6))
    }

    /// `wander.json` 第 5 版：睡姿只給睡覺、有睡姿就要有翻身的秒數、機率在 0～1。
    @Test func poseNumbersMustMakeSense() {
        func problem(_ change: (inout WanderConfig) -> Void) -> WanderConfigError? {
            var config = Self.config(poses: ["sleep", "sleepSpread"], kick: 0.2)
            change(&config)
            do { try config.validate(); return nil } catch { return error as? WanderConfigError }
        }
        #expect(problem { _ in } == nil)
        #expect(problem { $0.sleepiness?.sleep?.switchSeconds = nil } == .invalid("sleepiness.sleep.switchSeconds"))
        #expect(problem { $0.sleepiness?.sleep?.poses = [] } == .invalid("sleepiness.sleep.poses"))
        #expect(problem { $0.sleepiness?.doze.poses = [.init(motion: "doze", weight: 1)] } == .invalid("sleepiness.doze.poses"))
        #expect(problem { $0.sleepiness?.sleep?.kick?.chance = 2 } == .invalid("sleepiness.sleep.kick"))
    }

    /// 床位：只有靠鏡頭那個揍得到靠牆那個（作者 2026-11-30 決定）。
    @Test func onlyTheFrontSlotReachesTheOther() {
        let slots = SleepTests.slots.map { RoomLayout.indoor.slot($0) }
        #expect(slots.map(\.reaches) == [nil, 0])
        #expect(slots[1].position.j > slots[0].position.j)
    }
}

/// 真實角色包的睡姿（ADR 0013）：每個睡姿都有睡覺循環與被揍到，揍人用大字、0.45 秒打到，數字是作者決定的。沒有角色包時跳過。
struct SleepPosePackTests {
    @Test(.enabled(if: !VectorPackParityTests.allPacks.isEmpty, "沒有角色包（乾淨 clone），跳過"))
    func everyPoseHasItsMotionsAndNumbers() throws {
        for url in VectorPackParityTests.allPacks {
            let pack = try CharacterPackLibrary.load(url)
            let motions = try #require(pack.motions, "\(url.lastPathComponent) 的 motion.json 讀不懂或對不上造型")
            let sleep = try #require(pack.wander?.sleepiness?.sleep, "\(url.lastPathComponent) 沒有睡覺的數字")
            let poses = try #require(sleep.poses)
            #expect(poses.map(\.motion) == ["sleep", "sleepSpread", "sleepBelly", "sleepSide"])
            #expect(sleep.switchSeconds == 15...30)                                  // 作者 2026-12-01 改：原本 30～60 秒太久
            #expect(sleep.kick == .init(motion: "kick", then: "sleepSpread", chance: 0.2))
            let looks = ["lieBack", "lieSpread", "lieBelly", "lieSide"]
            for (pose, look) in zip(poses, looks) {
                let loop = try #require(motions.motion(named: pose.motion))
                #expect(loop.loops && loop.look == look)
                let bumpedName = try #require(pose.bumped)
                let bumped = try #require(motions.motion(named: bumpedName))
                #expect(!bumped.loops && bumped.look == look)
                let nudgedName = try #require(pose.nudged)
                let nudged = try #require(motions.motion(named: nudgedName))   // 被點沒醒：身體不跳不抖
                #expect(nudged.look == look && nudged.duration == bumped.duration)
                let rise = { (motion: CharacterMotions.Motion) in motion.clips[look]?.tracks["body"]?.map { abs($0.pose.y) }.max() ?? 0 }
                #expect(rise(nudged) < 0.5 && rise(bumped) > 2, "\(pose.motion)：被點嚇到不跳、被揍到會跳")
                #expect(bumped.clips[look]?.visible["eyesWide"] != nil, "\(pose.motion) 被揍到時眼睛睜圓")
                #expect(pack.vector.postures[look]?.parts["eyesWide"]?.hidden == true)
            }
            let kick = try #require(motions.motion(named: "kick"))
            #expect(kick.look == "lieSpread" && kick.cues == ["hit": 0.45])
            // 大字：嘴微開、鼻子冒泡；揍人、被揍到時泡泡破掉（作者 2026-12-01）
            #expect(pack.vector.postures["lieSpread"]?.parts["mouth"] != nil)
            let effects = { (name: String) in Set(motions.motion(named: name)?.clips["lieSpread"]?.effects.map(\.name) ?? []) }
            #expect(effects("sleepSpread").contains("bubble"))
            #expect(effects("kick").isSuperset(of: ["bubble", "pop"]) && effects("bumpedSpread").isSuperset(of: ["bubble", "pop"]))
            #expect(!effects("sleep").contains("bubble"))                             // 只有大字冒泡
            // 睡著時被點 20% 會醒，打瞌睡沒醒就坐著嚇一跳（作者 2026-12-01）
            #expect(pack.interactions?.asleep == .init(wakeChance: 0.2, dozing: "dozeBumped"))
            let startled = try #require(motions.motion(named: "dozeBumped"))
            #expect(!startled.loops && Set(startled.clips.keys) == Set(pack.vector.facings.keys))
            #expect(startled.clips["front"]?.effects.contains { $0.name == "exclaim" } == true)
        }
    }
}
