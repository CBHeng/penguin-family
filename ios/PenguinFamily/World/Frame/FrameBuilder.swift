import CoreGraphics
import Foundation

/// 畫面準備（ADR 0008）：每次螢幕更新，拿模擬最近兩份快照內插出這一格的樣子，交出繪製清單給 render；點擊判斷也在這裡。
///
/// - **內插**：畫的時間點比模擬晚一個節拍，落在兩份快照之間；位置與移動的步態依比例算，動作照「畫的時間 − 開始的時間」播片段。
/// - **呈現狀態只在這裡**：鏡頭、縮放、進行中的手勢、閒置計時。丟掉也能從快照重新算出來，不影響模擬。
/// - **不改世界狀態、不做遊戲判斷**：點到哪一隻只回報身分，送進模擬的是外面（`RoomScene`）。
/// - **前後順序**：家具依「最靠近主人的角」排；角色依腳底高度插進去，再照和家具的格子關係修正（2026-11-18）：
///   長家具（例如佔三格的沙發）最近的角很低，只比腳底高度的話，站在它旁邊前方的角色會被畫到後面。
///   在家具上的角色（ADR 0011，例如躺在床上、正在上下床）一定畫在那件家具前面；角色之間照站的那一點的前後，不看離地多高。
/// - **不分物種**（ADR 0009）：照每隻的動作資料找片段、播到這一刻，不知道是哪種動物、哪個動作。造型沒有某個方向時
///   （例如灰色剪影沒有斜向）面向鏡頭。缺角色包的替身在交給這裡之前就換好了（`StandIn`）。
/// - **鏡頭**：一開始對準第一隻的身體中央；閒置後慢慢回到第一隻身邊（作者 2026-11-19 決定），第一隻不在台上時看下一隻。
/// - **拎起來**（ADR 0014）：手指一按下就開始，移動 10pt 算拖曳、按住不動約半秒算按住（不算點一下）；從角色身上開始的，
///   照快照的「拎不拎得起來」決定拎還是捲動。拎著時牠整隻掛在指尖上方
///   （不被手指蓋住），把手指換算成牠正下方的地板上的點，交給外面送進模擬（位置經過模擬，作者 2026-12-02 決定）；
///   手指或牠靠近畫面邊緣時鏡頭往那邊捲，手指沒動也照樣送。
///   快照的整隻轉動以被拎著的動作的捏的地方為中心套在所有部件外面；拎著、在空中的畫在最前面；落點畫成地板上的共用特效。
///
/// 在主執行緒用。手勢改了呈現狀態時呼叫 `onChange` 叫醒遊戲迴圈。時間由外面給（模擬的時間與真實時間），可以單獨測試。
final class FrameBuilder {
    /// 沒碰多久後鏡頭開始回到第一隻身邊（秒）。實機上調。
    static let idleSecondsBeforeReturn: Double = 5
    /// 回去時，以每秒 60 格計，每格走剩下距離的多少；更新率不同時換算成相同的速度。實機上調。
    static let returnStepPer60Hz: Double = 0.08
    /// 拎著時，手指（上邊看捏的地方）離畫面邊緣幾 pt 以內鏡頭往那邊捲；最快每秒捲幾 pt（越靠邊越快，ADR 0014）。實機上調。
    static let edgeScroll = (margin: 48.0, pointsPerSecond: 240.0)
    /// 拎著時整隻掛在指尖上方、不被手指蓋住（作者 2026-12-03 決定）：腳底比手指再高幾 pt（留給指尖）。實機上調。
    static let fingertipClearance = 25.0
    /// 送了「拎起來」幾秒後快照還不是拎著，就當作模擬沒接受（例如那一刻牠剛好開始坐下），這次拖曳改成捲動。
    static let pickUpTimeout = 0.25
    /// 按下後，手指移動幾 pt 算拖曳、按住不動幾秒算按住（作者 2026-12-14 決定按住也拎起來，ADR 0014）。實機上調。
    static let press = (moveDistance: 10.0, seconds: 0.5)
    /// 落點的共用特效與透明度（ADR 0014）。
    static let landingMarks = [(name: "landingTile", alpha: 0.25), (name: "landingShadow", alpha: 0.28)]

    /// 後台名單的一隻：身分、造型與動作。名單的順序就是一家的順序，最前面的是第一隻。
    struct CastMember {
        let id: CharacterID
        /// 向量造型（ADR 0007）；缺角色包的已經換成替身或灰色剪影（`StandIn`）。
        var vector: VectorRig = .placeholder
        /// 這隻的動作資料：一次性動作與步態的片段。
        var motions: CharacterMotions = .placeholder
    }

