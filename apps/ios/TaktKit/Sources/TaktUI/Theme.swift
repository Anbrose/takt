import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Colour tokens from the design (`.t-light` / `.t-dark` in prototype/*.dc.html).
/// `accent` is for graphics only (routes, selected borders, progress); text and filled
/// buttons use `accentText` / `fill`, which meet 4.5:1.
public enum Palette {
    public static let bg = Color(light: 0xFAF7F8, dark: 0x1A1A1D)
    public static let surface = Color(light: 0xFFFFFF, dark: 0x25252A)
    public static let text = Color(light: 0x1A1A1D, dark: 0xF4F1F3)
    public static let muted = Color(light: 0x5F5660, dark: 0xB4ADB3)
    public static let line = Color(light: 0xEAD8E0, dark: 0x3A3A41)
    public static let accent = Color(light: 0xE6397C, dark: 0xE6397C)
    public static let accentText = Color(light: 0xC2185B, dark: 0xFF8AB5)
    public static let fill = Color(light: 0xC2185B, dark: 0xF272A3)
    public static let onFill = Color(light: 0xFFFFFF, dark: 0x1A1A1D)
    /// 删除 (swipe action) — white text on it passes 4.5:1 in both themes.
    public static let danger = Color(light: 0xC62828, dark: 0xC62828)
    /// Recording stop square — a graphic, so dark mode uses the canvas's brighter `--danger`.
    public static let stop = Color(light: 0xC62828, dark: 0xFF6B6B)
    public static let soft = Color(light: 0xFCE6EF, dark: 0x3A2230)
    public static let map = Color(light: 0xF7ECF1, dark: 0x202024)
    public static let grid = Color(light: 0xEBD8E0, dark: 0x2E2E34)
    /// Speaker chips after the first (`--sp2*`, `--sp3*`); the first uses soft / accentText.
    public static let sp2bg = Color(light: 0xE3EEFB, dark: 0x1F2C3D)
    public static let sp2fg = Color(light: 0x1D5FB4, dark: 0x8DB8F2)
    public static let sp3bg = Color(light: 0xE6F4EA, dark: 0x1E3326)
    public static let sp3fg = Color(light: 0x1E7A3C, dark: 0x86D19C)
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        #if canImport(UIKit)
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
        #else
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        })
        #endif
    }
}

#if canImport(UIKit)
private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
#else
private extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
#endif

/// Timings from the prototype. All of them collapse to nil under 减少动态效果.
public enum Motion {
    /// Neighbours making room while dragging.
    public static let makeRoom = Animation.easeInOut(duration: 0.18)
    /// Rows settling into a new order (drop, 取消, 重排) — the FLIP equivalent.
    public static let settle = Animation.easeInOut(duration: 0.24)
    /// Bottom bar / sheet sliding in or out.
    public static let sheet = Animation.easeInOut(duration: 0.3)
    /// Level navigation, segmented highlights, rail.
    public static let nav = Animation.easeOut(duration: 0.28)
    /// Colour / check / border fades.
    public static let fade = Animation.easeInOut(duration: 0.28)
    /// 「移到「父任务」」 zone appearing above the list while dragging (prototype 260 ms).
    public static let upZone = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.26)
    /// Project 列表 ↔ 规划页 push / pop (design/guidelines.md: cubic-bezier(0.32, 0.72, 0, 1)).
    public static let push = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.42)
    /// A list item opening / collapsing in place.
    public static let collapse = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.34)
    /// Switch knob, ＋ → × and other small controls (prototype 220–280 ms on the same curve).
    public static let toggle = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.22)
    /// 悬浮按钮 menu items springing out (prototype 280 ms, staggered 40 ms).
    public static let dial = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.28)
    /// First-recording intro sheet (340 ms) and the language sheet (320 ms).
    public static let introSheet = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.34)
    public static let langSheet = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.32)
    /// Full-screen recording view rising from the bottom.
    public static let cover = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.42)
    /// 「加入到项目」 dock rising, opening (72 → 440 pt) and closing (340 ms).
    public static let dock = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.34)
    /// The dock's content sliding to another level (prototype `inR` / `inL`, 260 ms).
    public static let dockLevel = Animation.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.26)
    /// A cancelled drag's card flying back to where it was picked up.
    public static let flyBack = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.28)
    /// 文字稿 ↔ 任务链 panes (320 ms) and the segmented highlight (260 ms), CSS `ease`.
    public static let pane = Animation.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.32)
    public static let segment = Animation.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.26)

    /// 执行 timeline moving on a step (prototype 460 ms on the page curve).
    public static let timeline = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.46)

    static func with<R>(_ animation: Animation, reduce: Bool, _ body: () throws -> R) rethrows -> R {
        try withAnimation(reduce ? nil : animation, body)
    }
}

extension View {
    /// `.animation` that respects 减少动态效果.
    func motion<V: Equatable>(_ animation: Animation, value: V, reduce: Bool) -> some View {
        self.animation(reduce ? nil : animation, value: value)
    }
}

public enum Metrics {
    /// Minimum touch target.
    public static let hit: CGFloat = 44
    public static let gutter: CGFloat = 16
    public static let cardRadius: CGFloat = 14
    public static let controlRadius: CGFloat = 12
}
