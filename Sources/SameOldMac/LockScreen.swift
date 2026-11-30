import AppKit

/// 讓瀏海也出現在鎖定畫面上。
///
/// 鎖定畫面由 macOS 自己畫，一般 App 的視窗（就算是最高層級）在鎖定時都會被藏起來。
/// 這裡借用 macOS 內部的 SkyLight 框架：建立一個層級高於鎖定畫面的「空間」，
/// 再把瀏海視窗放進去。做法參考 Lakr233/SkyLightWindow（MIT 授權）。
///
/// 這是 Apple 沒有公開的介面，未來的 macOS 可能改掉。找不到需要的函式時會自動停用，
/// 其他功能照常運作。
@MainActor
final class SkyLight {
    static let shared = SkyLight()

    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SpaceSetAbsoluteLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindowsToSpace = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32

    /// 鎖定畫面上的通知中心那一層（比鎖定畫面本身的 300 高）
    private static let levelAboveLockScreen: Int32 = 400

    private var addWindows: AddWindowsToSpace?
    private var connection: Int32 = 0
    private var space: Int32 = 0

    /// 這台 Mac 的 macOS 是否支援
    var available: Bool { addWindows != nil }

    private init() {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight"
        guard let h = dlopen(path, RTLD_NOW),
              let pMain = dlsym(h, "SLSMainConnectionID"),
              let pCreate = dlsym(h, "SLSSpaceCreate"),
              let pLevel = dlsym(h, "SLSSpaceSetAbsoluteLevel"),
              let pShow = dlsym(h, "SLSShowSpaces"),
              let pAdd = dlsym(h, "SLSSpaceAddWindowsAndRemoveFromSpaces") else { return }
        let mainConnection = unsafeBitCast(pMain, to: MainConnectionID.self)
        let create = unsafeBitCast(pCreate, to: SpaceCreate.self)
        let setLevel = unsafeBitCast(pLevel, to: SpaceSetAbsoluteLevel.self)
        let show = unsafeBitCast(pShow, to: ShowSpaces.self)

        connection = mainConnection()
        guard connection != 0 else { return }
        space = create(connection, 1, 0)
        guard space != 0 else { return }
        _ = setLevel(connection, space, Self.levelAboveLockScreen)
        _ = show(connection, [space] as CFArray)
        addWindows = unsafeBitCast(pAdd, to: AddWindowsToSpace.self)
    }

    /// 把視窗搬進鎖定畫面之上的空間
    func adopt(_ window: NSWindow) {
        guard let addWindows, window.windowNumber > 0 else { return }
        _ = addWindows(connection, space, [window.windowNumber] as CFArray, 7)
    }

    /// 現在是不是在鎖定畫面
    nonisolated static var screenIsLocked: Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let b = dict["CGSSessionScreenIsLocked"] as? Bool { return b }
        if let n = dict["CGSSessionScreenIsLocked"] as? NSNumber { return n.boolValue }
        return false
    }
}