    /// 要畫的一樣東西：蓋住箱庭上的哪個範圍（單位，可以有小數）。
    /// 角色是角色畫布放在這裡、照 `pose` 轉動部件；多邊形本身就帶位置，範圍只是外接矩形。
    struct Sprite: Equatable {
        let key: DrawKey
        let x: Double
        let y: Double
        let width: Double
        let height: Double
        /// 角色這一格的方向與每個部件的樣子；其他是 nil。
        var pose: CharacterPose? = nil
        /// 整隻轉幾度與中心（角色畫布座標，ADR 0014）；不轉是 nil。
        var turn: (degrees: Double, pivot: VectorRig.Point)? = nil

        static func == (a: Sprite, b: Sprite) -> Bool {
            a.key == b.key && a.x == b.x && a.y == b.y && a.width == b.width && a.height == b.height && a.pose == b.pose
                && a.turn?.degrees == b.turn?.degrees && a.turn?.pivot == b.turn?.pivot
        }
    }

    /// 箱庭怎麼對到畫面：畫面左上角對著箱庭的哪一點（單位），每個單位幾 pt。
    struct ViewTransform: Equatable {
        let topLeftX: Double
        let topLeftY: Double
        let pointsPerUnit: Double
    }

    /// 這一格準備好的東西。
    struct Frame {
        /// 由遠到近要畫的東西。
        let sprites: [Sprite]
        /// 交給 render 的繪製清單；還沒量到畫面大小前是 nil。
        let drawList: DrawList?
        /// 鏡頭還在動或手勢進行中：下一格要繼續。
        let keepRunning: Bool
        /// 停下來之後，鏡頭該回去的時間（真實時間）；不用回去是 nil。
        let wakeAt: Double?
    }

    /// 這一格的一隻角色：第幾個上台、站在哪、長什麼樣子。
    private struct Placed {
        let id: CharacterID
        let order: Int
        let position: TilePosition
        /// 放在箱庭的哪一點（已經算進離地高度）。
        let feet: ScenePoint
        /// 站的那一點在地板上的高度（畫面的 y），排前後用。
        let depth: Double
        /// 在第幾件家具上；在地板上是 nil。
        let support: Int?
        let pose: CharacterPose
        /// 整隻轉幾度（ADR 0014）。
        let rotation: Double
        /// 被拎著、或放開後還在空中：畫在所有東西前面，不算觸控範圍。
        let aloft: Bool
    }

    let room: RoomLayout
    /// 呈現狀態變了（拖曳、捏合、畫面大小）時呼叫，叫醒遊戲迴圈。
    var onChange: () -> Void = {}

    private let iso: IsoProjection
    private let furnitureSprites: [(sprite: Sprite, depth: Int)]
    private let roomPolygons: [DrawKey: [ColoredPolygon]]
    /// 後台名單，依給的順序。
    private let cast: [CastMember]
    /// 後台名單每一隻的造型與動作。
    private let castRigs: [CharacterID: VectorRig]
    private let castMotions: [CharacterID: CharacterMotions]
    /// 共用特效的形狀（ADR 0010）：這裡只用轉軸，貼圖由 render 載入時畫。
    private let effects: EffectLibrary
    /// 畫面大小（pt）與 1pt 幾個實體像素。還沒量到畫面大小前是 0。
    private(set) var viewport = CGSize.zero
    private(set) var displayScale = 1.0
    /// 每個單位畫成幾 pt。
    private(set) var zoom = RoomZoom.maxPointsPerUnit
    private(set) var camera: RoomCamera?

    /// 鏡頭要對著的點：第一隻的身體中央；還沒準備過畫面時是箱庭中央。
    private var focus: (x: Double, y: Double)
    /// 準備過至少一格。
    private var hasBuilt = false
    /// 鏡頭在第一格之前就建好了（先量到畫面大小）：第一格時再對準第一隻。
    private var needsFocus = false
    /// 這次觸控上一次的手指移動量；手指沒按著時是 nil。
    private var lastDrag: CGSize?
    /// 這次觸控按下的時間與位置（真實時間），還沒決定是拖曳還是按住；決定後、手指沒按著時是 nil。
    private var pending: (since: Double, at: CGPoint)?
    /// 這次觸控按住不動到了 `press.seconds`：放開時不算點一下。下一次按下時清掉。
    private(set) var longPressed = false
    private var pinchStart: (zoom: Double, center: (x: Double, y: Double))?
    private var lastTouch = -Double.infinity
    private var lastBuild: Double?
    /// 上一格畫的角色，前面（離主人近）的在前；點擊判斷用（拎著、在空中的不算）。
    private var lastCharacters: [Sprite] = []
    /// 最新的快照：拖曳開始時看拎不拎得起來（ADR 0014）。
    private var latest: SimulationSnapshot?
    /// 正在拎著的角色、拎起來時轉成的方向、送「拎起來」的時間（真實時間）；沒在拎是 nil。
    private(set) var holding: CharacterID?
    private var holdingFacing: Facing = .frontLeft
    private var holdStarted = 0.0
    /// 這次拖曳手指在畫面上的位置；沒在拖曳是 nil。
    private var finger: CGPoint?
    /// 拎起來、拎著時手指換算成的地板上的點、放開（ADR 0014）：由外面送進模擬。
    var onPickUp: (CharacterID) -> Void = { _ in }
    var onHoldAt: (CharacterID, TilePosition) -> Void = { _, _ in }
    var onRelease: (CharacterID) -> Void = { _ in }

