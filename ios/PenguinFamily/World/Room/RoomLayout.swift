/// 地板格子上的矩形（單位：格）。`x` 沿 i 軸（往右下），`y` 沿 j 軸（往左下）。
nonisolated struct TileRect: Equatable, Sendable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    var maxX: Int { x + width }
    var maxY: Int { y + height }

    func contains(_ other: TileRect) -> Bool {
        other.x >= x && other.y >= y && other.maxX <= maxX && other.maxY <= maxY
    }

    func intersects(_ other: TileRect) -> Bool {
        x < other.maxX && other.x < maxX && y < other.maxY && other.y < maxY
    }
}

/// 地板上的一點（單位：格，可以有小數）。格子 (i, j) 的中心是 (i + 0.5, j + 0.5)。
nonisolated struct TilePosition: Equatable, Hashable, Sendable {
    var i: Double
    var j: Double
}

/// 箱庭上的一點（單位，可以有小數；箱庭左上角是原點，y 往下）。單位是形狀資料的座標單位，一格地板 32×16 單位（ADR 0007）。
nonisolated struct ScenePoint: Equatable, Hashable, Sendable {
    var x: Double
    var y: Double
}

/// 家具與牆上東西的種類。名稱也是閒晃的資料（`wander.json`）裡「走去哪」的寫法。
nonisolated enum FurnitureKind: String, Sendable, CaseIterable, Decodable {
    case bed
    case sofa
    case window
    case storageBox
}

/// 家具上的一個位置，例如床位（ADR 0011）。座標是箱庭的格子，高度是家具的高度。
nonisolated struct FurnitureSlot: Equatable, Sendable {
    /// 躺的那一點。
    let position: TilePosition
    /// 家具的邊，跳上來、跳下去的那一點。
    let edge: TilePosition
    /// 上來前站的、下來後落地的格子，依偏好排；第一個被佔住就用下一個。
    let entries: [Tile]
    /// 躺在這裡的會揍到同一件家具的第幾個床位的同伴（ADR 0013）；nil 不會揍人。
    /// 揍人的動作揮的是靠牆那隻手，所以只標在同伴在牠靠牆那一側的床位。
    var reaches: Int? = nil
}

/// 箱庭裡的一個家具位置：第幾件家具的第幾個。
nonisolated struct FurnitureSlotID: Hashable, Sendable {
    let furniture: Int
    let slot: Int
}

/// 地上的一件家具。A1 是固定擺好的，之後的家具系統才會移動（見遊戲設計的家具分階段）。
nonisolated struct Furniture: Equatable, Sendable {
    let kind: FurnitureKind
    /// 佔用的地板格子。
    let footprint: TileRect
    /// 高度（單位）。
    let height: Int
    /// 可以躺的位置；先到先選（作者 2026-11-24 決定）。
    var slots: [FurnitureSlot] = []
}

/// 兩面後牆：左牆沿著 j 軸（i = 0），右牆沿著 i 軸（j = 0）。
nonisolated enum WallSide: Sendable {
    case left
    case right
}

/// 掛在牆上的東西，例如窗戶。
nonisolated struct WallItem: Equatable, Sendable {
    let kind: FurnitureKind
    let side: WallSide
    /// 沿著牆從第幾格開始、佔幾格。
    let start: Int
    let length: Int
    /// 離地多高到多高（單位）。
    let bottom: Int
    let top: Int
}

