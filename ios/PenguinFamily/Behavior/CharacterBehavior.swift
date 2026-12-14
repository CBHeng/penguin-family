/// 一隻角色的行為狀態機：決定牠現在要做什麼，只輸出意圖，不碰畫面。
///
/// 每隻的狀態機由模擬（`Simulation`）持有：模擬依 `intent` 播放動作、站著或移動，播完、站滿交給 `.motionFinished`，
/// 走到交給 `.arrived`；動作要播多久、怎麼走過去由模擬決定，這裡不處理時間，所以可以單獨測試，換畫面技術也能沿用。
///
/// 目前的流程：
/// - 待機 →（主人點一下）→ 反應 →（播完）→ 待機。反應是動作的名稱（例如哈囉、歪頭、嚇一跳，A1 第 14 項）：
///   要播哪一個由模擬照這隻的 `InteractionConfig` 挑好，用 `.reactRequested` 送進來；只送 `.ownerTapped` 時是哈囉。
/// - 待機 →（要牠走去某一格）→ 移動 →（走到）→ 待機。
/// - 待機 →（要牠站著幾秒）→ 站著 →（站滿）→ 待機；站著時被點就反應。
/// - 移動中被點：當場停下反應，播完接著走原本那段路（作者 2026-11-19 決定；2026-11-25 起反應依權重）。
/// - 待機 →（睏了，要牠打瞌睡）→ 坐下 →（播完）→ 坐著打瞌睡 →（睏意降下來）→ 自己醒來站起來 →（播完）→ 待機；
///   坐下或打瞌睡時被點：驚醒揉眼睛 →（播完）→ 待機（作者 2026-11-20、11-23 決定）。打瞌睡是循環的動作，不會「播完」。
///   打瞌睡時被點沒醒（作者 2026-12-01，由模擬照機率決定）：嚇一跳（`.dozeStir`）→（播完）→ 接著打瞌睡。
/// - 待機 →（走到床邊，要牠上床）→ 上床躺下 →（播完）→ 睡覺 →（睡飽）→ 伸懶腰下床 →（播完）→ 待機；
///   睡覺時被點：揉眼睛下床 →（播完）→ 待機（ADR 0011）。走去床邊是一般的移動。睡覺也是循環的動作。
/// - 睡覺帶睡姿的動作名稱（ADR 0013）：上床後是仰睡（`sleep`），睡一陣子翻身換睡姿（模擬送 `.turnOver`）；
///   睡著時的一次性動作（揍到同伴、被揍到）播完接著睡指定的睡姿。播的時候被點、睡飽，和睡覺時一樣（睡飽等回到睡姿再算）。
/// - 拎起來（ADR 0014）：待機、站著、移動中、反應中 →（主人拎起來）→ 剛拎起來 →（播完）→ 被拎著（循環）→（放開）→
///   正常放下或甩出去 →（播完）→ 待機。移動、反應都直接打斷，放下後不接著走原本的路。被拎著、放下時點牠不理。
///   什麼時候拎得起來、放開時是放下還是甩出去，由模擬決定。
/// 要牠走去哪、站多久、什麼時候打瞌睡或睡覺由閒晃（`WanderRoutine`）決定，什麼時候醒來由模擬照睏意決定。
/// 反應、自己醒來、驚醒、上床、下床時再點不理（上下床作者 2026-11-24 決定）。連戳、離開一陣子後的開心哈囉、
/// 醒來後接著播的反應都由模擬記著，到時候再送 `.reactRequested`，這裡不記。
///
/// 狀態每隻共用、不分物種（作者 2026-11-19 決定；ADR 0009）：每個狀態看起來怎麼動是每隻自己的動作資料
/// （`CharacterMotions`），什麼時候做什麼是每隻自己的閒晃資料（`WanderConfig`），都放在各自的角色包，這裡不分是哪一隻。
nonisolated struct CharacterBehavior: Equatable, Sendable {
    /// 移動的快慢：平常慢、偶爾快（遊戲設計的「走路的樣子」）。不分物種（ADR 0009）：
    /// 慢、快各用哪個步態由每隻的動作資料決定，例如企鵝是慢走、小跑。
    enum Pace: String, CaseIterable, Equatable, Sendable {
        case slow
        case fast
    }

    /// 角色現在要做的事，模擬照著做。
    enum Intent: Equatable, Sendable {
        case idle
        /// 被點時的反應：播這個名稱的動作（例如 `hello`、`tiltLeft`、`startle`、`happyHello`、`annoyed`），播完回到原本的事。
        case react(String)
        /// 走到某一格（沿格線、繞過家具，路由模擬找）。
        case move(to: Tile, pace: Pace)
        /// 站在原地幾秒：發呆、東張西望的一眼、在窗邊看外面、走幾步停一下。
        /// `facing` 是要轉向哪裡，nil 維持原本的方向。
        case stand(facing: Facing?, seconds: Double)
        /// 原地坐下、閉上眼睛（播完接著打瞌睡）。
        case sitDown
        /// 坐著打瞌睡：循環的動作，直到被點（驚醒）或睏意降下來（自己醒來）。
        case doze
        /// 打瞌睡沒人點，自己慢慢醒來站起來。
        case standUp
        /// 坐下或打瞌睡時被點：轉向鏡頭，泡泡破掉、彈起來，揉眼睛。
        case wakeStartled
        /// 打瞌睡時的一次性動作（作者 2026-12-01：被點沒醒、嚇一跳 `dozeBumped`）：播完接著打瞌睡。
        case dozeStir(String)
        /// 從床邊跳上床、走到床位、坐下、躺平（播完接著睡仰睡）。
        case climbIn
        /// 躺在床上睡：播這個睡姿的動作（例如仰睡 `sleep`、大字 `sleepSpread`，ADR 0013）。循環的動作，直到翻身、被點或睡飽。
        case sleep(String)
        /// 睡著時的一次性動作（ADR 0013，例如揍到同伴 `kick`、被揍到 `bumped`）：播完接著睡 `then` 這個睡姿。
        case stir(String, then: String)
        /// 睡覺時被點：換成坐著揉眼睛，再下床。
        case wakeTapped
        /// 睡飽：換成坐著伸懶腰，再下床。
        case wakeRested
        /// 剛被拎起來（ADR 0014）：播完接著被拎著。
        case liftOff
        /// 被拎著：循環的動作，直到放開。
        case held
        /// 放開、正常放下：從放開的地方掉到落地的格子，縮了再彈回。
        case dropped
        /// 放開時甩出去：飛到落地的格子，屁股坐地，再站起來。
        case flung

        /// 這個意圖要播的動作（角色動作資料裡的名稱）；待機、移動、站著不播。
        /// 角色沒有這個動作時，模擬當作馬上播完。
        var motionName: String? {
            switch self {
            case .react(let name): name
            case .sitDown: "sitDown"
            case .doze: "doze"
            case .standUp: "standUp"
            case .wakeStartled: "wakeStartled"
            case .dozeStir(let name): name
            case .climbIn: "climbIn"
            case .sleep(let name): name
            case .stir(let name, _): name
            case .wakeTapped: "wakeTapped"
            case .wakeRested: "wakeRested"
            case .liftOff: "liftOff"
            case .held: "held"
            case .dropped: "dropped"
            case .flung: "flung"
            case .idle, .move, .stand: nil
            }
        }

        /// 哈囉：最基本的反應（只送 `.ownerTapped`、或角色沒有別的反應時）。
        static let hello = Intent.react("hello")
        /// 上床後的第一個睡姿：仰睡（上床的動作最後躺成仰睡；作者 2026-11-30 決定上床一律先仰睡）。
        static let firstSleep = Intent.sleep("sleep")

        /// 會播動作的意圖（反應只列哈囉），依動作名稱找意圖用（例如測試拿動作資料比對）。
        static let playing: [Intent] = [.hello, .sitDown, .doze, .standUp, .wakeStartled,
                                        .climbIn, .firstSleep, .wakeTapped, .wakeRested, .liftOff, .held, .dropped, .flung]

        /// 正在播反應。
        var isReaction: Bool {
            if case .react = self { return true }
            return false
        }

        /// 在床上（含上床、下床）。
        var isInBed: Bool {
            switch self {
            case .climbIn, .sleep, .stir, .wakeTapped, .wakeRested: true
            default: false
            }
        }

        /// 睡著了：睡姿的循環，或睡著時的一次性動作（揍到同伴、被揍到）。
        var isAsleep: Bool {
            switch self {
            case .sleep, .stir: true
            default: false
            }
        }

        /// 被主人拎著（剛拎起來、被拎著，ADR 0014）：不佔格子、跟著手指。
        var isHeld: Bool {
            switch self {
            case .liftOff, .held: true
            default: false
            }
        }

        /// 放開後正在放下或甩出去（ADR 0014）。
        var isLanding: Bool {
            switch self {
            case .dropped, .flung: true
            default: false
            }
        }

        /// 拎得起來的時候（ADR 0014）：待機、站著、移動中、反應中。
        var canBePickedUp: Bool {
            switch self {
            case .idle, .stand, .move, .react: true
            default: false
            }
        }

        /// 打瞌睡或睡姿的循環：睏意降到夠低時，等這個循環播完自己醒來。
        var rests: Bool {
            switch self {
            case .doze, .sleep: true
            default: false
            }
        }
    }

    /// 會改變行為的事。
    enum Input: Equatable, Sendable {
        /// 主人點了角色一下：閒著時哈囉，打瞌睡、睡覺時醒來。
        case ownerTapped
        /// 要牠播這個反應（模擬照 `InteractionConfig` 挑好的；閒著、站著、移動中才接受，其他時候不理）。
        case reactRequested(String)
        /// 模擬回報播完目前的動作，或站滿了。
        case motionFinished
        /// 要牠走去某一格（由閒晃決定）。
        case moveRequested(to: Tile, pace: Pace)
        /// 要牠站在原地幾秒（由閒晃決定）。
        case standRequested(facing: Facing?, seconds: Double)
        /// 模擬回報走到了（到不了時停在原地，也算走完）。
        case arrived
        /// 睏了，要牠打瞌睡（由閒晃照睏意決定）。
        case dozeRequested
        /// 打瞌睡夠了（模擬照睏意決定），自己醒來。
        case dozeEnded
        /// 站在床邊，要牠上床睡（由閒晃照睏意決定，模擬先選好床位）。
        case sleepRequested
        /// 睡飽了（模擬照睏意決定）。
        case sleepEnded
        /// 睡一陣子了，翻身換成這個睡姿（模擬照這隻的資料挑好，ADR 0013）。
        case turnOver(String)
        /// 睡著時播一次性的動作，播完接著睡 `then`（揍到同伴、被揍到，模擬決定，ADR 0013）。
        case stirRequested(String, then: String)
        /// 主人把牠拎起來（ADR 0014，模擬先確認拎得起來）。
        case pickedUp
        /// 主人放開：`flung` 是甩出去（晃得夠大，模擬決定），不然是正常放下。
        case released(flung: Bool)
    }

    private(set) var intent: Intent = .idle
    /// 被點打斷的那段路，反應播完後接著走；沒有被打斷時是 nil。
    private(set) var interruptedMove: Intent?

    /// 處理一個輸入；意圖有改變時回傳 true，被忽略時回傳 false。
    /// 同樣的意圖連續要兩次（例如往同一個方向站兩次一樣久，中間經過待機）也是兩次改變，模擬兩次都重新開始。
    @discardableResult
    mutating func handle(_ input: Input) -> Bool {
        guard let next = transition(input) else { return false }
        // 移動被點打斷：記下這段路；反應播完、接回去之後就清掉
        if case .move = intent, next.isReaction {
            interruptedMove = intent
        } else if intent.isReaction || next.isHeld {
            // 被拎起來：放下後不接著走原本的路（ADR 0014）
            interruptedMove = nil
        }
        intent = next
        return true
    }

    /// 這個輸入會讓意圖變成什麼；不理時是 nil。
    private func transition(_ input: Input) -> Intent? {
        // 拎起來（ADR 0014）另外處理：拎著、放下時其他事都不理（點牠也不理）
        switch input {
        case .pickedUp: return intent.canBePickedUp ? .liftOff : nil
        case .released(let flung): return intent.isHeld ? (flung ? .flung : .dropped) : nil
        default: break
        }
        if intent.isHeld || intent.isLanding {
            if input == .motionFinished { return intent == .liftOff ? .held : intent.isLanding ? .idle : nil }
            return nil
        }
        switch (intent, input) {
        case (.idle, .ownerTapped), (.stand, .ownerTapped), (.move, .ownerTapped):
            // 站著（發呆、東張西望）也算閒著，被點就打招呼；移動中被點當場停下打招呼
            return .hello
        case (.idle, .reactRequested(let name)), (.stand, .reactRequested(let name)), (.move, .reactRequested(let name)):
            // 移動中也一樣當場停下來反應
            return .react(name)
        case (.react, .motionFinished):
            // 移動被打斷的話，播完接著走
            return interruptedMove ?? .idle
        case (.stand, .motionFinished):
            return .idle
        case (.idle, .moveRequested(let tile, let pace)):
            return .move(to: tile, pace: pace)
        case (.idle, .standRequested(let facing, let seconds)):
            return .stand(facing: facing, seconds: seconds)
        case (.move, .arrived):
            return .idle
        case (.idle, .dozeRequested):
            return .sitDown
        case (.sitDown, .motionFinished):
            return .doze
        case (.sitDown, .ownerTapped), (.doze, .ownerTapped), (.dozeStir, .ownerTapped):
            // 打瞌睡時被點就直接中斷（作者 2026-11-20 決定）
            return .wakeStartled
        case (.sitDown, .dozeEnded), (.doze, .dozeEnded):
            return .standUp
        case (.doze, .stirRequested(let name, _)):
            // 打瞌睡時被點沒醒：播完接著打瞌睡（`then` 不用）
            return .dozeStir(name)
        case (.dozeStir, .motionFinished):
            return .doze
        case (.standUp, .motionFinished), (.wakeStartled, .motionFinished):
            return .idle
        case (.idle, .sleepRequested):
            return .climbIn
        case (.climbIn, .motionFinished):
            return .firstSleep
        case (.sleep, .ownerTapped), (.stir, .ownerTapped):
            // 只醒被點的這隻（作者 2026-11-20 決定）；揍人、被揍到時被點也一樣（作者 2026-12-01 決定）
            return .wakeTapped
        case (.sleep, .sleepEnded):
            return .wakeRested
        case (.sleep, .turnOver(let name)):
            return .sleep(name)
        case (.sleep, .stirRequested(let name, let then)):
            return .stir(name, then: then)
        case (.stir(_, let then), .motionFinished):
            return .sleep(then)
        case (.wakeTapped, .motionFinished), (.wakeRested, .motionFinished):
            return .idle
        case (.react, .ownerTapped), (.standUp, .ownerTapped), (.wakeStartled, .ownerTapped),
             (.climbIn, .ownerTapped), (.wakeTapped, .ownerTapped), (.wakeRested, .ownerTapped):
            // 播放中再點不重來，播完才能再反應（連戳由模擬記著）
            return nil
        case (_, .moveRequested), (_, .standRequested), (_, .dozeRequested), (_, .dozeEnded), (_, .sleepRequested), (_, .sleepEnded),
             (_, .reactRequested), (_, .turnOver), (_, .stirRequested), (_, .pickedUp), (_, .released),
             (.liftOff, _), (.held, _), (.dropped, _), (.flung, _):
            // 拎起來的輸入與拎著、放下時的事在上面處理過了
            // 正在做別的事，做完才接下一件
            return nil
        case (_, .motionFinished), (_, .arrived):
            // 打瞌睡、睡覺是循環的動作，不會播完；角色沒有打瞌睡的動作時，坐下後就這樣站著等醒來
            return nil
        }
    }
}