    init(room: RoomLayout, cast: [CastMember], effects: EffectLibrary = .empty) {
        self.room = room
        self.cast = cast
        self.effects = effects
        castRigs = Dictionary(uniqueKeysWithValues: cast.map { ($0.id, $0.vector) })
        castMotions = Dictionary(uniqueKeysWithValues: cast.map { ($0.id, $0.motions) })
        let iso = IsoProjection(room: room)
        self.iso = iso
        focus = (Double(iso.canvasWidth) / 2, Double(iso.canvasHeight) / 2)
        var polygons: [DrawKey: [ColoredPolygon]] = [.background: RoomRenderer.background(room)]
        var sprites: [(Sprite, Int)] = []
        for (i, item) in room.furniture.enumerated() {
            let shape = RoomRenderer.furniture(item, in: room)
            let b = RoomRenderer.bounds(shape)
            polygons[.furniture(i)] = shape
            sprites.append((Sprite(key: .furniture(i), x: b.minX, y: b.minY, width: b.maxX - b.minX, height: b.maxY - b.minY),
                            RoomRenderer.depth(of: item, in: room)))
        }
        roomPolygons = polygons
        furnitureSprites = sprites
    }

    // MARK: - render 載入時要的東西

    /// 箱庭的多邊形：背景與每件家具。render 載入時一次切成三角形送進 GPU。
    func polygons() -> [DrawKey: [ColoredPolygon]] { roomPolygons }

    /// 後台名單每一隻的造型（沒有角色包的是替身），包含還沒上台的；render 載入時一次把部件畫成貼圖。
    func rigs() -> [CharacterID: VectorRig] { castRigs }

    /// 共用特效的形狀（ADR 0010）；render 載入時一次畫成貼圖。
    func effectLibrary() -> EffectLibrary { effects }

    // MARK: - 每一格

    /// 準備這一格：`previous`、`current` 是模擬最近兩份快照，`time` 是要畫的模擬時間（比最新的晚一個節拍），
    /// `now` 是真實時間（鏡頭閒置用）。閒置後把鏡頭移回第一隻身邊。
    func build(previous: SimulationSnapshot?, current: SimulationSnapshot, at time: Double, now: Double) -> Frame {
        let elapsed = lastBuild.map { min(max(now - $0, 0), 0.1) } ?? (1.0 / 60)
        lastBuild = now
        latest = current
        if let press = pending, now - press.since >= Self.press.seconds {
            longPressed = true
            pending = nil
            startHolding(at: press.at, now: now)
            sendFinger()
        }
        followHeld(current, now: now, elapsed: elapsed)
        let placed = place(previous: previous, current: current, at: time)
        focus = focus(of: placed)
        hasBuilt = true
        if needsFocus {
            needsFocus = false
            camera = makeCamera(center: focus)
        }

        var returning = false
        var wakeAt: Double?
        if var cam = camera {
            let idle = now - lastTouch >= Self.idleSecondsBeforeReturn
            if idle, lastDrag == nil, pinchStart == nil {
                // 每格走剩下距離的一部分；很近時直接到位（最後一小段也要補上）
                let fraction = 1 - pow(1 - Self.returnStepPer60Hz, elapsed * 60)
                returning = !cam.approach(x: focus.x, y: focus.y, fraction: fraction)
                camera = cam
            } else if !idle {
                var probe = cam
                if !probe.approach(x: focus.x, y: focus.y, fraction: 0) || probe != cam {
                    wakeAt = lastTouch + Self.idleSecondsBeforeReturn
                }
            }
        }

        let sprites = order(placed)
        let aloft = Set(placed.filter(\.aloft).map(\.id))
        lastCharacters = Array(sprites.filter { sprite in
            if case .character(let id) = sprite.key { return !aloft.contains(id) }
            return false
        }.reversed())
        let keepRunning = returning || lastDrag != nil || pinchStart != nil
        if !keepRunning { lastBuild = nil }   // 停下來再醒來時，不把停下來的時間算成一大步
        let wanted = wantedLooks(current)
        let marks = current.characters.compactMap(\.landing).map { iso.feet(at: $0.center) }
        return Frame(sprites: sprites, drawList: viewTransform.map { drawList(sprites, $0, wanted: wanted, marks: marks) },
                     keepRunning: keepRunning, wakeAt: keepRunning ? nil : wakeAt)
    }