/// 一個區域的箱庭（等角）：菱形的地板格子加兩面後牆。
nonisolated struct RoomLayout: Equatable, Sendable {
    /// i 軸、j 軸各幾格。
    let widthTiles: Int
    let depthTiles: Int
    /// 後牆高度（單位）。
    let wallHeight: Int
    let furniture: [Furniture]
    let wallItems: [WallItem]
    /// 一開始站的格子，依上台先後（ADR 0009）；角色比這裡多時，從第一個往外找最近的空格（`startTiles`）。
    var starts: [Tile] = []

    var floor: TileRect { TileRect(x: 0, y: 0, width: widthTiles, height: depthTiles) }

    /// A1 的屋內：12×12 格（作者 2026-11-16 決定），四件固定家具。位置與大小是占位，美術定案時再調。
    /// 床是 3×3，兩個床位（作者 2026-11-24 看過原型後定案，ADR 0011）：頭靠左牆，從床尾上下床。
    static let indoor = RoomLayout(
        widthTiles: 12,
        depthTiles: 12,
        wallHeight: 64,
        furniture: [
            Furniture(kind: .bed, footprint: TileRect(x: 0, y: 1, width: 3, height: 3), height: 10, slots: [
                FurnitureSlot(position: TilePosition(i: 1.85, j: 2), edge: TilePosition(i: 2.6, j: 2),
                              entries: [Tile(i: 3, j: 1), Tile(i: 3, j: 2)]),
                // 只有靠鏡頭的床位會揍人（作者 2026-11-30 決定）：靠牆那個床位揮出去的手會被前面那隻擋住
                FurnitureSlot(position: TilePosition(i: 1.85, j: 3.45), edge: TilePosition(i: 2.6, j: 3.45),
                              entries: [Tile(i: 3, j: 3), Tile(i: 3, j: 2)], reaches: 0),
            ]),
            Furniture(kind: .sofa, footprint: TileRect(x: 7, y: 6, width: 1, height: 3), height: 12),
            Furniture(kind: .storageBox, footprint: TileRect(x: 0, y: 10, width: 1, height: 1), height: 14),
        ],
        wallItems: [
            WallItem(kind: .window, side: .right, start: 6, length: 3, bottom: 18, top: 52),
        ],
        // 前兩隻並排，第二隻在第一隻的畫面右邊
        starts: [Tile(i: 4, j: 4), Tile(i: 5, j: 3)])

    /// 每件家具的每個位置，依家具與位置的順序。
    var slotIDs: [FurnitureSlotID] {
        furniture.indices.flatMap { f in furniture[f].slots.indices.map { FurnitureSlotID(furniture: f, slot: $0) } }
    }

    func slot(_ id: FurnitureSlotID) -> FurnitureSlot { furniture[id.furniture].slots[id.slot] }

    /// 擺放規則有問題的地方；沒有問題時是空的。
    func problems() -> [String] {
        var found: [String] = []
        for item in furniture where !floor.contains(item.footprint) {
            found.append("\(item.kind.rawValue) 超出地板")
        }
        for (i, a) in furniture.enumerated() {
            for b in furniture[(i + 1)...] where a.footprint.intersects(b.footprint) {
                found.append("\(a.kind.rawValue) 和 \(b.kind.rawValue) 重疊")
            }
        }
        for item in furniture {
            let r = item.footprint
            for (i, slot) in item.slots.enumerated() {
                let inside = [slot.position, slot.edge].allSatisfy {
                    $0.i > Double(r.x) && $0.i < Double(r.maxX) && $0.j > Double(r.y) && $0.j < Double(r.maxY)
                }
                if !inside { found.append("\(item.kind.rawValue) 的第 \(i + 1) 個位置不在家具上") }
                if slot.entries.isEmpty || !slot.entries.allSatisfy(isWalkable) {
                    found.append("\(item.kind.rawValue) 的第 \(i + 1) 個位置上不去")
                }
            }
        }
        for tile in starts where !isWalkable(tile) {
            found.append("起點 (\(tile.i), \(tile.j)) 站不上去")
        }
        for item in wallItems {
            let wallLength = item.side == .left ? depthTiles : widthTiles
            if item.start < 0 || item.start + item.length > wallLength || item.bottom < 0 || item.top > wallHeight
                || item.bottom >= item.top {
                found.append("\(item.kind.rawValue) 超出牆面")
            }
        }
        return found
    }
}

/// 等角投影：地板格子 (i, j) 與高度 z 換算成箱庭上的位置（單位）。每格 32×16 單位，格線是 2:1 的斜率。
nonisolated struct IsoProjection: Sendable {
    static let tileWidth = 32
    static let tileHeight = 16

    let room: RoomLayout

    /// 整個箱庭的大小（單位）：菱形地板加上方的牆。
    var canvasWidth: Int { (room.widthTiles + room.depthTiles) * Self.tileWidth / 2 }
    var canvasHeight: Int { (room.widthTiles + room.depthTiles) * Self.tileHeight / 2 + room.wallHeight }

    /// 格子 (i, j) 在高度 z 的位置。地板最上面的角（i = j = 0）在牆頂正下方。
    func screen(_ i: Double, _ j: Double, _ z: Double = 0) -> (x: Double, y: Double) {
        let x = Double(room.depthTiles * Self.tileWidth / 2) + (i - j) * Double(Self.tileWidth / 2)
        let y = Double(room.wallHeight) + (i + j) * Double(Self.tileHeight / 2) - z
        return (x, y)
    }

    /// 站在地板某一點時，腳底在箱庭上的位置。不取整數，走路才會平滑（ADR 0007）。
    func feet(at position: TilePosition) -> ScenePoint {
        let p = screen(position.i, position.j)
        return ScenePoint(x: p.x, y: p.y)
    }

    /// 箱庭上的一點（當作高度 0）是地板的哪一點：`feet` 反過來算。可以在地板外面（ADR 0014，拎著時手指的位置換成地板上的點）。
    func position(at point: ScenePoint) -> TilePosition {
        let a = (point.x - Double(room.depthTiles * Self.tileWidth / 2)) / Double(Self.tileWidth / 2)    // i − j
        let b = (point.y - Double(room.wallHeight)) / Double(Self.tileHeight / 2)                       // i + j
        return TilePosition(i: (a + b) / 2, j: (b - a) / 2)
    }
}
