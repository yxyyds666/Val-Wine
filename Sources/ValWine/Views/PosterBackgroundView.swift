import AppKit
import SwiftUI

struct PosterBackgroundView: View {
    @State private var backgroundImage: NSImage? = nil

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let nsImage = backgroundImage {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    TacticalFallbackPoster(size: geo.size)
                }

                // Style C signature diagonal dark gradient vignette:
                // Keeps the left side open for the agent poster, fading 48% -> 100% into #0A1017
                LinearGradient(
                    stops: [
                        .init(color: Color(hex: 0x0A1017, alpha: 0.12), location: 0.00),
                        .init(color: Color(hex: 0x0A1017, alpha: 0.22), location: 0.48),
                        .init(color: Color(hex: 0x0A1017, alpha: 0.88), location: 0.68),
                        .init(color: Color(hex: 0x0A1017, alpha: 0.96), location: 1.00)
                    ],
                    startPoint: UnitPoint(x: 0.0, y: 0.34),
                    endPoint: UnitPoint(x: 1.0, y: 0.66)
                )
                .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
        .onAppear {
            backgroundImage = Self.loadBackgroundImage()
        }
    }

    /// Priority:
    /// 1. App Bundle Resources/background.png (or .jpg/.jpeg)
    /// 2. ~/Library/Application Support/Val-Wine/background.png (or .jpg/.jpeg)
    static func loadBackgroundImage() -> NSImage? {
        let names = ["background.png", "background.jpg", "background.jpeg"]
        var searchDirs: [URL] = []

        if let resourceURL = Bundle.main.resourceURL {
            searchDirs.append(resourceURL)
        }
        let activePaths = ContainerPaths()
        if activePaths.isStorageAccessible {
            searchDirs.append(activePaths.rootURL)
        }
        let defaultRoot = StorageLocationStore.defaultRootURL()
        if defaultRoot.path != activePaths.rootURL.path {
            searchDirs.append(defaultRoot)
        }

        let fm = FileManager.default
        for dir in searchDirs {
            for name in names {
                let candidate = dir.appendingPathComponent(name)
                if fm.fileExists(atPath: candidate.path),
                   let image = NSImage(contentsOf: candidate) {
                    return image
                }
            }
        }
        return nil
    }
}

/// High-fidelity vector fallback matching Style C prototype when no custom background image is present
private struct TacticalFallbackPoster: View {
    let size: CGSize