    /// 拎著時每一格（ADR 0014）：送「拎起來」一陣子後快照還不是拎著，就當作模擬沒接受、改成捲動；
    /// 靠近畫面邊緣時鏡頭往那邊捲，捲了就把手指重新換算成地板上的點送出去。牠掛在手指上方，所以上邊看捏的地方，
    /// 不然往上拖時牠先出畫面；其他三邊看手指。
    private func followHeld(_ current: SimulationSnapshot, now: Double, elapsed: Double) {
        guard let id = holding else { return }
        let held: Bool
        if case .motion(let intent, _)? = current.character(id)?.activity { held = intent.isHeld } else { held = false }
        if !held {
            if now - holdStarted > Self.pickUpTimeout { holding = nil }
            return
        }
        guard let finger, let grip = gripPoint(finger: finger, id: id), var moved = camera, viewport.width > 0 else { return }
        let margin = Self.edgeScroll.margin, speed = Self.edgeScroll.pointsPerSecond / zoom
        let push = { (distance: Double) in distance < margin ? (margin - max(distance, 0)) / margin : 0 }
        let dx = (push(viewport.width - finger.x) - push(finger.x)) * speed * elapsed
        let dy = (push(viewport.height - finger.y) - push(grip.y)) * speed * elapsed
        guard dx != 0 || dy != 0 else { return }
        moved.moveTo(x: moved.centerX + dx, y: moved.centerY + dy)
        guard moved != camera else { return }
        camera = moved
        if let point = heldPoint(finger: finger, id: id) { onHoldAt(id, point) }
    }

    /// 拎著時手指在畫面上的點 → 牠正下方的地板上的點：捏的地方（`gripPoint`）往下到站直時的腳底，再往下 `hang` 就是地板
    /// （ADR 0014）。這隻沒有被拎著的動作時是 nil。
    func heldPoint(finger: CGPoint, id: CharacterID) -> TilePosition? {
        guard let transform = viewTransform, let held = heldShape(id), let grip = gripPoint(finger: finger, id: id) else { return nil }
        let gx = transform.topLeftX + grip.x / transform.pointsPerUnit
        let gy = transform.topLeftY + grip.y / transform.pointsPerUnit
        return iso.position(at: ScenePoint(x: gx + held.feet.x - held.pivot.x, y: gy + held.feet.y - held.pivot.y + held.hang))
    }

    /// 拎著時捏的地方（被拎著的動作的 `hold`）在畫面上的點：手指正上方，站直時的腳底比手指高 `fingertipClearance`，
    /// 整隻掛在指尖上方、不被手指蓋住（作者 2026-12-03 決定）。這隻沒有被拎著的動作時是 nil。
    func gripPoint(finger: CGPoint, id: CharacterID) -> CGPoint? {
        guard let transform = viewTransform, let held = heldShape(id) else { return nil }
        return CGPoint(x: finger.x,
                       y: finger.y - (held.feet.y - held.pivot.y) * transform.pointsPerUnit - Self.fingertipClearance)
    }

    /// 拎著的那隻的捏的地方（這次拎著的方向，翻轉的方向翻過去）、站直時的腳底、離地多高。
    private func heldShape(_ id: CharacterID) -> (pivot: VectorRig.Point, feet: VectorRig.Point, hang: Double)? {
        guard let rig = castRigs[id], let hold = castMotions[id]?.motion(named: "held")?.hold,
              let pivot = Self.holdPivot(hold, rig: rig, look: holdingFacing.rawValue),
              let look = rig.look(holdingFacing.rawValue), let drawn = rig.drawn(look.source) else { return nil }
        return (pivot, drawn.feet, hold.hang)
    }

    /// 捏的地方在這個方向的畫布上哪裡：畫好的方向照 `hold`，翻轉的方向以腳底中心左右翻過去。
    static func holdPivot(_ hold: CharacterMotions.Hold, rig: VectorRig, look name: String) -> VectorRig.Point? {
        guard let look = rig.look(name), let drawn = rig.drawn(look.source) else { return nil }
        return VectorRig.Point(x: look.mirror == nil ? hold.x : 2 * drawn.feet.x - hold.x, y: hold.y)
    }

