import Foundation

/// 模擬：唯一的世界狀態（ADR 0008）。台上每一隻角色的位置、面向、狀態機、閒晃、移動與讓路都在這裡。不分物種（ADR 0009）。
///
/// - **固定節拍**：每秒 `ticksPerSecond` 個節拍。模擬的時間就是節拍數（`time`），不讀系統時鐘、不知道螢幕更新率。
/// - **事件**：會改變世界的都是事件（`Event`），先用 `send` 排進佇列。每個節拍（`step`）：
///   開頭依序處理事件 → 推進到節拍結束（動作、站著、走路）→ 回報播完、走到，交給各自的狀態機，回到待機就問閒晃。
/// - **結果固定**：亂數放在這裡（建立時給種子）。同樣的起始狀態加上同樣的事件，一定得到同樣的結果。
/// - **交出去的都是值**：快照（`snapshot`）與輸出事件（`step` 的回傳值），可以跨執行緒傳。
/// - **不碰畫面**：腳底在畫面上的位置、姿勢、鏡頭、前後順序由畫面準備算；這裡只記「在哪、面向哪、在做什麼、從什麼時候開始」。
///
/// 每隻照自己的動作資料動（`CharacterMotions`，作者 2026-11-19 決定；ADR 0009）：一次性的動作多長、播的時候轉向哪裡、
/// 慢與快一秒走幾格都看那一隻的。角色沒有某個動作時，那個意圖馬上算播完。
///
/// 兩隻互相讓路（作者 2026-11-19 決定）：走路時要走進的下一格被別隻佔住，就停在格子中心等；
/// 等了一陣子還擋著就找一條繞開牠的路（第一隻等久一點，迎面撞上時第二隻先讓），繞不過去、等太久就停在原地算走到。
///
/// 移動中被點（作者 2026-11-19 決定）：停在當下的位置（可能在兩格之間）反應，播完從停的地方沿格線接著走，不跳回格子中心。
///
/// 點一下的反應（A1 第 14 項，作者 2026-11-25～27 決定）：每隻照自己的 `InteractionConfig`，亂數用這裡的。
/// - 閒著（待機、站著、移動中）被點：背對主人時嚇一跳（耐心已經低於門檻時直接不耐煩）；否則離上一次點這隻滿 `greeting.afterHours`（由外面算好送進來，
///   這裡不讀時鐘）是開心哈囉，耐心低於門檻是不耐煩，其他看得到臉時歪頭。順序與細節見 `InteractionConfig` 的說明。
/// - 耐心（`Patience`）：每點一下扣一些、慢慢回升。點下去時已經低於門檻就不耐煩；平常的反應播放中沒有回應的點也扣，
///   那一下已經低於門檻就等當下的反應播完再不耐煩。
/// - 打瞌睡、睡覺時被點：照原本的規則醒來；欠著開心哈囉的話，醒來後接著播。床上睡著時（作者 2026-12-01 決定）每一下都扣耐心，
///   只有低機率醒，沒醒就像被揍到一樣跳一下、冒「!」；耐心已經低於門檻就一定醒，醒來後不耐煩（見 `tappedAsleep`）。
///   打瞌睡也一樣，沒醒就坐著嚇一跳，播完接著打瞌睡；坐下途中被點照舊一點就醒。
/// - 沒有回應的點（例如上下床時）不用掉開心哈囉；醒來、開心哈囉、不耐煩時的點不扣耐心。
///
/// 睏意（作者 2026-11-20 決定）：每隻的睏意在這裡（`Sleepiness`，數字在牠的 `wander.json`）。醒著時照在做什麼增加，
/// 打瞌睡時下降；閒晃挑下一件事時照睏意決定要不要打瞌睡。打瞌睡時算好睏意什麼時候降到 `wakeBelow`，
/// 再等打瞌睡的動作播到一個循環結束（頭剛抬起來）才叫牠自己醒來，畫面才不會跳。睡覺也一樣。
///
/// 去床上睡（ADR 0011）：閒晃要牠走到床邊，到了才選床位（先到先選，作者 2026-11-24 決定），被別隻先佔走就改去另一個。
/// 上床、下床是分段的動作，每段的位移（`CharacterMotions.Travel`）由這裡照床位算位置與離地高度。從開始上床到下床落地都佔住那個床位；
/// 下床時落地的格子都被佔住就停在床邊等。
///
/// 換睡姿、揍到同伴（ADR 0013）：開始睡一個睡姿時就排定下一次翻身（`Turn`：換成哪個睡姿、什麼時候），交給快照的
/// 「已經排定的動作」讓畫面先畫好；時間到了等那個循環播完才換（作者 2026-12-01 決定）。床位標了揍得到誰的那隻，翻身時照機率改成
/// 揍到同伴：揍人的動作播到事件標記 `hit` 的那一刻，同伴還在睡就換成被揍到，播完接著睡原本的睡姿。揍完、被揍到之後，
/// 睡姿從片段播完的那一刻接著播（片段照睡姿循環的開頭算呼吸與 Z），呼吸才接得上。
///
/// 拎起來（ADR 0014，作者 2026-12-02 決定位置經過模擬）：主人按住拖曳時，畫面準備照快照的「拎不拎得起來」送「拎起來」，
/// 之後每次手指移動送「牠正下方的地板上哪一點」，放開時送「放開」。被拎著的那隻：
/// - 不佔格子、不閒晃；位置是手指送來的點（拎起來後 `liftSeconds` 秒內從原本站的地方追過去），離地 `hold.hang`。
/// - 每個節拍算跟著手指擺的鐘擺（`HeldSwing`）與落點，放進快照；整隻轉幾度也在快照，畫面準備照它轉。
/// - 放開：晃到 `pickUp.fling.aboveDegrees` 以上甩出去（往晃的方向走 1～2 格、扣耐心），不然正常放下；都落在最近的地板空格，
///   從放開到落地佔住那一格。放下、甩出去照分段的位移從放開的地方移到那一格（`advanceLanding`）。
/// - 耐心不夠時不給拎，播不耐煩；拎起來不扣耐心，也不算用掉開心哈囉。
nonisolated struct Simulation: Sendable {
    /// 每秒幾個節拍（作者 2026-11-20 決定，ADR 0008）。
    static let ticksPerSecond = 30
    /// 前面那一格被別隻擋住時，等幾秒後試著繞路：第一隻、其他隻。實機上調。
    static let detourAfter = (lead: 1.5, others: 1.0)
    /// 繞不過去（例如別隻站在目的地）時，等幾秒就放棄，停在原地算走到。實機上調。
    static let giveUpAfter: Double = 4
    /// 拎起來時，捏的地方花幾秒從原本站的地方追上手指（ADR 0014，原型的數字）。
    static let liftSeconds = 0.12

    /// 後台名單的一隻。名單的順序就是一家的順序，最前面的是第一隻。
    struct CastMember: Sendable {
        let id: CharacterID
        /// 這隻的動作資料（已經換好替身的，見 `StandIn`）。
        var motions: CharacterMotions = .placeholder
        /// 閒晃的資料；nil 時牠不會自己找事做，只照事件動（資料讀不到時，或測試）。
        var wander: WanderConfig? = nil
        /// 點一下的反應；nil 時被點只會哈囉（資料讀不到時，或測試）。
        var interactions: InteractionConfig? = nil
    }

    /// 會改變世界的事。
    enum Event: Equatable, Sendable {
        /// 讓後台名單裡的一隻站到某一點上台，之後問牠的閒晃要做什麼。不在名單裡或已經在台上時不做事。
        case enter(CharacterID, at: TilePosition)
        /// 下台：正在做的事直接停掉，不回報。
        case leave(CharacterID)
        /// 把台上的一隻放到某一點（之後的「拎起來」也用它）。正在走、停在半路或在床上時不做事。
        case place(CharacterID, at: TilePosition)
        /// 主人點了這一隻。`at` 是點的當下，由外面取，只用來記錄。`sinceLastTap` 是離上一次點這隻幾秒（真實時間，
        /// 由外面從事件紀錄算好；從來沒被點過是 `.infinity`），判斷是不是離開一陣子後的第一次點。
        case ownerTapped(CharacterID, at: Date, sinceLastTap: Double = 0)
        /// 直接交給這一隻的狀態機，例如要牠走去某一格。
        case input(CharacterID, CharacterBehavior.Input)
        /// 台上每一隻的睏意一下子加這麼多（除錯用的「加睏意」按鈕，作者 2026-11-20 要求）。
        case addSleepiness(Double)
        /// 主人要拎起這一隻（ADR 0014）。`at` 是那一刻，由外面取，只用來記錄。拎不起來時不理；不給拎（耐心不夠）時播不耐煩。
        case pickUp(CharacterID, at: Date)
        /// 被拎著那隻正下方的地板上的點（畫面準備從手指換算）。同一個節拍收到好幾個，只用最後一個。沒被拎著時不理。
        case holdAt(CharacterID, TilePosition)
        /// 主人放開（ADR 0014）。沒被拎著時不理。
        case release(CharacterID, at: Date)
    }

    /// 這個節拍發生的事，交給外面（事件紀錄、之後的觸覺與台詞）。
    enum Output: Equatable, Sendable {
        /// 主人點了這一隻（不論牠有沒有回應都記）。
        case ownerTapped(CharacterID, at: Date)
        /// 動作播完或站滿。
        case finished(CharacterID)
        /// 走到了哪一格（到不了、等太久放棄時是停下來的那一格）。
        case arrived(CharacterID, Tile)
        /// 主人拎起了這一隻（ADR 0014，拎得起來才有）。
        case pickedUp(CharacterID, at: Date)
        /// 放開時甩出去了（ADR 0014）。
        case flung(CharacterID, at: Date)
    }

    /// 停在兩格之間：從 `from` 往 `to` 走了 `fraction`（0～1，不含兩端）。
    struct Midway: Equatable, Sendable {
        let from: Tile
        let to: Tile
        let fraction: Double
    }

    /// 台上一隻角色。
    private struct Character: Sendable {
        let id: CharacterID
        let motions: CharacterMotions
        var behavior = CharacterBehavior()
        var wander: WanderRoutine?
        /// 站在地板的哪一點；移動時一直變。
        var position: TilePosition
        /// 面向哪裡：一開始面向鏡頭；移動時是這一段的方向，走到後維持；播動作時照動作資料轉（例如哈囉轉回正面）；站著時照意圖轉。
        var facing: Facing = .front
        /// 正在播的動作：哪個意圖、播多久、開始的模擬時間。
        var playing: (intent: CharacterBehavior.Intent, duration: Double, start: Double)?
        /// 站著要站到幾秒。
        var standUntil: Double?
        var walking: Walk?
        /// 移動被打斷時停在兩格之間；在格子中心時是 nil。
        var midway: Midway?
        /// 睏意；閒晃的資料沒有 `sleepiness` 時是 nil（不會打瞌睡）。
        var sleepiness: Sleepiness?
        /// 打瞌睡或睡覺時，什麼時候自己醒來（模擬的秒）；醒著是 nil。
        var restUntil: Double?
        /// 離地多高（單位）；在地板上是 0。
        var height = 0.0
        /// 在床上（含上床、下床）時的床位；不在床上是 nil。
        var bed: BedPlace?
        /// 點一下的反應的資料；nil 時被點只會哈囉。
        let interactions: InteractionConfig?
        /// 離開一陣子後還沒回應過：下一次回應是開心哈囉。
        var owesGreeting = false
        /// 耐心值；資料沒有 `patience` 時是 nil（不會不耐煩）。
        var patience: Patience?
        /// 當下的動作播完後接著播的反應（不耐煩、醒來後的開心哈囉）；沒有是 nil。
        var pendingReaction: String?
        /// 睡著時排定的下一次翻身（ADR 0013）；沒在睡、或這隻不換睡姿時是 nil。
        var turn: Turn?
        /// 被拎著（ADR 0014）；沒被拎著是 nil。
        var held: Held?
        /// 放開後到落地（ADR 0014）；其他時候是 nil。
        var landing: Landing?
        /// 整隻轉幾度（ADR 0014，畫面上順時針為正），以捏的地方為中心；交給快照。
        var rotation = 0.0
        /// 快照要標的落點（ADR 0014）：拎著時、放開後在空中時。
        var mark: Tile?
    }

    /// 被拎著（ADR 0014）。
    private struct Held: Sendable {
        /// 拎起來的模擬時間。
        let since: Double
        /// 拎起來那一刻站的點與離地高度：捏的地方從這裡追上手指。
        let from: TilePosition
        let fromHeight: Double
        /// 最新的手指點：牠正下方的地板上（畫面準備換算好送來）。
        var target: TilePosition
        var swing = HeldSwing()
    }

    /// 放開後到落地（ADR 0014）：分段的動作的位移從放開的地方（`from`、`height`）到落地的格子；空中那一段整隻從
    /// 放開那一刻的角度轉回來，甩出去另外往 `direction`（畫面右 1、左 -1）多轉那一段的 `spin`。
    private struct Landing: Sendable {
        let tile: Tile
        let from: TilePosition
        let height: Double
        let angle: Double
        let direction: Double
    }

    /// 排定的翻身（ADR 0013）。
    private struct Turn: Sendable {
        /// 換成什麼：一個睡姿，或先揍同伴（`.stir`）再睡揍完的睡姿。也是快照的「已經排定的動作」。
        let next: [CharacterBehavior.Intent]
        /// 什麼時候換（模擬的秒）：剛好是睡姿循環的結尾。
        let at: Double
    }

    /// 一隻角色佔住的床位（ADR 0011）。
    private struct BedPlace: Sendable {
        let slot: FurnitureSlotID
        /// 上床前站的格子，下床時是要落地的格子。
        var floor: Tile
        /// 現在佔住 `floor`：剛開始上床、正在跳下床。
        var holdsFloor = true
        /// 在床邊等落地的格子空出來：動作停在第幾秒；沒在等是 nil。
        var pausedAt: Double?
    }

    /// 正在走的一段路。
    private struct Walk: Sendable {
        let path: RoomPath
        let pace: CharacterBehavior.Pace
        /// 一秒走幾格（這隻這種快慢的步態）。
        let speed: Double
        /// 照速度從這個時間開始走；等別隻讓路時往後推，等的時間不算。
        var start: Double
        /// 在路上走了幾格；走過格子中心時剛好是整數。
        var distance = 0.0
        /// 前面那一格被別隻佔住、停在格子中心等的開始時間；沒在等是 nil。
        var waitingSince: Double?
        /// 等的時候，下次試著繞路的時間。
        var nextDetour: Double?

        /// 走了幾秒：步態的片段照這個播。
        var elapsed: Double { distance / speed }
    }

    let room: RoomLayout
    /// 後台名單，依一家的順序。
    private let cast: [CastMember]
    /// 已經跑完幾個節拍。
    private(set) var tick = 0
    /// 台上的角色，依上台先後。
    private var characters: [Character] = []
    /// 還沒處理的事件，依送來的順序。
    private var pending: [Event] = []
    private var rng: SeededRandom

    /// 建立時台上沒有角色；用 `.enter` 事件讓牠們上台。`seed` 是閒晃用的亂數種子。
    init(room: RoomLayout, cast: [CastMember], seed: UInt64) {
        self.room = room
        self.cast = cast
        rng = SeededRandom(seed: seed)
    }

    /// 模擬的時間（秒）。
    var time: Double { Double(tick) / Double(Self.ticksPerSecond) }

    /// 台上有誰，依上台先後。
    var onStage: [CharacterID] { characters.map(\.id) }

    /// 還有東西在動、或有事件在等：要繼續跑節拍。否則可以停下來，等事件或 `wakeAt`。
    var isActive: Bool { !pending.isEmpty || isMoving }

    /// 有角色正在播動作或移動。站著不算：畫面不動，只要到時間（`wakeAt`）再跑。
    var isMoving: Bool { characters.contains { $0.playing != nil || $0.walking != nil } }

    /// 沒有東西在動時，下次要醒來的模擬時間（最早站滿、或打瞌睡、睡覺該醒的那隻）；沒有排定的事是 nil。
    var wakeAt: Double? { characters.flatMap { [$0.standUntil, $0.restUntil].compactMap { $0 } }.min() }

    /// 台上某一隻的狀態機；不在台上是 nil。
    func behavior(of id: CharacterID) -> CharacterBehavior? {
        characters.first { $0.id == id }?.behavior
    }

    /// 台上某一隻現在的耐心；不在台上或沒有耐心的資料時是 nil。
    func patience(of id: CharacterID) -> Double? {
        characters.first { $0.id == id }?.patience?.level(at: time)
    }

    /// 台上某一隻現在的睏意（0～100）；不在台上或沒有睏意的資料時是 nil。
    func sleepiness(of id: CharacterID) -> Double? {
        characters.first { $0.id == id }?.sleepiness?.level(at: time)
    }

    /// 這個節拍結束時的樣子。
    var snapshot: SimulationSnapshot {
        SimulationSnapshot(tick: tick, characters: characters.map { character in
            SimulationSnapshot.Character(id: character.id, position: character.position, facing: character.facing,
                                         activity: Self.activity(of: character), height: character.height,
                                         support: character.bed?.slot.furniture, meters: Self.meters(of: character),
                                         upcoming: Self.upcoming(of: character), pickUp: Self.pickUpState(of: character, at: time),
                                         rotation: character.rotation, landing: character.mark)
        }, isActive: isActive, wakeAt: wakeAt)
    }

    /// 已經排定、接下來會播的動作（ADR 0012）：走去床邊時是上床、睡覺；上床時是睡覺；坐下時是打瞌睡；
    /// 睡著時是下一次翻身（ADR 0013）；揍人、被揍到時是播完接著睡的睡姿。
    private static func upcoming(of character: Character) -> [CharacterBehavior.Intent] {
        switch character.behavior.intent {
        case .climbIn: return [.firstSleep]
        case .sitDown: return [.doze]
        case .move: return character.wander?.headingToBed == true ? [.climbIn, .firstSleep] : []
        case .sleep: return character.turn?.next ?? []
        case .stir(_, let then): return [.sleep(then)]
        default: return []
        }
    }

    // MARK: - 事件與節拍

    /// 排進佇列，下一個節拍開頭處理。
    mutating func send(_ event: Event) {
        pending.append(event)
    }

    /// 跑一個節拍，回傳這個節拍發生的事。
    mutating func step() -> [Output] {
        var outputs: [Output] = []
        // 1. 節拍開頭：依序處理事件；新上台的等事件處理完再一起問閒晃，才看得到同一批上台的別隻
        let start = time
        let events = pending
        pending.removeAll()
        var entered: [CharacterID] = []
        for event in events {
            if let id = handle(event, now: start, outputs: &outputs) { entered.append(id) }
        }
        for id in entered { wander(id, now: start) }

        // 2. 推進到節拍結束
        tick += 1
        let now = time
        var finished: [CharacterID] = []
        var arrived: [(id: CharacterID, tile: Tile)] = []
        var cues: [(id: CharacterID, name: String)] = []
        for index in characters.indices {
            cues += passedCues(index, from: start, to: now).map { (characters[index].id, $0) }
            advanceStages(index, now: now)
            advanceHeld(index, now: now, dt: now - start)
            advanceLanding(index, now: now)
            if let playing = characters[index].playing, characters[index].bed?.pausedAt == nil,
               now - playing.start >= playing.duration {
                characters[index].playing = nil
                finished.append(characters[index].id)
            }
            if let until = characters[index].standUntil, now >= until {
                characters[index].standUntil = nil
                finished.append(characters[index].id)
            }
            if let until = characters[index].restUntil, now >= until {
                let resting = characters[index].behavior.intent
                input(characters[index].id, resting.isAsleep ? .sleepEnded : .dozeEnded, now: now)
            }
            // 睡飽先醒；還在睡、到了排定的時間就翻身
            if let turn = characters[index].turn, now >= turn.at, case .sleep = characters[index].behavior.intent {
                turnOver(index, turn, now: now)
            }
            if let tile = advanceWalk(index, now: now) { arrived.append((characters[index].id, tile)) }
        }
        // 事件標記等每一隻都推進完再處理，不影響同一個節拍裡別隻的推進
        for cue in cues {
            if let index = index(of: cue.id) { self.cue(cue.name, from: index, now: now) }
        }

        // 3. 回報給各自的狀態機，回到待機就問閒晃
        for id in finished {
            outputs.append(.finished(id))
            input(id, .motionFinished, now: now)
            if !playPending(id, now: now) { wander(id, now: now) }
        }
        for arrival in arrived {
            outputs.append(.arrived(arrival.id, arrival.tile))
            input(arrival.id, .arrived, now: now)
            wander(arrival.id, now: now)
        }
        return outputs
    }

    /// 沒有東西在動時，直接跳到第 `newTick` 個節拍：停下來的期間不補跑節拍（ADR 0008）。有東西在動時不做事。
    /// 在等的事件留著，在跳過之後的下一個節拍生效（例如閒置很久後主人點一下，用的是現在的時間）；
    /// 站著的那隻如果在這段期間站滿了，下一個節拍就回報。
    mutating func skip(to newTick: Int) {
        guard !isMoving, newTick > tick else { return }
        tick = newTick
    }

    /// 處理一個事件；有角色上台時回傳牠。
    private mutating func handle(_ event: Event, now: Double, outputs: inout [Output]) -> CharacterID? {
        switch event {
        case .enter(let id, let position):
            guard index(of: id) == nil, let member = cast.first(where: { $0.id == id }) else { return nil }
            var character = Character(id: id, motions: member.motions,
                                      wander: member.wander.map { WanderRoutine(config: $0, room: room) },
                                      position: position, interactions: member.interactions)
            // 耐心：打開 App 時是滿的（不跨次保存）
            character.patience = member.interactions?.patience.map {
                Patience(max: $0.max, recoverPerSecond: $0.recoverPerSecond, at: now)
            }
            if let config = member.wander?.sleepiness {
                // 打開 App 時從範圍裡隨機開始（不跨次保存）
                character.sleepiness = Sleepiness(value: Double.random(in: config.start, using: &rng), at: now,
                                                  perSecond: config.risePerMinute.still / 60)
            }
            characters.append(character)
            return id
        case .leave(let id):
            characters.removeAll { $0.id == id }
        case .place(let id, let position):
            guard let index = index(of: id), characters[index].walking == nil, characters[index].midway == nil,
                  characters[index].bed == nil else { return nil }
            characters[index].position = position
        case .ownerTapped(let id, let date, let sinceLastTap):
            // 主人點了就記下，不論角色當下有沒有回應
            outputs.append(.ownerTapped(id, at: date))
            if let index = index(of: id) { tapped(index, sinceLastTap: sinceLastTap, now: now) }
        case .input(let id, let request):
            input(id, request, now: now)
        case .addSleepiness(let amount):
            for index in characters.indices where characters[index].sleepiness != nil {
                characters[index].sleepiness?.add(amount, at: now)
                if characters[index].behavior.intent.rests { scheduleWake(index, now: now) }
            }
        case .pickUp(let id, let date):
            guard let index = index(of: id) else { return nil }
            switch Self.pickUpState(of: characters[index], at: now) {
            case .allowed:
                outputs.append(.pickedUp(id, at: date))
                pickUp(index, now: now)
            case .refused:
                // 耐心不夠，不給拎：播不耐煩（不扣耐心）
                if let motion = characters[index].interactions?.patience?.motion { input(id, .reactRequested(motion), now: now) }
            case .no:
                break
            }
        case .holdAt(let id, let point):
            if let index = index(of: id), characters[index].held != nil { characters[index].held?.target = point }
        case .release(let id, let date):
            if let index = index(of: id) { release(index, date: date, now: now, outputs: &outputs) }
        }
        return nil
    }

    /// 交給這一隻的狀態機；意圖變了就照新的意圖做。要牠上床時先選好床位，選不到（不在床邊、床位被佔走）就不理。
    private mutating func input(_ id: CharacterID, _ request: CharacterBehavior.Input, now: Double) {
        guard let index = index(of: id) else { return }
        var place: BedPlace?
        if request == .sleepRequested {
            place = bedPlace(for: index)
            if place == nil { return }
        }
        let before = characters[index].behavior.intent
        guard characters[index].behavior.handle(request) else { return }
        if let place { characters[index].bed = place }
        apply(index, now: now, from: before)
    }

    /// 這一隻在待機的話，問牠的閒晃下一步做什麼，交給狀態機。台上別隻的格子（正在走的話是牠要去的那一格）一起給閒晃。
    private mutating func wander(_ id: CharacterID, now: Double) {
        guard let index = index(of: id), characters[index].behavior.intent == .idle,
              var routine = characters[index].wander else { return }
        let others = Set(characters.indices.filter { $0 != index }.map { Self.whereabouts(of: characters[$0]) })
        // 沒有打瞌睡、睡覺的動作（例如灰色剪影）就不打瞌睡、不去床上睡
        let canDoze = characters[index].motions.motion(named: "doze") != nil
        let sleepiness = canDoze ? characters[index].sleepiness?.level(at: now) : nil
        let freeSlots = characters[index].motions.canSleep ? self.freeSlots : []
        let here = Tile(containing: characters[index].position)
        var next = routine.next(from: here, others: others, now: now, sleepiness: sleepiness, freeSlots: freeSlots, using: &rng)
        if next == .sleep, bedPlace(for: index) == nil {
            // 走到了床位卻被佔走，或在半路放棄走到：改去另一個空的床位，沒有就做別的事
            next = routine.retryBed(from: here, others: others, freeSlots: freeSlots, using: &rng)
                ?? routine.next(from: here, others: others, now: now, sleepiness: sleepiness, using: &rng)
        }
        characters[index].wander = routine
        if let next { input(id, next.request, now: now) }
    }

    /// 照狀態機現在的意圖做：換播對應的動作、站著，或開始移動。
    /// - 播動作（例如哈囉）：照這隻的動作資料播多久、轉向哪裡（企鵝的哈囉只有正面的圖，所以轉回正面，作者 2026-11-18 決定）。
    ///   這隻沒有這個動作時播 0 秒，下一個節拍就回報播完。
    /// - 移動：從現在的位置找路；到不了時停在原地，下一個節拍就回報走到。停在兩格之間時見 `route`。
    /// - 移動被別的意圖打斷（例如被點就哈囉）：停在當下的位置，記下停在哪兩格之間。
    /// - 站著：轉向意圖給的方向（nil 不轉），站滿後回報播完。
    /// - 待機：不換方向，走到後維持走的方向。
    /// - 循環的動作（例如打瞌睡，ADR 0010）一直播，不會播完。
    /// - 分段的動作（例如上床，ADR 0011）：方向、位置與離地高度照每一段，見 `advanceStages`。
    /// - 不在床上了（下床落地）：放開床位，回到地板上。
    /// - 睏意照新的意圖改變增減的速度；打瞌睡、睡覺時算好什麼時候自己醒來，醒來（或被點醒）時閒晃開始算冷卻。
    /// - 睡姿（ADR 0013）：揍人、被揍到（`previous`）播完回到睡姿時，從片段播完的那一刻接著播；開始睡一個睡姿時排定下一次翻身。
    private mutating func apply(_ index: Int, now: Double, from previous: CharacterBehavior.Intent? = nil) {
        let intent = characters[index].behavior.intent
        if let name = intent.motionName {
            let motion = characters[index].motions.motion(named: name)
            characters[index].playing = (intent, motion.map { $0.loops ? .infinity : $0.duration } ?? 0, now)
            if let turn = motion?.facing { characters[index].facing = turn }
            if let played = Self.resumes(after: previous, into: intent), let cycle = motion?.cycle,
               let length = characters[index].motions.motion(named: played)?.duration {
                characters[index].playing?.start = now - length.truncatingRemainder(dividingBy: cycle)
            }
        } else {
            characters[index].playing = nil
        }
        if !intent.isHeld { characters[index].held = nil }
        if !intent.isLanding { characters[index].landing = nil }
        if !intent.isHeld && !intent.isLanding {
            characters[index].rotation = 0
            characters[index].mark = nil
            if characters[index].bed == nil { characters[index].height = 0 }
        }
        if intent.isInBed {
            characters[index].bed?.pausedAt = nil
            advanceStages(index, now: now)
        } else if characters[index].bed != nil {
            characters[index].bed = nil
            characters[index].height = 0
        }
        updateSleepiness(index, now: now)
        if case .sleep(let name) = intent {
            characters[index].turn = nextTurn(index, after: name, now: now)
        } else {
            characters[index].turn = nil
        }
        if let walk = characters[index].walking { characters[index].midway = Self.midway(of: walk) }
        characters[index].walking = nil
        characters[index].standUntil = nil
        switch intent {
        case .idle, .react, .sitDown, .doze, .dozeStir, .standUp, .wakeStartled, .climbIn, .sleep, .stir, .wakeTapped, .wakeRested,
             .liftOff, .held, .dropped, .flung:
            break
        case .stand(let facing, let seconds):
            if let facing { characters[index].facing = facing }
            characters[index].standUntil = now + seconds
        case .move(let goal, let pace):
            let speed = characters[index].motions.gait(for: pace).tilesPerSecond
            let (path, walked) = Self.route(from: characters[index].position, midway: characters[index].midway, to: goal,
                                            avoiding: takenByOthers(except: index), in: room)
            // 已經走了一段（從半路出發）時，把開始的時間往前推，位置與步態都從那裡接著算
            characters[index].midway = nil
            characters[index].walking = Walk(path: path, pace: pace, speed: speed,
                                             start: now - walked / speed, distance: walked)
            moveAlong(index, distance: walked)
        }
    }

    // MARK: - 點一下的反應

    /// 主人點了這一隻（A1 第 14 項，見最上面的說明）。
    private mutating func tapped(_ index: Int, sinceLastTap: Double, now: Double) {
        let id = characters[index].id, config = characters[index].interactions, motions = characters[index].motions
        let has = { (name: String) in motions.motion(named: name) != nil }
        if let greeting = config?.greeting, has(greeting.motion), sinceLastTap >= greeting.afterSeconds {
            characters[index].owesGreeting = true
        }
        switch characters[index].behavior.intent {
        case .idle, .stand, .move:
            if characters[index].facing.facesAway, let name = config?.pickReaction(facingAway: true, has: has, using: &rng) {
                // 背對嚇一跳（作者 2026-11-27 決定）：照樣扣耐心；點下去時耐心已經低於門檻就直接不耐煩、不嚇一跳。
                // 開心哈囉都留到下一次
                if losePatience(index, now: now), let patience = config?.patience {
                    input(id, .reactRequested(patience.motion), now: now)
                } else {
                    input(id, .reactRequested(name), now: now)
                }
            } else if characters[index].owesGreeting, let greeting = config?.greeting {
                characters[index].owesGreeting = false
                input(id, .reactRequested(greeting.motion), now: now)
            } else if losePatience(index, now: now), let patience = config?.patience {
                input(id, .reactRequested(patience.motion), now: now)
            } else if let name = config?.pickReaction(facingAway: false, has: has, using: &rng) {
                input(id, .reactRequested(name), now: now)
            } else {
                input(id, .ownerTapped, now: now)
            }
        case .react(let name):
            // 開心哈囉、不耐煩時的點不扣；其他反應播放中的點扣耐心，已經低於門檻就等播完再不耐煩
            guard name != config?.greeting?.motion, name != config?.patience?.motion else { return }
            if losePatience(index, now: now), let patience = config?.patience {
                characters[index].pendingReaction = patience.motion
            }
        case .sitDown:
            // 坐下途中被點照舊一點就醒
            wakeUp(index, now: now)
        case .doze, .dozeStir:
            tappedAsleep(index, startle: characters[index].interactions?.asleep?.dozing, now: now)
        case .sleep(let pose), .stir(_, let pose):
            // 被點沒醒：這個睡姿的被點嚇到（身體不跳不抖，作者 2026-12-01），沒寫的話用被揍到
            let entry = characters[index].wander?.config.sleepiness?.sleep?.poses?.first { $0.motion == pose }
            tappedAsleep(index, startle: entry?.nudged ?? entry?.bumped, then: pose, now: now)
        case .standUp, .wakeStartled, .climbIn, .wakeTapped, .wakeRested, .liftOff, .held, .dropped, .flung:
            // 醒來、上下床、被拎著、放下時不理，也不扣耐心；欠著的開心哈囉留到下一次回應
            break
        }
    }

    /// 睡著時被點醒：照原本的規則醒來，欠著的開心哈囉醒來後接著播。`annoyed` 有值時改成醒來後播不耐煩（被吵醒），開心哈囉留到下一次。
    private mutating func wakeUp(_ index: Int, annoyed: String? = nil, now: Double) {
        input(characters[index].id, .ownerTapped, now: now)
        if let annoyed {
            characters[index].pendingReaction = annoyed
        } else if characters[index].owesGreeting, let greeting = characters[index].interactions?.greeting {
            characters[index].owesGreeting = false
            characters[index].pendingReaction = greeting.motion
        }
    }

    /// 床上睡著、打瞌睡時被點（作者 2026-12-01 決定；見 `InteractionConfig` 的 `asleep`）：每一下都扣耐心；點下去時已經低於門檻
    /// 就一定醒、醒來後不耐煩；不然照機率醒，沒醒就播 `startle`（床上是這個睡姿的被點嚇到，打瞌睡是坐著被嚇到），播完接著睡（`then`）
    /// 或打瞌睡。正在播被揍到、揍人、被嚇到時沒醒就不另外反應。資料沒有 `asleep`、或沒有那個動作時照舊一點就醒。
    private mutating func tappedAsleep(_ index: Int, startle: String?, then pose: String = "", now: Double) {
        let config = characters[index].interactions
        guard let asleep = config?.asleep else { return wakeUp(index, now: now) }
        if losePatience(index, now: now), let patience = config?.patience { return wakeUp(index, annoyed: patience.motion, now: now) }
        if Double.random(in: 0..<1, using: &rng) < asleep.wakeChance { return wakeUp(index, now: now) }
        switch characters[index].behavior.intent {
        case .sleep, .doze: break
        default: return
        }
        if let startle, characters[index].motions.motion(named: startle) != nil {
            input(characters[index].id, .stirRequested(startle, then: pose), now: now)
        } else {
            wakeUp(index, now: now)
        }
    }

    /// 被點一下：點下去那一刻耐心已經低於門檻時回傳 true（不耐煩），再照樣扣 `perTap`（一直戳就一直低）。
    /// 回升到門檻以上，下一次點就恢復平常的反應（作者 2026-11-27 決定）。這隻沒有耐心值、或沒有不耐煩的動作時不扣，回傳 false。
    private mutating func losePatience(_ index: Int, now: Double) -> Bool {
        guard let config = characters[index].interactions?.patience, let patience = characters[index].patience,
              characters[index].motions.motion(named: config.motion) != nil else { return false }
        let tooLow = patience.level(at: now) < config.below
        characters[index].patience?.spend(config.perTap, at: now)
        return tooLow
    }

    /// 當下的動作播完、回到閒著（或接著走）時，播等著的反應；播了回傳 true（不問閒晃）。
    private mutating func playPending(_ id: CharacterID, now: Double) -> Bool {
        guard let index = index(of: id), let name = characters[index].pendingReaction else { return false }
        characters[index].pendingReaction = nil
        input(id, .reactRequested(name), now: now)
        return characters[index].behavior.intent == .react(name)
    }

    // MARK: - 床

    /// 沒有別隻佔住的床位，依箱庭的順序。
    private var freeSlots: [FurnitureSlotID] {
        let used = Set(characters.compactMap { $0.bed?.slot })
        return room.slotIDs.filter { !used.contains($0) }
    }

    /// 這一隻站的格子可以上哪個空的床位：把這一格當成第一個選擇的床位優先。不在床邊、或床位都被佔走是 nil。
    private func bedPlace(for index: Int) -> BedPlace? {
        guard characters[index].bed == nil, characters[index].midway == nil else { return nil }
        let here = Tile(containing: characters[index].position)
        let choices = freeSlots.compactMap { id in room.slot(id).entries.firstIndex(of: here).map { (id: id, order: $0) } }
        return choices.min { $0.order < $1.order }.map { BedPlace(slot: $0.id, floor: here) }
    }

    /// 分段的動作（ADR 0011）這一刻的方向、位置與離地高度：位移的端點是這隻的床位（床邊、床位）與地板的格子。
    /// 要跳下床時先挑沒被佔住的格子落地；都被佔住就停在跳之前，空出來再接著播。
    private mutating func advanceStages(_ index: Int, now: Double) {
        guard let playing = characters[index].playing, var bed = characters[index].bed,
              let name = playing.intent.motionName, let motion = characters[index].motions.motion(named: name) else { return }
        var t = now - playing.start
        if let paused = bed.pausedAt {
            guard let tile = landing(for: index, slot: bed.slot) else { return }
            bed.floor = tile
            bed.holdsFloor = true
            bed.pausedAt = nil
            t = paused
            characters[index].playing?.start = now - paused
        }
        guard let (stage, local) = motion.stage(at: t) else { return }
        let leaving = motion.stages[stage].travel?.to == .entry
        var localTime = local, current = stage
        if leaving, !bed.holdsFloor {
            if let tile = landing(for: index, slot: bed.slot) {
                bed.floor = tile
                bed.holdsFloor = true
            } else {
                // 停在這一段開始之前，也就是上一段的結尾
                bed.pausedAt = motion.stageStart(stage)
                current = max(0, stage - 1)
                localTime = motion.stages[current].duration
            }
        } else if !leaving {
            bed.holdsFloor = playing.intent == .climbIn && stage == 0
        }
        characters[index].bed = bed
        if let look = motion.stages[current].look, let facing = Facing(rawValue: look) { characters[index].facing = facing }
        // 這一段沒有位移時，停在前面最近一段位移的終點
        guard let moving = motion.stages[...current].lastIndex(where: { $0.travel != nil }),
              let travel = motion.stages[moving].travel else { return }
        let (ratio, lift) = travel.at(moving == current ? localTime : motion.stages[moving].duration)
        let a = point(travel.from, bed), b = point(travel.to, bed)
        characters[index].position = TilePosition(i: a.at.i + (b.at.i - a.at.i) * ratio, j: a.at.j + (b.at.j - a.at.j) * ratio)
        characters[index].height = a.height + (b.height - a.height) * ratio + lift
    }

    /// 位移的端點在箱庭的哪裡、離地多高。
    private func point(_ place: CharacterMotions.Travel.Place, _ bed: BedPlace) -> (at: TilePosition, height: Double) {
        let slot = room.slot(bed.slot), height = Double(room.furniture[bed.slot.furniture].height)
        switch place {
        case .entry: return (bed.floor.center, 0)
        case .edge: return (slot.edge, height)
        case .slot: return (slot.position, height)
        case .release, .landing: return (bed.floor.center, 0)   // 拎起來的位移不在床上用（ADR 0014）
        }
    }

    /// 下床可以落在哪一格：依偏好，第一個沒被別隻佔住的；都被佔住是 nil。
    private func landing(for index: Int, slot: FurnitureSlotID) -> Tile? {
        let taken = takenByOthers(except: index)
        return room.slot(slot).entries.first { !taken.contains($0) }
    }

    // MARK: - 拎起來（ADR 0014）

    /// 這一隻這一刻拎不拎得起來：要有 `interactions.json` 的 `pickUp`、四個拎起來的動作與被拎著的 `hold`，
    /// 而且在待機、站著、移動中或反應中，不在床上。耐心低於門檻（有不耐煩的動作時）是不給拎。
    private static func pickUpState(of character: Character, at time: Double) -> SimulationSnapshot.PickUp {
        guard character.interactions?.pickUp != nil,
              CharacterMotions.pickUpMotions.allSatisfy({ character.motions.motion(named: $0) != nil }),
              character.motions.motion(named: "held")?.hold != nil,
              character.behavior.intent.canBePickedUp, character.bed == nil else { return .no }
        if let config = character.interactions?.patience, let patience = character.patience,
           character.motions.motion(named: config.motion) != nil, patience.level(at: time) < config.below {
            return .refused
        }
        return .allowed
    }

    /// 拎起來：打斷正在做的事（移動、反應），轉成斜前，從站的地方開始追上手指。
    private mutating func pickUp(_ index: Int, now: Double) {
        let character = characters[index]
        input(character.id, .pickedUp, now: now)
        guard characters[index].behavior.intent.isHeld else { return }
        characters[index].facing = character.facing.whenHeld
        characters[index].walking = nil
        characters[index].midway = nil
        characters[index].pendingReaction = nil
        characters[index].held = Held(since: now, from: character.position, fromHeight: character.height, target: character.position)
        characters[index].mark = nearestFreeTile(to: character.position, except: index)
    }

    /// 被拎著的一個節拍：捏的地方追上手指、離地 `hang`，算擺動、整隻轉幾度與落點。
    private mutating func advanceHeld(_ index: Int, now: Double, dt: Double) {
        guard var held = characters[index].held, characters[index].behavior.intent.isHeld,
              let spec = characters[index].motions.motion(named: "held")?.hold else { return }
        let k = Self.smooth((now - held.since) / Self.liftSeconds)
        let p = TilePosition(i: held.from.i + (held.target.i - held.from.i) * k, j: held.from.j + (held.target.j - held.from.j) * k)
        characters[index].position = p
        characters[index].height = held.fromHeight + (spec.hang - held.fromHeight) * k
        // 畫面上的橫向（單位）：等角的換算，和離地高度無關
        held.swing.step(x: Double(IsoProjection.tileWidth / 2) * (p.i - p.j), dt: dt, spec: spec.swing)
        characters[index].held = held
        characters[index].rotation = Self.heldRotation(characters[index], held: held, spec: spec, at: now)
        characters[index].mark = nearestFreeTile(to: p, except: index)
    }

    /// 被拎著這一刻整隻轉幾度（畫面上順時針為正）：往臉那邊斜（拎起來時花 `turnIn` 秒轉過去；左前的臉在左邊，往左下垂是逆時針）
    /// 加上擺動。
    private static func heldRotation(_ character: Character, held: Held, spec: CharacterMotions.Hold, at now: Double) -> Double {
        let side: Double = character.facing == .frontRight || character.facing == .backRight ? 1 : -1
        let k = spec.turnIn > 0 ? smooth((now - held.since) / spec.turnIn) : 1
        return side * spec.tilt * k + held.swing.degrees
    }

    /// 放開：晃得夠大就甩出去（往晃的方向走 1～2 格、扣耐心），不然正常放下；落在最近的地板空格。
    private mutating func release(_ index: Int, date: Date, now: Double, outputs: inout [Output]) {
        guard let held = characters[index].held, characters[index].behavior.intent.isHeld,
              let spec = characters[index].motions.motion(named: "held")?.hold else { return }
        let fling = characters[index].interactions?.pickUp?.fling
        let amplitude = held.swing.amplitude(spec.swing), direction = held.swing.direction(spec.swing)
        let flung = fling.map { amplitude >= $0.aboveDegrees } ?? false
        let p = characters[index].position
        var target = p
        if flung, let fling {
            // 晃得越大走得越遠；畫面上的左右在地板上是 i、j 的對角方向
            let k = min(1, max(0, (amplitude - fling.aboveDegrees) / max(spec.swing.maxDegrees - fling.aboveDegrees, 1e-9)))
            let tiles = fling.tiles[0] + (fling.tiles[1] - fling.tiles[0]) * k, step = direction * tiles / 2.squareRoot()
            target = TilePosition(i: p.i + step, j: p.j - step)
        }
        let tile = nearestFreeTile(to: target, except: index) ?? clamped(Tile(containing: p))
        characters[index].landing = Landing(tile: tile, from: p, height: characters[index].height,
                                            angle: characters[index].rotation, direction: direction)
        characters[index].held = nil
        if flung, let fling {
            outputs.append(.flung(characters[index].id, at: date))
            characters[index].patience?.spend(fling.patience, at: now)
        }
        input(characters[index].id, .released(flung: flung), now: now)
        advanceLanding(index, now: now)
    }

    /// 放開後到落地：分段的動作播到哪一段，照那一段（或前面最近一段）的位移從放開的地方移到落地的格子，位移播完停在格子中心、離地 0。
    /// 空中那一段（從放開的地方出發的那一段）整隻從放開那一刻的角度轉回 0，加上往甩的方向多轉 `spin`。
    private mutating func advanceLanding(_ index: Int, now: Double) {
        guard let landing = characters[index].landing, let playing = characters[index].playing, playing.intent.isLanding,
              let name = playing.intent.motionName, let motion = characters[index].motions.motion(named: name),
              let (stage, local) = motion.stage(at: now - playing.start) else { return }
        let end = (at: landing.tile.center, height: 0.0)
        guard let moving = motion.stages[...stage].lastIndex(where: { $0.travel != nil }),
              let travel = motion.stages[moving].travel else {
            characters[index].position = end.at
            characters[index].height = end.height
            characters[index].rotation = 0
            characters[index].mark = nil
            return
        }
        let point = { (place: CharacterMotions.Travel.Place) in
            place == .release ? (at: landing.from, height: landing.height) : end
        }
        let time = moving == stage ? local : motion.stages[moving].duration
        let (ratio, lift) = travel.at(time)
        let a = point(travel.from), b = point(travel.to)
        // 走到底時剛好停在終點（格子中心），不留內插的誤差
        characters[index].position = ratio >= 1 ? b.at
            : TilePosition(i: a.at.i + (b.at.i - a.at.i) * ratio, j: a.at.j + (b.at.j - a.at.j) * ratio)
        characters[index].height = (ratio >= 1 ? b.height : a.height + (b.height - a.height) * ratio) + lift
        let aloft = moving == stage && travel.from == .release && local < motion.stages[stage].duration
        if aloft {
            let u = local / motion.stages[stage].duration
            characters[index].rotation = landing.angle * (1 - Self.smooth(u)) + landing.direction * motion.stages[stage].spin * sin(.pi * u)
        } else {
            characters[index].rotation = 0
        }
        characters[index].mark = aloft ? landing.tile : nil
    }

    /// 離地板上這一點最近的空格：站得上去（地板、沒有家具），別隻沒站在那裡、也沒有正要走過去（拎著的不算）。都沒有是 nil。
    private func nearestFreeTile(to point: TilePosition, except index: Int) -> Tile? {
        var taken = takenByOthers(except: index)
        for i in characters.indices where i != index && !characters[i].behavior.intent.isHeld {
            taken.insert(Self.whereabouts(of: characters[i]))
        }
        var best: (tile: Tile, distance: Double)?
        for i in 0..<room.widthTiles {
            for j in 0..<room.depthTiles {
                let tile = Tile(i: i, j: j)
                guard room.isWalkable(tile), !taken.contains(tile) else { continue }
                let c = tile.center, d = (c.i - point.i) * (c.i - point.i) + (c.j - point.j) * (c.j - point.j)
                if best.map({ d < $0.distance - 1e-12 }) ?? true { best = (tile, d) }
            }
        }
        return best?.tile
    }

    /// 限制在地板裡的格子。
    private func clamped(_ tile: Tile) -> Tile {
        Tile(i: min(max(tile.i, 0), room.widthTiles - 1), j: min(max(tile.j, 0), room.depthTiles - 1))
    }

    /// 0～1 平滑地變化（超出範圍的停在兩端）。
    private static func smooth(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x * x * (3 - 2 * x)
    }

    // MARK: - 換睡姿、揍到同伴（ADR 0013）

    /// 開始睡 `current` 這個睡姿時，排定下一次翻身：秒數在 `switchSeconds` 裡隨機挑，對齊到這個循環的結尾；
    /// 床位揍得到別的床位的話，先照機率決定要不要改成揍到同伴，不然照權重從其他睡姿挑。這隻不換睡姿時是 nil。
    private mutating func nextTurn(_ index: Int, after current: String, now: Double) -> Turn? {
        let motions = characters[index].motions
        guard let config = characters[index].wander?.config.sleepiness?.sleep, let poses = config.poses,
              let seconds = config.switchSeconds, let start = characters[index].playing?.start,
              let cycle = motions.motion(named: current)?.cycle else { return nil }
        let loops = { (name: String) in motions.motion(named: name)?.loops == true }
        let wait = Double.random(in: seconds, using: &rng)
        let at = start + max(1, ((now + wait - start) / cycle).rounded(.up)) * cycle
        if let kick = config.kick, reachedSlot(of: index) != nil, motions.motion(named: kick.motion) != nil, loops(kick.then),
           Double.random(in: 0..<1, using: &rng) < kick.chance {
            return Turn(next: [.stir(kick.motion, then: kick.then), .sleep(kick.then)], at: at)
        }
        let choices = poses.filter { $0.motion != current && $0.weight > 0 && loops($0.motion) }
        let total = choices.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        var pick = Double.random(in: 0..<total, using: &rng)
        for pose in choices {
            if pick < pose.weight { return Turn(next: [.sleep(pose.motion)], at: at) }
            pick -= pose.weight
        }
        return Turn(next: [.sleep(choices[choices.count - 1].motion)], at: at)
    }

    /// 到了排定的時間翻身。要揍同伴時再看一次同伴：不在睡（被點醒、正在下床）就不揍，直接換成揍完要睡的睡姿。
    private mutating func turnOver(_ index: Int, _ turn: Turn, now: Double) {
        let id = characters[index].id
        characters[index].turn = nil
        switch turn.next.first {
        case .stir(let name, let then)?:
            input(id, partner(of: index) == nil ? .turnOver(then) : .stirRequested(name, then: then), now: now)
        case .sleep(let name)?:
            input(id, .turnOver(name), now: now)
        default:
            break
        }
    }

    /// 播到事件標記：`hit` 是揍到同伴，同伴還在睡就換成牠這個睡姿的被揍到，播完接著睡原本的睡姿。其他標記不處理。
    private mutating func cue(_ name: String, from index: Int, now: Double) {
        guard name == "hit", let other = partner(of: index), case .sleep(let pose) = characters[other].behavior.intent,
              let bumped = characters[other].wander?.config.sleepiness?.sleep?.poses?.first(where: { $0.motion == pose })?.bumped,
              characters[other].motions.motion(named: bumped) != nil else { return }
        input(characters[other].id, .stirRequested(bumped, then: pose), now: now)
    }

    /// 播完一次性的動作回到循環時，從片段播完的那一刻接著播（片段照循環的開頭算呼吸、點頭與 Z）：
    /// 揍人、被揍到之後回到那個睡姿；打瞌睡被嚇到之後回到打瞌睡。回傳剛播完的動作名稱；其他情況是 nil，循環從頭播。
    private static func resumes(after previous: CharacterBehavior.Intent?, into intent: CharacterBehavior.Intent) -> String? {
        switch (previous, intent) {
        case (.stir(let played, let then)?, .sleep(let pose)) where then == pose: return played
        case (.dozeStir(let played)?, .doze): return played
        case (.liftOff?, .held): return "liftOff"   // 剛拎起來播完接著拎著（ADR 0014）
        default: return nil
        }
    }

    /// 這個節拍（`from` 到 `to` 秒）播過的事件標記，依時間先後。
    private func passedCues(_ index: Int, from: Double, to: Double) -> [String] {
        guard let playing = characters[index].playing, let name = playing.intent.motionName,
              let cues = characters[index].motions.motion(named: name)?.cues, !cues.isEmpty else { return [] }
        let a = from - playing.start, b = to - playing.start
        return cues.filter { $0.value > a && $0.value <= b }.sorted { $0.value < $1.value }.map(\.key)
    }

    /// 這一隻的床位揍得到的床位；不在床上、或床位不會揍人時是 nil。
    private func reachedSlot(of index: Int) -> FurnitureSlotID? {
        guard let slot = characters[index].bed?.slot, let reached = room.slot(slot).reaches else { return nil }
        return FurnitureSlotID(furniture: slot.furniture, slot: reached)
    }

    /// 揍得到的那個床位上，正在睡（睡姿的循環）的同伴；沒有是 nil。
    private func partner(of index: Int) -> Int? {
        guard let target = reachedSlot(of: index) else { return nil }
        return characters.indices.first { other in
            guard other != index, characters[other].bed?.slot == target else { return false }
            if case .sleep = characters[other].behavior.intent { return true }
            return false
        }
    }

    // MARK: - 睏意

    /// 照現在的意圖改睏意增減的速度：打瞌睡、睡覺時下降，移動時照快慢增加，其他（站著、播動作）照站著增加。
    /// 打瞌睡、睡覺時算好什麼時候醒；醒著就清掉。剛醒來（自己醒、被點醒）時告訴閒晃開始算冷卻。
    private mutating func updateSleepiness(_ index: Int, now: Double) {
        let intent = characters[index].behavior.intent
        if intent == .standUp || intent == .wakeStartled { characters[index].wander?.dozeEnded(at: now) }
        if intent == .wakeTapped || intent == .wakeRested { characters[index].wander?.sleepEnded(at: now) }
        guard let config = characters[index].wander?.config.sleepiness, characters[index].sleepiness != nil else {
            characters[index].restUntil = nil
            return
        }
        let rise = config.risePerMinute
        let perMinute: Double
        switch intent {
        case .doze, .dozeStir: perMinute = -config.doze.fallPerMinute
        case .sleep, .stir: perMinute = -(config.sleep ?? config.doze).fallPerMinute
        case .move(_, .slow): perMinute = rise.slow
        case .move(_, .fast): perMinute = rise.fast
        default: perMinute = rise.still
        }
        characters[index].sleepiness?.change(perSecond: perMinute / 60, at: now)
        if intent.rests { scheduleWake(index, now: now) } else { characters[index].restUntil = nil }
    }

    /// 打瞌睡、睡覺什麼時候自己醒：睏意降到 `wakeBelow` 之後，等那個動作播完那一個循環（至少一個循環）。
    private mutating func scheduleWake(_ index: Int, now: Double) {
        guard let config = characters[index].wander?.config.sleepiness, let sleepiness = characters[index].sleepiness,
              let name = characters[index].behavior.intent.motionName else { return }
        let rest = characters[index].behavior.intent.isAsleep ? config.sleep ?? config.doze : config.doze
        let start = characters[index].playing?.start ?? now
        let ready = now + sleepiness.secondsUntil(fallingTo: rest.wakeBelow, from: now)
        guard let cycle = characters[index].motions.motion(named: name)?.cycle else {
            characters[index].restUntil = ready
            return
        }
        characters[index].restUntil = start + max(1, ((ready - start) / cycle).rounded(.up)) * cycle
    }

    // MARK: - 走路

    /// 推進一隻正在走的角色：位置照經過的時間前進；走到時回傳走到的那一格。
    /// 站在格子中心、要走進下一格之前，先看那一格有沒有被別隻佔住，佔住就停下來等（見 `wait`）。
    private mutating func advanceWalk(_ index: Int, now: Double) -> Tile? {
        guard var walk = characters[index].walking else { return nil }
        let tiles = walk.path.tiles
        let target = min(walk.speed * max(0, now - walk.start), Double(walk.path.steps))
        while walk.distance < target {
            let k = Int(walk.distance.rounded(.down))
            if Double(k) == walk.distance, isTaken(tiles[k + 1], except: index) {
                return wait(index, walk, now: now)
            }
            walk.distance = min(target, Double(k + 1))
        }
        walk.waitingSince = nil
        walk.nextDetour = nil
        characters[index].walking = walk
        moveAlong(index, distance: walk.distance)
        guard walk.distance >= Double(walk.path.steps) else { return nil }
        characters[index].walking = nil
        return walk.path.goal
    }

    /// 前面那一格被別隻佔住：停在格子中心等，站姿、面向那一格（作者 2026-11-19 決定：先等、等不到再繞路）。
    /// 等的時間不算進走路，對方走開後從這裡接著走。等了 `detourAfter` 秒還擋著，就找一條繞開別隻的路；
    /// 繞不過去就過一陣子再試，等滿 `giveUpAfter` 秒就放棄，停在這一格算走到。
    private mutating func wait(_ index: Int, _ walk: Walk, now: Double) -> Tile? {
        var walk = walk
        let here = walk.path.tiles[Int(walk.distance)]
        walk.start = now - walk.elapsed
        if walk.waitingSince == nil {
            walk.waitingSince = now
            walk.nextDetour = now + detourDelay(for: index)
        }
        characters[index].walking = walk
        moveAlong(index, distance: walk.distance)   // 這個節拍可能先走到了格子中心才停
        if now - (walk.waitingSince ?? now) >= Self.giveUpAfter {
            characters[index].walking = nil
            return here
        }
        if let next = walk.nextDetour, now >= next {
            if let detour = RoomPath.find(in: room, from: here, to: walk.path.goal, avoiding: takenByOthers(except: index)) {
                characters[index].walking = Walk(path: detour, pace: walk.pace, speed: walk.speed, start: now)
                moveAlong(index, distance: 0)
            } else {
                let retry = now + detourDelay(for: index)   // 先算好：改 characters 的同時不能再讀它
                characters[index].walking?.nextDetour = retry
            }
        }
        return nil
    }

    /// 等幾秒後試著繞路：第一隻等久一點，迎面撞上時第二隻先讓。
    private func detourDelay(for index: Int) -> Double {
        index == leadIndex ? Self.detourAfter.lead : Self.detourAfter.others
    }

    /// 一隻角色佔住的地板格子（在床上只有剛開始上床、正在跳下床時佔一格；每隻佔一格；ADR 0009：鯊魚比企鵝瘦，也放得進一格）：站的那一格，在兩格之間時是兩格；正在走、沒在等的話，再加上要走進去的下一格，
    /// 兩隻同時要走進同一格時才不會撞在一起。
    private static func taken(by character: Character) -> Set<Tile> {
        if let bed = character.bed { return bed.holdsFloor ? [bed.floor] : [] }
        // 拎著的不佔格子；放開後到落地佔住落地的那一格（ADR 0014）
        if character.behavior.intent.isHeld { return [] }
        if let landing = character.landing { return [landing.tile] }
        let p = character.position
        var tiles: Set<Tile> = [Tile(i: Int((p.i - 0.5).rounded(.down)), j: Int((p.j - 0.5).rounded(.down))),
                                Tile(i: Int((p.i - 0.5).rounded(.up)), j: Int((p.j - 0.5).rounded(.up)))]
        if let walk = character.walking, walk.waitingSince == nil {
            let next = Int(walk.distance.rounded(.down)) + 1
            if next < walk.path.tiles.count { tiles.insert(walk.path.tiles[next]) }
        }
        return tiles
    }

    /// 台上別隻佔住的格子。
    private func takenByOthers(except index: Int) -> Set<Tile> {
        characters.indices.reduce(into: Set<Tile>()) { tiles, i in
            if i != index { tiles.formUnion(Self.taken(by: characters[i])) }
        }
    }

    private func isTaken(_ tile: Tile, except index: Int) -> Bool {
        takenByOthers(except: index).contains(tile)
    }

    /// 從現在的位置走到 `goal` 的路，與這條路上已經走了幾格。
    /// - 站在格子上：從那一格找路，已經走了 0 格。
    /// - 停在兩格之間：往前走到 `to` 或回頭走到 `from`，挑總步數少的（一樣時往前），再從那一格找路；
    ///   路的第一步就是停的那一步，所以位置接得上、不會跳。
    /// - 到不了：停在原地；停在兩格之間時走到比較近的那一格。
    /// - 先找繞開 `others` 的路；找不到（例如別隻站在目的地）就走一般的路，走到牠前面再等。
    static func route(from position: TilePosition, midway: Midway?, to goal: Tile, avoiding others: Set<Tile>,
                      in room: RoomLayout) -> (path: RoomPath, walked: Double) {
        func find(from start: Tile) -> RoomPath? {
            RoomPath.find(in: room, from: start, to: goal, avoiding: others) ?? RoomPath.find(in: room, from: start, to: goal)
        }
        guard let m = midway else {
            let here = Tile(containing: position)
            return (find(from: here) ?? RoomPath(tiles: [here]), 0)
        }
        // 兩種走法：這一步從 back 走向 end，已經走了 walked
        let ways = [(back: m.from, end: m.to, walked: m.fraction), (back: m.to, end: m.from, walked: 1 - m.fraction)]
        let found = ways.compactMap { way in find(from: way.end).map { (way: way, rest: $0) } }
        func cost(_ option: (way: (back: Tile, end: Tile, walked: Double), rest: RoomPath)) -> Double {
            1 - option.way.walked + Double(option.rest.steps)
        }
        if let best = found.min(by: { cost($0) < cost($1) }) {
            return (RoomPath(tiles: [best.way.back] + best.rest.tiles), best.way.walked)
        }
        let nearer = ways[m.fraction >= 0.5 ? 0 : 1]
        return (RoomPath(tiles: [nearer.back, nearer.end]), nearer.walked)
    }

    /// 走到一半時停在哪兩格之間；剛好在格子中心時是 nil。
    private static func midway(of walk: Walk) -> Midway? {
        let tiles = walk.path.tiles
        guard tiles.count > 1 else { return nil }
        let distance = walk.distance
        let segment = min(Int(distance.rounded(.down)), tiles.count - 2)
        let fraction = distance - Double(segment)
        guard fraction > 0, fraction < 1 else { return nil }
        return Midway(from: tiles[segment], to: tiles[segment + 1], fraction: fraction)
    }

    /// 把正在走的角色放到路上走了 `distance` 格的地方，面向這一段的方向（剛好在轉角時面向下一段）。
    private mutating func moveAlong(_ index: Int, distance: Double) {
        guard let path = characters[index].walking?.path else { return }
        let tiles = path.tiles
        guard tiles.count > 1 else {
            characters[index].position = tiles[0].center
            return
        }
        let segment = min(Int(distance.rounded(.down)), tiles.count - 2)
        let fraction = distance - Double(segment)
        let a = tiles[segment].center, b = tiles[segment + 1].center
        characters[index].position = TilePosition(i: a.i + (b.i - a.i) * fraction, j: a.j + (b.j - a.j) * fraction)
        if let step = Step(from: tiles[segment], to: tiles[segment + 1]) { characters[index].facing = step.facing }
    }

    // MARK: - 小工具

    private func index(of id: CharacterID) -> Int? {
        characters.firstIndex { $0.id == id }
    }

    /// 第一隻在 `characters` 的位置：後台名單裡最前面、而且在台上的（第一隻不在台上時是下一隻）。
    private var leadIndex: Int? {
        cast.lazy.compactMap { member in self.characters.firstIndex { $0.id == member.id } }.first
    }

    /// 這一隻在哪一格：正在移動（或移動被點打斷）的話是要去的那一格，否則是站的那一格。
    private static func whereabouts(of character: Character) -> Tile {
        for intent in [character.behavior.intent, character.behavior.interruptedMove] {
            if case .move(let goal, _)? = intent { return goal }
        }
        return Tile(containing: character.position)
    }

    /// 快照裡的屬性（給介面的屬性條，作者 2026-11-27 要求）：這隻有資料的才列，門檻從牠自己的資料讀。
    /// 加新的屬性時加在這裡，介面不用改。
    private static func meters(of character: Character) -> [SimulationSnapshot.Meter] {
        var meters: [SimulationSnapshot.Meter] = []
        if let sleepiness = character.sleepiness, let config = character.wander?.config.sleepiness {
            let marks = [SimulationSnapshot.Meter.Mark(value: config.doze.above, label: "打瞌睡")]
                + (config.sleep.map { [.init(value: $0.above, label: "睡覺")] } ?? [])
            meters.append(.init(id: "sleepiness", label: "睏意", range: Sleepiness.range, value: sleepiness.value,
                                since: sleepiness.since, perSecond: sleepiness.perSecond, marks: marks))
        }
        if let patience = character.patience, let config = character.interactions?.patience {
            meters.append(.init(id: "patience", label: "耐心", range: 0...patience.max, value: patience.value,
                                since: patience.since, perSecond: patience.recoverPerSecond,
                                marks: [.init(value: config.below, label: "不耐煩")]))
        }
        return meters
    }

    /// 快照裡的「在做什麼」：正在播的動作優先；移動中等別隻讓路時算站著（站姿）。
    private static func activity(of character: Character) -> SimulationSnapshot.Activity {
        if let playing = character.playing {
            if let paused = character.bed?.pausedAt { return .paused(playing.intent, at: paused) }
            return .motion(playing.intent, since: playing.start)
        }
        if let walk = character.walking, walk.waitingSince == nil { return .moving(walk.pace, elapsed: walk.elapsed) }
        return .still
    }
}
