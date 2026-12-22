import SwiftUI
import SriVibeCore

enum RemoteLayoutRegistry {
    static let appleSiriRemoteA2854 = "apple-siri-remote-a2854"

    static func supports(_ layoutID: String?) -> Bool {
        layoutID == appleSiriRemoteA2854 || layoutID == RemoteAdapterRegistry.mircID
    }
}

struct InteractiveRemoteLayout: View {
    @ObservedObject var model: AppModel
    let profile: AppProfile
    @Binding var selectedButton: RemoteButton
    @State private var layoutWidth: CGFloat = 0

    private var language: AppLanguage { model.language }

    var body: some View {
        let remoteWidth = min(max(210, layoutWidth * 0.30), 320)
        let scale = remoteWidth / 210
        let remoteHeight = 520 * scale
        HStack(alignment: .top, spacing: max(24, layoutWidth * 0.035)) {
            remoteBody
                .frame(width: 210, height: 520)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: remoteWidth, height: remoteHeight, alignment: .topLeading)
            annotations
                .frame(minWidth: 300, maxWidth: .infinity, alignment: .leading)
                .frame(height: remoteHeight, alignment: .topLeading)
        }
        .padding(32)
        .frame(maxWidth: .infinity, minHeight: 620, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { layoutWidth = $0 }
    }

    @ViewBuilder
    private var remoteBody: some View {
        if model.isMIRC { mircRemote } else { remote }
    }

    /// Vector proportions follow the supplied Xiaomi front-view reference:
    /// 130 × 520 body, circular D-pad, and two columns of lower controls.
    private var mircRemote: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(LinearGradient(stops: [
                    .init(color: Color(white: 0.52), location: 0),
                    .init(color: Color(white: 0.92), location: 0.035),
                    .init(color: Color(white: 0.73), location: 0.09),
                    .init(color: Color(white: 0.68), location: 0.55),
                    .init(color: Color(white: 0.61), location: 0.93),
                    .init(color: Color(white: 0.39), location: 0.975),
                    .init(color: Color(white: 0.72), location: 1)
                ], startPoint: .leading, endPoint: .trailing))
                .frame(width: 122, height: 488)
                .overlay(RoundedRectangle(cornerRadius: 1.5).stroke(.black.opacity(0.3), lineWidth: 0.7))
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                .position(x: 105, y: 260)

            roundKey(.power, icon: "power", x: 76, y: 50, size: 32, ink: .red)
            roundKey(.voice, icon: "mic", x: 135, y: 50, size: 32)

            Circle()
                .fill(LinearGradient(colors: [Color(white: 0.11), Color(white: 0.18)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 102, height: 102)
                .overlay(Circle().stroke(.black.opacity(0.8), lineWidth: 0.8))
                .position(x: 105, y: 130)
            ringDirection(.up, angle: -90)
            ringDirection(.right, angle: 0)
            ringDirection(.down, angle: 90)
            ringDirection(.left, angle: 180)
            // The centre is an unlabelled physical OK button in the reference.
            roundKey(.center, icon: nil, x: 105, y: 130, size: 53)

            roundKey(.back, icon: "chevron.left", x: 80, y: 208, size: 39)
            roundKey(.home, icon: "house", x: 80, y: 253, size: 39)
            roundKey(.menu, icon: "line.3.horizontal", x: 80, y: 299, size: 39)

            Capsule()
                .fill(Color(white: 0.12))
                .frame(width: 40, height: 85)
                .overlay(Capsule().stroke(.black.opacity(0.6), lineWidth: 0.7))
                .position(x: 131, y: 230.5)
            roundKey(.volumeUp, icon: "plus", x: 131, y: 208, size: 38)
            roundKey(.volumeDown, icon: "minus", x: 131, y: 253, size: 38)
            roundKey(.tv, icon: "tv", x: 131, y: 299, size: 39)

            Text("N")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(Color(white: 0.31))
                .overlay(RoundedRectangle(cornerRadius: 1).stroke(Color(white: 0.35), lineWidth: 0.65).frame(width: 8, height: 10))
                .position(x: 105, y: 381)
                .accessibilityHidden(true)
            Text("xiaomi")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .tracking(0.35)
                .foregroundStyle(Color(white: 0.19))
                .position(x: 105, y: 465)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Xiaomi MIRC")
    }

    private func roundKey(_ button: RemoteButton, icon: String?, x: CGFloat, y: CGFloat,
                         size: CGFloat, ink: Color = Color(white: 0.75)) -> some View {
        Button { selectedButton = button } label: {
            ZStack {
                Circle()
                    .fill(button == selectedButton ? Color.accentColor : Color(white: 0.14))
                Circle()
                    .fill(LinearGradient(colors: [.white.opacity(0.06), .clear, .black.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing))
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: size * 0.30, weight: .regular))
                        .foregroundStyle(button == selectedButton ? .white : ink)
                }
            }
            .frame(width: size, height: size)
            .overlay(Circle().stroke(Color(white: 0.05), lineWidth: 0.8))
            .overlay(Circle().stroke(.white.opacity(0.15), lineWidth: 0.6).padding(-1))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .position(x: x, y: y)
        .accessibilityLabel(button.title(language))
        .help(summary(for: button))
    }