    /// 台上每一隻正在播與已經排定接下來會播的動作用到的造型（ADR 0012）：render 照它先在背景畫好姿勢。
    /// 例如走去床邊時列出上床、睡覺用到的躺姿。不分物種，也不知道是哪個動作（照動作資料的 `look` 與每一段的 `look`）。
    func wantedLooks(_ snapshot: SimulationSnapshot) -> Set<DrawList.LookKey> {
        var wanted: Set<DrawList.LookKey> = []
        for character in snapshot.characters {
            guard let rig = castRigs[character.id], let motions = castMotions[character.id] else { continue }
            var intents = character.upcoming
            switch character.activity {
            case .motion(let intent, _), .paused(let intent, _): intents.insert(intent, at: 0)
            case .still, .moving: break
            }
            for intent in intents {
                guard let name = intent.motionName, let motion = motions.motion(named: name) else { continue }
                for look in motion.looks {
                    guard let source = rig.look(look)?.source else { continue }
                    wanted.insert(DrawList.LookKey(id: character.id, look: source))
                }
            }
        }
        return wanted
    }

    /// 畫面左上角對著箱庭哪一點；還沒量到畫面大小前是 nil。
    var viewTransform: ViewTransform? {
        guard let camera else { return nil }
        let topLeft = camera.topLeft
        return ViewTransform(topLeftX: topLeft.x, topLeftY: topLeft.y, pointsPerUnit: zoom)
    }

    /// 這一格每隻在哪、長什麼樣子：位置與走路的步態在兩份快照之間依比例內插（新上台的直接用最新的）。
    private func place(previous: SimulationSnapshot?, current: SimulationSnapshot, at time: Double) -> [Placed] {
        var alpha = 1.0
        if let previous, current.tick > previous.tick {
            alpha = min(1, max(0, (time - previous.time) / (current.time - previous.time)))
        }
        return current.characters.enumerated().compactMap { order, character in
            guard let rig = castRigs[character.id] else { return nil }
            let before = previous?.character(character.id)
            let position = before.map { a in
                TilePosition(i: a.position.i + (character.position.i - a.position.i) * alpha,
                             j: a.position.j + (character.position.j - a.position.j) * alpha)
            } ?? character.position
            let height = before.map { $0.height + (character.height - $0.height) * alpha } ?? character.height
            let pose = Self.pose(of: character, before: before, alpha: alpha, at: time, rig: rig,
                                 motions: castMotions[character.id] ?? .still)
            let ground = iso.feet(at: position)
            let rotation = before.map { $0.rotation + (character.rotation - $0.rotation) * alpha } ?? character.rotation
            var aloft = false
            if case .motion(let intent, _) = character.activity { aloft = intent.isHeld || (intent.isLanding && height > 1e-6) }
            return Placed(id: character.id, order: order, position: position,
                          feet: ScenePoint(x: ground.x, y: ground.y - height), depth: ground.y,
                          support: character.support ?? (alpha < 1 ? before?.support : nil), pose: pose,
                          rotation: rotation, aloft: aloft)
        }
    }

    /// 一隻角色這一格的樣子（ADR 0009）：照牠的動作資料找這個方向的片段，播到這一刻。不分物種。
    /// - 移動：步態的循環片段，播到走了幾秒（兩份快照之間內插；重新起步時不往回算）。
    /// - 播動作：照「畫的時間 − 開始的時間」播（還沒開始算 0 秒）；一次性的播完停在最後一格，循環的接回開頭（ADR 0010）。
    /// - 片段裡顯示或藏起來的部件與特效（ADR 0010）一起放進姿勢。
    /// - 分段的動作（ADR 0011）看那一刻在哪一段，用那一段的造型；停住時（例如在床邊等）畫停住的那一刻，接著播的第一格不往回跳。
    /// - 站著、等別隻讓路，或這個方向沒有片段：每個部件在原位。
    /// - 造型沒有這個方向時（例如灰色剪影沒有斜向）面向鏡頭。翻轉的方向用來源的片段。
    static func pose(of character: SimulationSnapshot.Character, before: SimulationSnapshot.Character?, alpha: Double,
                     at time: Double, rig: VectorRig, motions: CharacterMotions) -> CharacterPose {
        let facing = rig.look(character.facing.rawValue) != nil ? character.facing : .front
        guard let source = rig.look(facing.rawValue)?.source else { return CharacterPose(facing: facing) }
        switch character.activity {
        case .moving(let pace, let elapsed):
            var t = elapsed
            if case .moving(let earlierPace, let earlier)? = before?.activity, earlierPace == pace, earlier <= elapsed {
                t = earlier + (elapsed - earlier) * alpha
            }
            let gait = motions.gait(for: pace)
            guard let clip = gait.clips[source] else { return CharacterPose(facing: facing) }
            return CharacterPose(look: facing.rawValue, clip: clip, at: t, cycle: gait.cycle)
        case .motion(let intent, let since):
            guard let name = intent.motionName, let motion = motions.motion(named: name) else { return CharacterPose(facing: facing) }
            var t = time - since
            if case .paused(intent, let paused)? = before?.activity { t = max(paused, t) }
            return motion.pose(facing: facing, rig: rig, at: t) ?? CharacterPose(facing: facing)
        case .paused(let intent, let paused):
            guard let name = intent.motionName, let motion = motions.motion(named: name) else { return CharacterPose(facing: facing) }
            return motion.pose(facing: facing, rig: rig, at: paused) ?? CharacterPose(facing: facing)
        case .still:
            return CharacterPose(facing: facing)
        }
    }

