import Foundation
import Testing
@testable import PenguinFamily

/// 向量貼圖的記憶體預算（作者 2026-11-18 決定加這個測試；ADR 0012 改算法）：拿真實角色包，算一家在手機上
/// 同時留著的部件貼圖（含 mipmap）共佔多少，超過 50MB 就失敗。
///
/// 50MB 是「用記憶體換時間」要先和作者討論的門檻（`docs/architecture.md` 的技術取捨）。
/// ADR 0012：方向（正面、斜向）一直留著；姿勢（例如躺著）用到才畫、用不到就釋放，每隻同時最多兩個（正在用的與接下來要換的），
/// 所以每隻算「所有方向 + 最大的兩個姿勢」。會讓這個數字變大的是名單多一隻、多一個畫好的方向、某個姿勢畫得更大，
/// 或貼圖準備得更細；多幾個姿勢不會。失敗時不要直接調高預算，先和作者討論怎麼省（見架構的記憶體表）。
///
/// 貼圖照箱庭最大的縮放準備，每支手機一樣大（ADR 0012）；角色包不夠時，缺的那隻是借同物種形狀塗灰的替身，
/// 貼圖另外畫一份，也算進來（和 App 的後台名單相同）。
///
/// 角色包由私有素材 repo 匯出，不進 git；乾淨 clone 下來沒有角色包，這個測試會跳過。
/// 訊息只用第幾隻，不寫角色 id（角色名稱只能出現在私有 repo）。
@MainActor
struct VectorMemoryBudgetTests {
    /// 「用記憶體換時間」的門檻（位元組）。
    static let budget = 50 * 1024 * 1024
    /// 每隻同時留著幾個姿勢（ADR 0012：正在用的與接下來要換的）。
    static let posturesHeldAtOnce = 2

    private final class BundleToken {}

    /// 一家：照測試用角色包旁的名單載入，和 App 一樣（ADR 0009：幾隻由名單決定）。乾淨 clone 下來是預設的一家（都是灰色剪影）。
    static let family: [FamilyMember] = {
        let root = Bundle(for: BundleToken.self).url(forResource: "CharacterPacks", withExtension: "bundle")
        return CharacterPackLibrary.loadFamily(in: root)
    }()

    /// 一隻同時留著的貼圖：所有方向，加上最大的幾個姿勢。
    static func heldBytes(_ rig: VectorRig, pixelsPerUnit: Double) -> (bytes: Int, facings: Int, postures: [Int]) {
        let facings = rig.facings.keys.reduce(0) { $0 + VectorRasterizer.textureBytes(rig, look: $1, pixelsPerUnit: pixelsPerUnit) }
        let postures = rig.postures.keys.map { VectorRasterizer.textureBytes(rig, look: $0, pixelsPerUnit: pixelsPerUnit) }
            .sorted(by: >)
        return (facings + postures.prefix(posturesHeldAtOnce).reduce(0, +), facings, postures)
    }

    @Test(.enabled(if: family.contains { $0.character != nil }, "沒有向量角色包（乾淨 clone），跳過"))
    func familyFitsTheBudget() throws {
        let pixelsPerUnit = SpriteRenderer.vectorPixelsPerUnit(displayScale: 3)
        // 一家每一隻實際用的造型，和 App 一樣決定（缺角色包的是同物種的替身）
        var total = 0
        var each: [String] = []
        for (i, (member, look)) in zip(Self.family, StandIn.resolve(Self.family)).enumerated() {
            let held = Self.heldBytes(look.vector, pixelsPerUnit: pixelsPerUnit)
            total += held.bytes
            each.append("第 \(i + 1) 隻\(member.character == nil ? "（替身）" : "") \(held.bytes / 1024) KB（\(look.vector.facings.count) 個方向 "
                        + "\(held.facings / 1024) KB、\(held.postures.count) 個姿勢 \(held.postures.map { "\($0 / 1024)" }.joined(separator: "/")) KB）")
        }
        #expect(total <= Self.budget,
                "一家的向量貼圖同時留著約 \(total / 1024) KB，超過 \(Self.budget / 1024) KB：\(each.joined(separator: "、"))")
    }

    /// 只留最大的兩個姿勢：多幾個姿勢不增加同時留著的用量。
    @Test func moreSleepPosturesDoNotRaiseWhatIsHeld() throws {
        let rig = try SleepTests.lyingRig()
        let one = Self.heldBytes(rig, pixelsPerUnit: 9)
        #expect(one.postures.count == 1 && one.bytes == one.facings + one.postures[0])
        let three = try VectorRigTests.rig(SleepTests.lyingJSON.replacingOccurrences(
            of: "\"postures\": { \"lie\":", with: "\"postures\": { \"lie2\": \(Self.liePosture), \"lie3\": \(Self.liePosture), \"lie\":"))
        let held = Self.heldBytes(three, pixelsPerUnit: 9)
        #expect(held.postures.count == 3 && held.bytes == held.facings + 2 * one.postures[0])
    }

    /// 和 `SleepTests.lyingJSON` 的 `lie` 一樣的姿勢。
    static var liePosture: String {
        let json = SleepTests.lyingJSON
        let start = json.range(of: "\"lie\": ")!.upperBound
        return String(json[start...].dropLast(4))
    }

    @Test func texturesFollowTheRoomNotTheScreen() {
        // ADR 0012：箱庭最大的縮放每單位 3pt × 最細的螢幕 3 倍，每支手機一樣
        for scale in [1.0, 2, 3] { #expect(SpriteRenderer.vectorPixelsPerUnit(displayScale: scale) == 9) }
    }
}