    private func ringDirection(_ button: RemoteButton, angle: Double, y: CGFloat = 130,
                               diameter: CGFloat = 102, innerRatio: CGFloat = 0.55,
                               dotSize: CGFloat = 2, dotOpacity: Double = 0.18) -> some View {
        let sector = RemoteDirectionSector(angle: angle, innerRatio: innerRatio)
        return Button { selectedButton = button } label: {
            ZStack {
                sector.fill(button == selectedButton ? Color.accentColor : .clear)
                Circle()
                    .fill(button == selectedButton ? .white.opacity(0.9) : .white.opacity(dotOpacity))
                    .frame(width: dotSize, height: dotSize)
                    .offset(x: cos(angle * .pi / 180) * diameter * 0.435, y: sin(angle * .pi / 180) * diameter * 0.435)
            }
            .frame(width: diameter, height: diameter)
            .contentShape(sector)
        }
        .buttonStyle(.plain)
        .position(x: 105, y: y)
        .accessibilityLabel(button.title(language))
        .help(summary(for: button))
    }

    /// Matches the reference's 344 × 1334 aluminium face and control centres.
    private var remote: some View {
        ZStack {
            // Siri lives on the narrow right edge, rather than on the front.
            Button { selectedButton = .siri } label: {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(selectedButton == .siri ? Color.accentColor : Color(white: 0.76))
                    .frame(width: 4, height: 53)
                    .overlay(RoundedRectangle(cornerRadius: 1.5).stroke(.black.opacity(0.17), lineWidth: 0.6))
                    .frame(width: 24, height: 62)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .position(x: 169, y: 118)
            .accessibilityLabel("Siri")
            .help(summary(for: .siri))

            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(LinearGradient(stops: [
                    .init(color: Color(white: 0.85), location: 0),
                    .init(color: Color(white: 0.88), location: 0.35),
                    .init(color: Color(white: 0.75), location: 1)
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 126, height: 488)
                .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(.black.opacity(0.15), lineWidth: 0.65))
                .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
                .position(x: 105, y: 260)
                .allowsHitTesting(false)

            Capsule()
                .fill(Color(white: 0.08))
                .frame(width: 7.5, height: 2.6)
                .overlay(Capsule().stroke(.white.opacity(0.35), lineWidth: 0.5).padding(-0.6))
                .position(x: 105, y: 41)
                .accessibilityHidden(true)
            // The physical power key is shown for fidelity. Its Bluetooth input
            // has not been verified for the Apple adapter, so it stays disabled.
            Button {} label: {
                Image(systemName: "power")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Color(white: 0.12))
                    .frame(width: 22, height: 22)
                    .overlay(Circle().stroke(Color(white: 0.28), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .disabled(true)
            .position(x: 143, y: 41)
            .accessibilityLabel(language == .chinese ? "电源键，尚未标定" : "Power key, not calibrated")
            .help(language == .chinese ? "电源键尚未标定蓝牙输入" : "Power Bluetooth input has not been calibrated")

            Circle()
                .fill(LinearGradient(stops: [
                    .init(color: Color(white: 0.26), location: 0),
                    .init(color: Color(white: 0.08), location: 0.24),
                    .init(color: Color(white: 0.16), location: 0.7),
                    .init(color: Color(white: 0.08), location: 1)
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 112, height: 112)
                .overlay(Circle().stroke(.black.opacity(0.8), lineWidth: 0.6))
                .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 0.5).padding(-0.5))
                .position(x: 105, y: 118)
            ringDirection(.up, angle: -90, y: 118, diameter: 112, innerRatio: 0.59, dotSize: 2.5, dotOpacity: 0.8)
            ringDirection(.right, angle: 0, y: 118, diameter: 112, innerRatio: 0.59, dotSize: 2.5, dotOpacity: 0.8)
            ringDirection(.down, angle: 90, y: 118, diameter: 112, innerRatio: 0.59, dotSize: 2.5, dotOpacity: 0.8)
            ringDirection(.left, angle: 180, y: 118, diameter: 112, innerRatio: 0.59, dotSize: 2.5, dotOpacity: 0.8)
            roundKey(.center, icon: nil, x: 105, y: 118, size: 64)

            roundKey(.back, icon: "chevron.left", x: 78, y: 200, size: 44)
            roundKey(.tv, icon: "tv", x: 132, y: 200, size: 44)
            roundKey(.playPause, icon: "playpause", x: 78, y: 253, size: 44)
            roundKey(.mute, icon: "speaker.slash", x: 78, y: 306, size: 44)

            VStack(spacing: 0) {
                siriVolumeButton(.volumeUp, icon: "plus")
                siriVolumeButton(.volumeDown, icon: "minus")
            }
            .background(Color(white: 0.12))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(.black.opacity(0.85), lineWidth: 0.7))
            .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.5).padding(-0.7))
            .position(x: 132, y: 279.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Apple Siri Remote")
    }

    private func siriVolumeButton(_ button: RemoteButton, icon: String) -> some View {
        Button { selectedButton = button } label: {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(button == selectedButton ? .white : Color(white: 0.8))
                .frame(width: 44, height: 49)
                .background(button == selectedButton ? Color.accentColor : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(button.title(language))
        .help(summary(for: button))
    }

    private var annotations: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(selectedButton.title(language)).font(.title3.weight(.semibold))
            MappingPickerRow(model: model, profile: profile, button: selectedButton)
            if model.isMIRC {
                Text(language == .chinese ? "布局为按键示意。此型号已内置实测按键映射；可通过“学习按键”重新校准。" : "Schematic layout. Verified key assignments are built in; use Learn key to recalibrate.")
                    .font(.caption).foregroundStyle(.secondary)
                Text(model.runtimeMessage).font(.caption).textSelection(.enabled)
            }
            Divider().padding(.vertical, 2)
            Text(language == .chinese ? "按键图例" : "Button legend")
                .font(.headline)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(model.supportedButtons, id: \.self) { button in
                            Button { selectedButton = button } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: button.icon).frame(width: 16)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(button.title(language)).fontWeight(button == selectedButton ? .semibold : .regular)
                                        Text(summary(for: button)).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(7)
                                .background(button == selectedButton ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .id(button)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: selectedButton) { _, button in
                    withAnimation { proxy.scrollTo(button, anchor: .center) }
                }
            }
        }
    }

    private func summary(for button: RemoteButton) -> String {
        let tap = model.configuredAction(for: button, gesture: .tap, profile: profile)
        let doubleTap = model.configuredAction(for: button, gesture: .doubleTap, profile: profile)
        let hold = model.configuredAction(for: button, gesture: .hold, profile: profile)
        let tapLabel = actionTitle(tap)
        let doubleTapLabel = actionTitle(doubleTap)
        let holdLabel = actionTitle(hold)
        return language == .chinese ? "轻按：\(tapLabel) · 双击：\(doubleTapLabel) · 长按：\(holdLabel)" : "Tap: \(tapLabel) · Double tap: \(doubleTapLabel) · Hold: \(holdLabel)"
    }

    private func actionTitle(_ action: RemoteAction) -> String {
        guard action == .launchSelectedApplication else { return action.title(language) }
        return language == .chinese ? "启动 \(model.tvApplicationName)" : "Launch \(model.tvApplicationName)"
    }
}

struct MappingPickerRow: View {
    @ObservedObject var model: AppModel
    let profile: AppProfile
    let button: RemoteButton

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                picker(language == .chinese ? "轻按" : "Tap", .tap)
                picker(language == .chinese ? "双击" : "Double tap", .doubleTap)
                picker(language == .chinese ? "长按" : "Hold", .hold)
            }
            if model.isMIRC {
                HStack {
                    Text(model.isCalibrated(button) ? (language == .chinese ? "已识别" : "Recognized") : (language == .chinese ? "尚未学习" : "Not learned"))
                        .font(.caption).foregroundStyle(.secondary)
                    Button(language == .chinese ? "学习按键" : "Learn key") { model.learnButton(button) }
                        .disabled(!model.remoteIsListening || model.learningButton != nil)
                    if model.learningButton == button {
                        Text(language == .chinese ? "请按一下实体键…" : "Press the physical key…").font(.caption)
                        Button(language == .chinese ? "取消" : "Cancel") { model.cancelLearning() }
                    }
                }
            }
        }
    }

    private var language: AppLanguage { model.language }

    private func picker(_ label: String, _ gesture: ButtonGesture) -> some View {
        Picker(label, selection: Binding(
            get: { model.configuredAction(for: button, gesture: gesture, profile: profile) },
            set: { model.setAction($0, for: button, gesture: gesture, profile: profile) }
        )) {
            ForEach(AppConfiguration.allowedActions(for: profile), id: \.self) { action in
                Text(action == .launchSelectedApplication ? (language == .chinese ? "启动 \(model.tvApplicationName)" : "Launch \(model.tvApplicationName)") : action.title(language)).tag(action)
            }
        }
    }
}

extension RemoteButton {
    var icon: String {
        switch self {
        case .up: "chevron.up"; case .down: "chevron.down"; case .left, .back: "chevron.left"; case .right: "chevron.right"
        case .center: "circle.fill"; case .tv: "tv"; case .playPause: "playpause.fill"; case .mute: "speaker.slash.fill"; case .volumeUp: "plus"; case .volumeDown: "minus"; case .siri: "waveform"; case .voice: "mic.fill"; case .home: "house.fill"; case .menu: "line.3.horizontal"; case .power: "power"
        }
    }
}

/// A true annular hit area: four directions share one ring without covering OK.
private struct RemoteDirectionSector: Shape {
    let angle: Double
    var innerRatio: CGFloat = 0.55

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * innerRatio
        let start = Angle.degrees(angle - 45)
        let end = Angle.degrees(angle + 45)
        var path = Path()
        path.addArc(center: center, radius: outer, startAngle: start, endAngle: end, clockwise: false)
        path.addArc(center: center, radius: inner, startAngle: end, endAngle: start, clockwise: true)
        path.closeSubpath()
        return path
    }
}