    /// 鏡頭要對著哪裡：第一隻的身體中央（看牠的造型，不分物種）；第一隻不在台上時是台上的下一隻，
    /// 台上沒有角色時是箱庭中央。
    private func focus(of placed: [Placed]) -> (x: Double, y: Double) {
        let lead = cast.lazy.compactMap { member in placed.first { $0.id == member.id } }.first
        guard let lead else { return (Double(iso.canvasWidth) / 2, Double(iso.canvasHeight) / 2) }
        return (lead.feet.x, lead.feet.y - (castRigs[lead.id]?.bodyCenterAboveFeet ?? 0))
    }

    /// 由遠到近：背景先畫，家具依深度排，角色再一隻隻插進去。
    private func order(_ placed: [Placed]) -> [Sprite] {
        let furniture = RoomRenderer.drawOrder(furnitureSprites.map { ($0.sprite, $0.depth) })
        var order: [(sprite: Sprite, depth: Double, footprint: TileRect?)] = furniture.map { sprite in
            guard case .furniture(let i) = sprite.key else { return (sprite, 0, nil) }
            return (sprite, Double(furnitureSprites[i].depth), room.furniture[i].footprint)
        }
        // 角色之間：站得高（遠）的先畫；一樣時後上台的畫在後面（前面）。前面的角色不會插到已經放好的角色後面
        var lastCharacter: Int?
        for character in placed.filter({ !$0.aloft }).sorted(by: { ($0.depth, $0.order) < ($1.depth, $1.order) }) {
            var at = order.firstIndex { $0.depth > character.depth } ?? order.count
            if let lastCharacter { at = max(at, lastCharacter + 1) }
            for (k, item) in order.enumerated() {
                guard let footprint = item.footprint else { continue }
                let onTop = character.support.map { item.sprite.key == .furniture($0) } ?? false
                switch onTop ? .front : Self.relation(of: character.position, to: footprint) {
                case .front where k >= at: at = k + 1
                case .behind where k < at: at = k
                default: break
                }
            }
            order.insert((sprite(of: character), character.depth, nil), at: at)
            lastCharacter = at
        }
        let background = Sprite(key: .background, x: 0, y: 0,
                                width: Double(iso.canvasWidth), height: Double(iso.canvasHeight))
        // 拎著、在空中的畫在所有東西前面（ADR 0014）
        let aloft = placed.filter(\.aloft).sorted { ($0.depth, $0.order) < ($1.depth, $1.order) }.map(sprite(of:))
        return [background] + order.map(\.sprite) + aloft
    }

    /// 角色和一件家具的前後。
    enum Relation: Equatable {
        case front, behind, unknown
    }

    /// 角色當作佔一格（以牠站的點為中心）：沿 i 軸或 j 軸整個在家具後面（離主人更近）就畫在前面，
    /// 整個在家具前面就畫在後面；斜對角或兩邊都成立時看不出來，交給腳底高度決定。
    static func relation(of position: TilePosition, to footprint: TileRect) -> Relation {
        let tolerance = 1e-9
        let front = position.i - 0.5 >= Double(footprint.maxX) - tolerance
            || position.j - 0.5 >= Double(footprint.maxY) - tolerance
        let behind = position.i + 0.5 <= Double(footprint.x) + tolerance
            || position.j + 0.5 <= Double(footprint.y) + tolerance
        if front && !behind { return .front }
        if behind && !front { return .behind }
        return .unknown
    }

    /// 角色畫布的腳底對到站的點；畫布的大小看這個方向或姿勢的圖（翻轉的方向用來源的）。
    private func sprite(of character: Placed) -> Sprite {
        let rig = castRigs[character.id] ?? .placeholder
        let canvas = rig.look(character.pose.look).flatMap { rig.drawn($0.source) } ?? rig.front
        var turn: (degrees: Double, pivot: VectorRig.Point)?
        if character.rotation != 0, let hold = castMotions[character.id]?.motion(named: "held")?.hold,
           let pivot = Self.holdPivot(hold, rig: rig, look: character.pose.look) {
            turn = (character.rotation, pivot)
        }
        return Sprite(key: .character(character.id), x: character.feet.x - canvas.feet.x, y: character.feet.y - canvas.feet.y,
                      width: canvas.canvas.width, height: canvas.canvas.height, pose: character.pose, turn: turn)
    }

