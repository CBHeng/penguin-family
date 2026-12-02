import Foundation
import os

/// 閒晃的資料：每種活動的權重、冷卻時間、待多久（遊戲設計：行為、權重與冷卻時間寫成資料，調整時不用改程式）。
///
/// 每隻各一份（作者 2026-11-19 決定兩隻各自獨立）：角色包的 `wander.json`，由私有素材 repo 匯出。
/// 公開 repo 的 `Resources/wander.json` 是預設，給沒有角色包、或角色包沒帶這個檔的那隻。數字在實機上調。
/// 秒數、格數都寫成範圍 `[最少, 最多]`，每次在範圍裡隨機挑。
///
/// - `version`：格式版本，目前是 5。第 1 版的 `pace` 寫成 `walk`、`trot`（企鵝的慢走、小跑），也讀得懂；第 2 版沒有 `sleepiness`；
///   第 3 版沒有 `sleepiness.sleep`。
/// - `pace`：移動時慢（`slow`）、快（`fast`）的權重，不分物種（ADR 0009）。平常慢，偶爾快。
/// - `breaks`（可以不寫）：路長的時候，每走 `everyTiles` 格停一下，停 `seconds` 秒（「走幾步就停一下」）。
/// - `glanceFacings`：東張西望時會看哪些方向（`front`、`frontLeft`、`backLeft`、`frontRight`、`backRight`）。
/// - `activities`：每種活動。共同的欄位是 `id`（不能重複，冷卻用它記）、`kind`、`weight`（權重，0 是不做）、
///   `cooldown`（秒：開始做之後多久內不再挑它）、`seconds`；各種活動另外的欄位：
///   - `visit`：走到 `target`（`bed`、`sofa`、`window`、`storageBox`）旁邊，面向它待 `seconds` 秒。
///   - `stroll`：隨便走走，走到 `tiles` 步遠的地方，停 `seconds` 秒。
///   - `zoneOut`：發呆，原地站 `seconds` 秒。`facing` 不寫就維持原本的方向（作者 2026-11-19 決定）。
///   - `lookAround`：東張西望，連續看 `glances` 個方向，每個看 `seconds` 秒。
///   - `stayClose`：走去黏著另一隻：走到牠旁邊緊鄰的一格，面向牠待 `seconds` 秒（作者 2026-11-19 決定）。
///     牠正在走的話，走去牠要去的那一格旁邊。台上只有自己時不挑。
/// - `sleepiness`（第 3 版，可以不寫；不寫就不會打瞌睡）：睏意（0～100，作者 2026-11-20 決定，見 `Sleepiness`）。
///   - `start`：打開 App 時的睏意，在範圍裡隨機挑。
///   - `risePerMinute`：醒著時每分鐘增加多少：站著（`still`，含播動作）、慢走（`slow`）、快走（`fast`）。
///   - `doze`：打瞌睡。睏意至少 `above` 時，閒晃挑下一件事時有 `chance`（0～1）的機率去打瞌睡；
///     `chanceRise`（可以不寫）：睏意比 `above` 每多 `every`，機率再加 `add`，最多到 1（作者 2026-11-23 要求，越睏越容易打瞌睡）；
///     打瞌睡的循環裡每分鐘固定下降 `fallPerMinute`（直線下降；坐下、自己醒來、驚醒的那幾秒照 `still` 增加），
///     降到 `wakeBelow` 就自己醒來。要等打瞌睡的動作播完那一個循環才起來，所以醒來時會比 `wakeBelow` 再低一點
///     （最多低一個循環降的量）；
///     醒來（自己醒或被點醒）後 `cooldown` 秒內不再打瞌睡。
///   - `sleep`（第 4 版，可以不寫；不寫就不會去床上睡，ADR 0011）：去床上睡。欄位和 `doze` 相同；先看要不要睡覺，
///     沒有才看要不要打瞌睡。沒有空的床位時不去。第 5 版（ADR 0013）另外可以寫，都可以不寫：
///     - `poses`：睡著後會換的睡姿，每個是 `{ "motion": 睡姿的動作, "bumped": 這個睡姿被揍到的動作, "nudged": 被點沒醒的動作, "weight": 權重 }`。
///       `nudged`（作者 2026-12-01：被點時身體不跳不抖）可以不寫，不寫時被點沒醒也播 `bumped`。
///       上床後一律先仰睡（`sleep`）；不寫就只有仰睡、不換。角色沒有那個動作的不挑。
///     - `switchSeconds`：睡一個睡姿多久後翻身（範圍裡隨機挑），時間到了等這個循環播完才換（作者 2026-12-01 決定）。有 `poses` 時一定要寫。
///     - `kick`：翻身時改成揍到同伴：`{ "motion": 揍人的動作, "then": 揍完睡的睡姿, "chance": 機率 }`。
///       只有床位標了揍得到誰（`FurnitureSlot.reaches`）的那隻會揍，同伴要在睡（作者 2026-11-30 決定）。
nonisolated struct WanderConfig: Decodable, Equatable, Sendable {
    static let supportedVersion = 5

    enum Kind: String, Decodable, Sendable {
        case visit, stroll, zoneOut, lookAround, stayClose
    }

    struct Activity: Decodable, Equatable, Sendable {
        var id: String
        var kind: Kind
        var weight: Double
        var cooldown: Double
        var seconds: ClosedRange<Double>
        /// `visit` 走去哪。
        var target: FurnitureKind? = nil
        /// `stroll` 走幾步遠。
        var tiles: ClosedRange<Int>? = nil
        /// `lookAround` 看幾個方向。
        var glances: ClosedRange<Int>? = nil
        /// `zoneOut` 轉向哪裡；nil 維持原本的方向。
        var facing: Facing? = nil
    }

    struct PaceWeights: Equatable, Sendable {
        var slow: Double
        var fast: Double
    }

    struct Breaks: Decodable, Equatable, Sendable {
        var everyTiles: ClosedRange<Int>
        var seconds: ClosedRange<Double>
    }

    /// 睏意的數字（第 3 版；第 4 版加上睡覺）。
    struct SleepinessConfig: Decodable, Equatable, Sendable {
        struct Rise: Decodable, Equatable, Sendable {
            var still: Double
            var slow: Double
            var fast: Double
        }

        /// 打瞌睡或睡覺的數字。
        struct Rest: Decodable, Equatable, Sendable {
            /// 一個睡姿：睡覺循環的動作、被揍到時播的動作、挑中的權重。
            struct Pose: Decodable, Equatable, Sendable {
                var motion: String
                var bumped: String? = nil
                var weight: Double
                /// 被點沒醒時播的動作（身體不跳不抖）；nil 時播 `bumped`。
                var nudged: String? = nil
            }

            /// 揍到同伴：揍人的動作、揍完睡哪個睡姿、翻身時改成揍人的機率。
            struct Kick: Decodable, Equatable, Sendable {
                var motion: String
                var then: String
                var chance: Double
            }

            /// 睏意每多 `every`，機率再加 `add`。
            struct ChanceRise: Decodable, Equatable, Sendable {
                var every: Double
                var add: Double
            }

            var above: Double
            var chance: Double
            var fallPerMinute: Double
            var wakeBelow: Double
            var cooldown: Double
            var chanceRise: ChanceRise? = nil
            /// 睡著後會換的睡姿（只有 `sleep` 有，第 5 版，ADR 0013）；nil 只有仰睡、不換。
            var poses: [Pose]? = nil
            /// 睡一個睡姿多久後翻身（秒）。
            var switchSeconds: ClosedRange<Double>? = nil
            /// 翻身時改成揍到同伴；nil 不揍。
            var kick: Kick? = nil

            /// 睏意 `sleepiness` 時去打瞌睡（睡覺）的機率：不到 `above` 是 0；到了是 `chance`，之後每多滿 `every` 再加 `add`，最多 1。
            func chance(at sleepiness: Double) -> Double {
                guard sleepiness >= above else { return 0 }
                guard let rise = chanceRise else { return chance }
                return min(1, chance + ((sleepiness - above) / rise.every).rounded(.down) * rise.add)
            }
        }

        var start: ClosedRange<Double>
        var risePerMinute: Rise
        var doze: Rest
        var sleep: Rest? = nil
    }

    var version: Int
    var pace: PaceWeights
    var breaks: Breaks? = nil
    var glanceFacings: [Facing] = []
    var activities: [Activity]
    var sleepiness: SleepinessConfig? = nil

    static func decode(_ data: Data) throws -> WanderConfig {
        let config = try JSONDecoder().decode(WanderConfig.self, from: data)
        try config.validate()
        return config
    }

    /// 檢查數字合不合理；不合理時丟出 `WanderConfigError`，說明是哪個欄位。
    func validate() throws {
        guard (1...Self.supportedVersion).contains(version) else { throw WanderConfigError.unsupportedVersion(version) }
        guard pace.slow >= 0, pace.fast >= 0, pace.slow + pace.fast > 0 else { throw WanderConfigError.invalid("pace") }
        if let sleepiness {
            let range = Sleepiness.range, rise = sleepiness.risePerMinute
            guard range.contains(sleepiness.start.lowerBound), range.contains(sleepiness.start.upperBound) else {
                throw WanderConfigError.invalid("sleepiness.start")
            }
            guard [rise.still, rise.slow, rise.fast].allSatisfy({ $0 >= 0 && $0.isFinite }) else {
                throw WanderConfigError.invalid("sleepiness.risePerMinute")
            }
            for (name, rest) in [("doze", sleepiness.doze)] + (sleepiness.sleep.map { [("sleep", $0)] } ?? []) {
                guard range.contains(rest.above), range.contains(rest.wakeBelow), rest.wakeBelow < rest.above else {
                    throw WanderConfigError.invalid("sleepiness.\(name).above")
                }
                guard (0...1).contains(rest.chance) else { throw WanderConfigError.invalid("sleepiness.\(name).chance") }
                if let rise = rest.chanceRise {
                    guard rise.every > 0, rise.every.isFinite, (0...1).contains(rise.add) else {
                        throw WanderConfigError.invalid("sleepiness.\(name).chanceRise")
                    }
                }
                guard rest.fallPerMinute > 0, rest.fallPerMinute.isFinite else {
                    throw WanderConfigError.invalid("sleepiness.\(name).fallPerMinute")
                }
                guard rest.cooldown >= 0 else { throw WanderConfigError.invalid("sleepiness.\(name).cooldown") }
                // 換睡姿（ADR 0013）只給睡覺
                guard name == "sleep" || (rest.poses == nil && rest.switchSeconds == nil && rest.kick == nil) else {
                    throw WanderConfigError.invalid("sleepiness.\(name).poses")
                }
                if let poses = rest.poses {
                    guard !poses.isEmpty, poses.allSatisfy({ $0.weight >= 0 && $0.weight.isFinite }),
                          Set(poses.map(\.motion)).count == poses.count else {
                        throw WanderConfigError.invalid("sleepiness.\(name).poses")
                    }
                    guard let seconds = rest.switchSeconds, seconds.lowerBound > 0, seconds.upperBound.isFinite else {
                        throw WanderConfigError.invalid("sleepiness.\(name).switchSeconds")
                    }
                }
                if let kick = rest.kick, !(0...1).contains(kick.chance) {
                    throw WanderConfigError.invalid("sleepiness.\(name).kick")
                }
            }
        }
        if let breaks {
            guard breaks.everyTiles.lowerBound >= 1, breaks.seconds.lowerBound >= 0 else {
                throw WanderConfigError.invalid("breaks")
            }
        }
        guard activities.contains(where: { $0.weight > 0 }) else { throw WanderConfigError.invalid("activities") }
        var ids: Set<String> = []
        for activity in activities {
            let name = activity.id
            guard ids.insert(name).inserted else { throw WanderConfigError.invalid("\(name).id") }
            guard activity.weight >= 0 else { throw WanderConfigError.invalid("\(name).weight") }
            guard activity.cooldown >= 0 else { throw WanderConfigError.invalid("\(name).cooldown") }
            guard activity.seconds.lowerBound >= 0 else { throw WanderConfigError.invalid("\(name).seconds") }
            switch activity.kind {
            case .visit:
                guard activity.target != nil else { throw WanderConfigError.invalid("\(name).target") }
            case .stroll:
                guard let tiles = activity.tiles, tiles.lowerBound >= 1 else { throw WanderConfigError.invalid("\(name).tiles") }
            case .zoneOut, .stayClose:
                break
            case .lookAround:
                guard let glances = activity.glances, glances.lowerBound >= 1 else {
                    throw WanderConfigError.invalid("\(name).glances")
                }
                // 連續兩眼要看不同方向，所以至少要兩個
                guard Set(glanceFacings).count >= 2 else { throw WanderConfigError.invalid("glanceFacings") }
            }
        }
    }

    private static let log = Logger(subsystem: "PenguinFamily", category: "Wander")

    /// App 裡的預設 `wander.json`。讀不到或內容不合理時是 nil（沒帶自己閒晃資料的角色只站著）；`WanderTests` 守著這個檔案。
    static func bundled(_ bundle: Bundle = .main) -> WanderConfig? {
        do {
            guard let url = bundle.url(forResource: "wander", withExtension: "json") else {
                log.error("找不到 wander.json")
                return nil
            }
            return try decode(Data(contentsOf: url))
        } catch {
            log.error("wander.json 讀取失敗：\(String(describing: error))")
            return nil
        }
    }
}