    var body: some View {
        ZStack {
            // Base deep tactical indigo-dark gradient
            LinearGradient(
                stops: [
                    .init(color: Color(hex: 0x0B131C), location: 0.0),
                    .init(color: Color(hex: 0x152130), location: 0.48),
                    .init(color: Color(hex: 0x1E1522), location: 1.0)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Crimson tactical spotlight (72%, 32%)
            RadialGradient(
                stops: [
                    .init(color: Color(hex: 0xFF4655, alpha: 0.36), location: 0.0),
                    .init(color: Color(hex: 0xFF4655, alpha: 0.06), location: 0.38),
                    .init(color: .clear, location: 0.65)
                ],
                center: UnitPoint(x: 0.72, y: 0.32),
                startRadius: 10,
                endRadius: max(size.width, size.height) * 0.62
            )

            // Subtle teal tactical rim glow (22%, 76%)
            RadialGradient(
                stops: [
                    .init(color: Color(hex: 0x2DD4BF, alpha: 0.18), location: 0.0),
                    .init(color: .clear, location: 0.55)
                ],
                center: UnitPoint(x: 0.22, y: 0.76),
                startRadius: 10,
                endRadius: max(size.width, size.height) * 0.5
            )

            // Vector tactical layers scaled proportionally from 960x580 design space
            Canvas { context, canvasSize in
                let sx = canvasSize.width / 960.0
                let sy = canvasSize.height / 580.0
                let scale = max(sx, sy)
                let offsetX = (canvasSize.width - 960.0 * scale) * 0.5
                let offsetY = (canvasSize.height - 580.0 * scale) * 0.5

                func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    CGPoint(x: offsetX + x * scale, y: offsetY + y * scale)
                }

                // 1. Subtle tactical grid lines
                var gridPath = Path()
                for x in [160.0, 360.0, 560.0, 760.0] {
                    gridPath.move(to: pt(x, 0))
                    gridPath.addLine(to: pt(x, 580))
                }
                for y in [145.0, 290.0, 435.0] {
                    gridPath.move(to: pt(0, y))
                    gridPath.addLine(to: pt(960, y))
                }
                context.stroke(gridPath, with: .color(.white.opacity(0.045)), lineWidth: 1)

                // 2. Large subtle background watermark
                let watermark = Text("VALORANT")
                    .font(.system(size: 148 * scale, weight: .black, design: .default))
                    .tracking(14 * scale)
                    .foregroundColor(.white.opacity(0.04))
                context.draw(watermark, at: pt(58, 120), anchor: .topLeading)

                // 3. Diagonal crimson light slashes
                var mainSlash = Path()
                mainSlash.move(to: pt(560, 0))
                mainSlash.addLine(to: pt(710, 0))
                mainSlash.addLine(to: pt(450, 580))
                mainSlash.addLine(to: pt(300, 580))
                mainSlash.closeSubpath()
                context.fill(
                    mainSlash,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(hex: 0xFF4655, alpha: 0.72),
                            Color(hex: 0xFF4655, alpha: 0.02)
                        ]),
                        startPoint: pt(560, 0),
                        endPoint: pt(300, 580)
                    )
                )

                var thinSlash = Path()
                thinSlash.move(to: pt(725, 0))
                thinSlash.addLine(to: pt(742, 0))
                thinSlash.addLine(to: pt(482, 580))
                thinSlash.addLine(to: pt(465, 580))
                thinSlash.closeSubpath()
                context.fill(thinSlash, with: .color(Color(hex: 0xFF4655, alpha: 0.32)))

                // 4. Stylized agent silhouette (translated by 215, 58 in 960x580 space)
                func ap(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    pt(215 + x, 58 + y)
                }

                var agentPath = Path()
                agentPath.move(to: ap(185, 36))
                agentPath.addCurve(to: ap(236, 92), control1: ap(215, 36), control2: ap(238, 58))
                agentPath.addCurve(to: ap(218, 138), control1: ap(235, 112), control2: ap(224, 126))
                agentPath.addLine(to: ap(272, 175))
                agentPath.addLine(to: ap(318, 310))
                agentPath.addLine(to: ap(265, 335))
                agentPath.addLine(to: ap(245, 252))
                agentPath.addLine(to: ap(252, 520))
                agentPath.addLine(to: ap(108, 520))
                agentPath.addLine(to: ap(118, 266))
                agentPath.addLine(to: ap(76, 342))
                agentPath.addLine(to: ap(34, 312))
                agentPath.addLine(to: ap(94, 168))
                agentPath.addLine(to: ap(150, 136))
                agentPath.addCurve(to: ap(138, 84), control1: ap(140, 120), control2: ap(136, 102))
                agentPath.addCurve(to: ap(185, 36), control1: ap(142, 54), control2: ap(162, 36))
                agentPath.closeSubpath()

                context.fill(
                    agentPath,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(hex: 0x223247),
                            Color(hex: 0x141E2B),
                            Color(hex: 0x0B1118)
                        ]),
                        startPoint: ap(34, 36),
                        endPoint: ap(318, 520)
                    )
                )
                context.stroke(
                    agentPath,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(hex: 0xFF4655, alpha: 0.90),
                            Color(hex: 0x38BDF8, alpha: 0.30)
                        ]),
                        startPoint: ap(180, 36),
                        endPoint: ap(180, 520)
                    ),
                    lineWidth: 2 * scale
                )

                // Tactical visor highlight
                var visor = Path()
                visor.move(to: ap(154, 84))
                visor.addLine(to: ap(222, 78))
                visor.addLine(to: ap(216, 94))
                visor.addLine(to: ap(150, 98))
                visor.closeSubpath()
                context.fill(visor, with: .color(Color(hex: 0xFF4655, alpha: 0.92)))

                // Shoulder armor accent lines
                var shoulders = Path()
                shoulders.move(to: ap(98, 176))
                shoulders.addLine(to: ap(154, 154))
                shoulders.move(to: ap(218, 154))
                shoulders.addLine(to: ap(268, 182))
                context.stroke(shoulders, with: .color(Color(hex: 0xFF4655, alpha: 0.75)), lineWidth: 3 * scale)

                // 5. Geometric V tactical emblem (top-right subtle mark)
                func vp(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    pt(790 + x, 88 + y)
                }
                var vLeft = Path()
                vLeft.move(to: vp(0, 0))
                vLeft.addLine(to: vp(32, 0))
                vLeft.addLine(to: vp(82, 66))
                vLeft.addLine(to: vp(82, 92))
                vLeft.closeSubpath()
                context.fill(vLeft, with: .color(Color(hex: 0xECE8E1, alpha: 0.20)))

                var vRight = Path()
                vRight.move(to: vp(114, 0))
                vRight.addLine(to: vp(82, 0))
                vRight.addLine(to: vp(56, 34))
                vRight.addLine(to: vp(72, 54))
                vRight.closeSubpath()
                context.fill(vRight, with: .color(Color(hex: 0xFF4655, alpha: 0.22)))
            }
        }
    }
}

// MARK: - Color Hex Helper

extension Color {
    static let valRed = Color(hex: 0xFF4655)
    static let valRedHover = Color(hex: 0xFF5C6A)
    static let valDark = Color(hex: 0x0F1923)
    static let valDarker = Color(hex: 0x0A1017)
    static let valCream = Color(hex: 0xECE8E1)

    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}