    /// 繪製清單：角色每個部件的矩陣把部件的畫布座標換到畫面上的 pt（姿勢 → 放到箱庭上 → 鏡頭 → 縮放）。
    /// 藏起來的部件不放進去；看得到的特效緊接在那隻角色後面（蓋在牠上面，ADR 0010），沒有那個形狀的特效不畫。
    /// 造型有影子的（ADR 0011）先畫影子，再畫那隻角色。
    /// `marks` 是落點在箱庭上的位置（ADR 0014）：地板上的共用特效，緊接在背景後面。
    private func drawList(_ sprites: [Sprite], _ transform: ViewTransform, wanted: Set<DrawList.LookKey>,
                          marks: [ScenePoint] = []) -> DrawList {
        let scale = Affine2D.scale(transform.pointsPerUnit, transform.pointsPerUnit)
        let markItems = marks.flatMap { at in
            Self.landingMarks.map { mark in
                DrawList.Item.effect(mark.name, transform: scale * Affine2D.translation(at.x - transform.topLeftX, at.y - transform.topLeftY),
                                     alpha: mark.alpha)
            }
        }
        let items: [DrawList.Item] = sprites.flatMap { sprite -> [DrawList.Item] in
            switch sprite.key {
            case .background:
                return [.polygons(sprite.key)] + markItems
            case .furniture:
                return [.polygons(sprite.key)]
            case .character(let id):
                guard let pose = sprite.pose, let rig = castRigs[id], let frame = rig.frame(pose) else { return [] }
                // 整隻轉動（ADR 0014）以捏的地方為中心，套在部件、特效、影子外面
                let turn = sprite.turn.map { Affine2D.around($0.pivot, .rotation(degrees: $0.degrees)) } ?? .identity
                let toScreen = scale * Affine2D.translation(sprite.x - transform.topLeftX, sprite.y - transform.topLeftY) * turn
                let parts = rig.shownParts(frame.look, pose).map {
                    DrawList.Part(name: $0, transform: toScreen * (frame.transforms[$0] ?? .identity))
                }
                let effectItems = pose.effects.compactMap { effect -> DrawList.Item? in
                    guard let shape = effects.effects[effect.name] else { return nil }
                    let m = rig.effectMatrix(effect, pivot: shape.pivot, look: frame.look)
                    return .effect(effect.name, transform: toScreen * m, alpha: effect.alpha)
                }
                let shadow = rig.drawn(frame.look.source)?.shadow.map {
                    DrawList.Item.shadow(id, look: frame.look.source, transform: toScreen, alpha: $0.opacity)
                }
                return [shadow, .character(id, look: frame.look.source, parts: parts)].compactMap { $0 } + effectItems
            }
        }
        return DrawList(viewportWidth: viewport.width, viewportHeight: viewport.height, topLeftX: transform.topLeftX,
                        topLeftY: transform.topLeftY, pointsPerUnit: transform.pointsPerUnit, items: items, wantedLooks: wanted)
    }

    // MARK: - 外面告訴我們的事（座標是畫面上的 pt，左上角為原點）

    /// 畫面大小改變（第一次出現、旋轉）。第一次時鏡頭對準第一隻；之後保留原本對著的點，縮放重新限制在範圍內。
    func resize(viewport size: CGSize, displayScale scale: Double) {
        guard size.width > 0, size.height > 0 else { return }
        viewport = size
        displayScale = scale
        zoom = zoomLimits().clamped(zoom)
        if let camera {
            self.camera = makeCamera(center: (camera.centerX, camera.centerY))
        } else {
            camera = makeCamera(center: focus)
            needsFocus = !hasBuilt
        }
        onChange()
    }

    /// 這一點點到哪一隻角色（照上一格畫的位置）；沒點到是 nil。觸控範圍是整張角色畫布，比角色本身大一圈；
    /// 造型自己有觸控範圍的（ADR 0011，例如躺著）用它的。
    /// 兩隻重疊時，畫在前面（離主人近）的那隻優先。
    func character(at point: CGPoint) -> CharacterID? {
        guard let transform = viewTransform else { return nil }
        let x = transform.topLeftX + point.x / transform.pointsPerUnit
        let y = transform.topLeftY + point.y / transform.pointsPerUnit
        for sprite in lastCharacters {
            guard case .character(let id) = sprite.key else { continue }
            let touch = sprite.pose.flatMap { castRigs[id]?.drawn($0.look)?.touch }
            let hit = touch.map { Self.contains($0, x: x - sprite.x, y: y - sprite.y) }
                ?? (x >= sprite.x && x < sprite.x + sprite.width && y >= sprite.y && y < sprite.y + sprite.height)
            if hit { return id }
        }
        return nil
    }