nonisolated extension WanderConfig {
    private enum CodingKeys: String, CodingKey {
        case version, pace, breaks, glanceFacings, activities, sleepiness
    }

    private enum PaceKeys: String, CodingKey {
        case slow, fast
        /// 第 1 版的名稱（企鵝的慢走、小跑）。
        case walk, trot
    }

    /// 自動產生的解碼只讓 Optional 的欄位可以不寫；`glanceFacings` 沒有東張西望時可以不寫，所以自己解。
    /// `pace` 照版本讀：第 1 版是 `walk`、`trot`，第 2 版是 `slow`、`fast`。
    /// 寫在 extension 裡，保留逐欄位的建構式（測試用）。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .version)
        let p = try c.nestedContainer(keyedBy: PaceKeys.self, forKey: .pace)
        let pace = version == 1
            ? PaceWeights(slow: try p.decode(Double.self, forKey: .walk), fast: try p.decode(Double.self, forKey: .trot))
            : PaceWeights(slow: try p.decode(Double.self, forKey: .slow), fast: try p.decode(Double.self, forKey: .fast))
        self.init(version: version,
                  pace: pace,
                  breaks: try c.decodeIfPresent(Breaks.self, forKey: .breaks),
                  glanceFacings: try c.decodeIfPresent([Facing].self, forKey: .glanceFacings) ?? [],
                  activities: try c.decode([Activity].self, forKey: .activities),
                  sleepiness: try c.decodeIfPresent(SleepinessConfig.self, forKey: .sleepiness))
    }
}

nonisolated enum WanderConfigError: Error, Equatable {
    case unsupportedVersion(Int)
    /// 哪個欄位不合理，例如 `window.target`。
    case invalid(String)
}
