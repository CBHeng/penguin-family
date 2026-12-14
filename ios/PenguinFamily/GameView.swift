import SwiftUI

/// 主遊戲：箱庭與一家。載入完成後才進來，角色包與閒晃的資料都已經讀好。
///
/// 只是外殼（ADR 0008）：把一家每一隻的身分、造型、動作、閒晃與點一下的反應交給箱庭（缺角色包的換成替身，見 `StandIn`），
/// 決定誰一開始在台上、站在哪。狀態機、閒晃、移動都在模擬裡，這裡不持有。
/// 模擬交出「主人點了哪一隻」時，丟給事件紀錄在背景寫入（不等它存完）。
struct GameView: View {
    /// 箱庭外面的顏色；載入畫面也用同一個，切換時不閃。
    static let outsideColor = Color(red: 0.23, green: 0.21, blue: 0.19)

    /// 現在的箱庭。A1 只有屋內。
    static let room = RoomLayout.indoor

    /// 事件紀錄；預覽時可以是 nil。
    let events: EventLog?
    /// 一家的每一隻，依名單的順序。
    private let cast: [RoomScene.Member]
    private let hasCharacters: Bool
    /// 共用特效的形狀（ADR 0010）。
    private let effects: EffectLibrary
    /// 打開 App 時從事件紀錄讀到的、每隻最後一次被點的時間。
    private let lastTaps: [CharacterID: Date]
    /// 箱庭建好後的模擬驅動：角色的屬性條讀它的快照。
    @State private var runner: SimulationRunner?

    /// `wander`、`interactions` 是 App 裡的預設閒晃與點一下的反應；角色包帶了自己的那隻用自己的（作者 2026-11-19 決定每隻各自獨立）。
    /// `lastTaps` 是每隻最後一次被點的時間（判斷離開一陣子後的第一次點）。
    init(family: [FamilyMember], wander: WanderConfig?, interactions: InteractionConfig? = nil, effects: EffectLibrary = .empty,
         events: EventLog?, lastTaps: [CharacterID: Date] = [:]) {
        self.events = events
        self.effects = effects
        self.lastTaps = lastTaps
        cast = RoomScene.Member.cast(family, defaultWander: wander, defaultInteractions: interactions)
        hasCharacters = family.contains { $0.character != nil }
    }

    /// 一開始誰在台上：一家每一隻（A1 第 12 項）。沒有角色包的那隻，台上是替身。
    static func initialStage(_ family: [CharacterID]) -> [CharacterID] {
        family
    }

    /// 一開始在台上的每一隻站在哪：照上台先後，用箱庭的起點（幾隻都不會疊在一起，見 `RoomLayout.startTiles`）。
    static func startPositions(_ stage: [CharacterID], in room: RoomLayout) -> [(id: CharacterID, position: TilePosition)] {
        let tiles = room.startTiles(count: stage.count)
        return stage.enumerated().compactMap { index, id in
            tiles.isEmpty ? nil : (id, tiles[min(index, tiles.count - 1)].center)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Self.outsideColor
                .ignoresSafeArea()
            RoomView(room: Self.room, cast: cast,
                     start: Self.startPositions(Self.initialStage(cast.map(\.id)), in: Self.room),
                     effects: effects, lastTaps: lastTaps, onOutputs: record, onScene: { runner = $0.runner })
            .ignoresSafeArea()
            // 箱庭延伸到安全區域外，提示與屬性條放在這一層才不會被狀態列、瀏海蓋住
            VStack(spacing: 8) {
                if !hasCharacters {
                    Text("沒有角色包")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(.black.opacity(0.4), in: Capsule())
                }
                // 角色的屬性條（作者 2026-11-27 要求；還沒 release 先都顯示，上架前關掉，見 AttributePanel.isEnabled）
                if AttributePanel.isEnabled, let runner {
                    AttributePanel(runner: runner)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        // 打開 App 時不特別迎接：牠們一上台就做自己的事（遊戲設計的「一天的節奏」）
    }

    /// 主人點了哪一隻就記下，不論角色當下有沒有回應；拎起來、甩出去也記（ADR 0014，之後解鎖算互動次數）。
    /// 時間是那一刻，背景寫入的先後不影響順序。
    private func record(_ outputs: [Simulation.Output]) {
        guard let events else { return }
        for output in outputs {
            let entry: (kind: EventKind, id: CharacterID, date: Date)
            switch output {
            case .ownerTapped(let id, let date): entry = (.ownerTapped, id, date)
            case .pickedUp(let id, let date): entry = (.pickedUp, id, date)
            case .flung(let id, let date): entry = (.flung, id, date)
            case .finished, .arrived: continue
            }
            Task { await events.record(entry.kind, characterID: entry.id.rawValue, at: entry.date) }
        }
    }
}

#Preview("沒有角色包") {
    GameView(family: CharacterPackLibrary.loadFamily(in: nil), wander: WanderConfig.bundled(), interactions: InteractionConfig.bundled(),
             effects: .bundled(), events: nil)
}