    /// 這一點在不在多邊形裡（射線法）。
    static func contains(_ polygon: [VectorRig.Point], x: Double, y: Double) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let a = polygon[i], b = polygon[j]
            if (a.y > y) != (b.y > y), x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    /// 主人碰了箱庭（例如點角色）：重新計算閒置。
    func ownerTouched(now: Double) {
        lastTouch = now
        onChange()
    }

    /// 手指按著（一按下就開始）：先等手指移動 `press.moveDistance` 或按住不動 `press.seconds`（每一格看），
    /// 才決定這次是拖曳還是按住，之前不捲動。之後每次只套用和上一次相比移了多少，捏合中不捲動，捏完剩一根手指拖也不跳。
    /// 從角色身上開始（ADR 0014）：拖曳或按住都一樣，拎得起來就拎起來（之後每次手指移動送地板上的點，不捲動）；
    /// 不給拎就送「拎起來」讓模擬播不耐煩，和不行時一樣改成捲動。
    func panChanged(translation: CGSize, startLocation: CGPoint, now: Double) {
        if lastDrag == nil {
            lastDrag = .zero
            pending = (now, startLocation)
            longPressed = false
        }
        lastTouch = now
        finger = CGPoint(x: startLocation.x + translation.width, y: startLocation.y + translation.height)
        if pending != nil {
            guard hypot(translation.width, translation.height) >= Self.press.moveDistance else { onChange(); return }
            pending = nil
            startHolding(at: startLocation, now: now)
        }
        let last = lastDrag ?? .zero
        lastDrag = translation
        if holding != nil {
            sendFinger()
            onChange()
            return
        }
        guard pinchStart == nil, var moved = camera else { return }
        // 手指往右拖，畫面往右移，也就是鏡頭往左
        moved.moveTo(x: moved.centerX - (translation.width - last.width) / zoom,
                     y: moved.centerY - (translation.height - last.height) / zoom)
        camera = moved
        onChange()
    }

    func panEnded(now: Double) {
        if let id = holding { onRelease(id) }
        holding = nil
        lastDrag = nil
        pending = nil
        finger = nil
        lastTouch = now
        onChange()
    }

    /// 決定這次觸控是拖曳或按住時：從角色身上開始的，照快照的「拎不拎得起來」拎起來或送給模擬播不耐煩（ADR 0014）。
    private func startHolding(at start: CGPoint, now: Double) {
        guard let id = character(at: start), let target = latest?.character(id) else { return }
        switch target.pickUp {
        case .allowed:
            holding = id
            holdingFacing = target.facing.whenHeld
            holdStarted = now
            onPickUp(id)
        case .refused:
            onPickUp(id)
        case .no:
            break
        }
    }

    /// 拎著時把手指換算成地板上的點送出去。
    private func sendFinger() {
        if let id = holding, let finger, let point = heldPoint(finger: finger, id: id) { onHoldAt(id, point) }
    }

    /// 捏合中：連續縮放，以捏合開始的位置為中心。
    func pinchChanged(magnification: Double, anchor: CGPoint, now: Double) {
        pending = nil                                                 // 兩根手指不算按住
        guard holding == nil, let current = camera else { return }   // 拎著時不縮放（ADR 0014）
        let start = pinchStart ?? (zoom, (current.centerX, current.centerY))
        pinchStart = start
        lastTouch = now
        apply(zoom: zoomLimits().clamped(start.zoom * magnification), from: start, anchor: anchor)
    }

    /// 放開：停在放開時的倍率（向量任何倍率都清楚，不用吸附）。
    func pinchEnded(magnification: Double, anchor: CGPoint, now: Double) {
        if holding == nil, let start = pinchStart {
            apply(zoom: zoomLimits().clamped(start.zoom * magnification), from: start, anchor: anchor)
        }
        pinchStart = nil
        lastTouch = now
        onChange()
    }

    // MARK: - 小工具

    private func zoomLimits() -> RoomZoom {
        RoomZoom(viewportWidth: viewport.width, canvasWidth: Double(iso.canvasWidth))
    }

    private func makeCamera(center: (x: Double, y: Double)) -> RoomCamera {
        RoomCamera(canvasWidth: Double(iso.canvasWidth), canvasHeight: Double(iso.canvasHeight),
                   viewportWidth: viewport.width / zoom, viewportHeight: viewport.height / zoom,
                   centerX: center.x, centerY: center.y)
    }

    private func apply(zoom newZoom: Double, from start: (zoom: Double, center: (x: Double, y: Double)), anchor: CGPoint) {
        let center = RoomZoom.center(keeping: (anchor.x, anchor.y), center: start.center,
                                     viewport: (viewport.width, viewport.height), from: start.zoom, to: newZoom)
        zoom = newZoom
        camera = makeCamera(center: center)
        onChange()
    }
}
