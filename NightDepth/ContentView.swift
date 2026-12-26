import MetalKit
import SwiftUI

struct ContentView: View {
    @StateObject private var model = NightModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsControls = true

    private var tint: Color { model.mode.tint }
    private var isRunning: Bool { model.status == .running }

    var body: some View {
        ZStack {
            picture
                .ignoresSafeArea()

            if !isRunning {
                StatusMessage(status: model.status, tint: tint)
            }

            VStack(spacing: 0) {
                topBar
                Spacer()
                if showsControls {
                    Group {
                        if model.showsAdjustments {
                            adjustments
                        } else {
                            controls
                        }
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 12)
        }
        .background(Color.black.ignoresSafeArea())
        .tint(tint)
        .statusBarHidden()
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .animation(.easeInOut(duration: 0.25), value: model.mode)
        .sensoryFeedback(.selection, trigger: model.mode)
        .onAppear { model.start() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.start()
            case .background: model.stop()
            default: break
            }
        }
    }

    // MARK: Picture

    private var picture: some View {
        ZStack {
            Color.black
            if let renderer = model.renderer {
                MetalPicture(view: renderer.view)
                    .opacity(isRunning ? 1 : 0)
                    .animation(.easeIn(duration: 0.6), value: isRunning)
            }
            if isRunning {
                reticle
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.toggleWholePicture() }
        .onTapGesture { toggleControls() }
        .gesture(
            MagnifyGesture()
                .onChanged { model.pinch($0.magnification) }
                .onEnded { _ in model.endPinch() }
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("LiDAR view")
        .accessibilityAction(named: showsControls ? "Hide controls" : "Show controls") { toggleControls() }
    }

    private func toggleControls() {
        withAnimation(.snappy) { showsControls.toggle() }
    }

    private var reticle: some View {
        ZStack {
            ReticleShape()
                .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .frame(width: 58, height: 58)
            Circle()
                .fill(tint)
                .frame(width: 4, height: 4)
        }
        .shadow(color: .black.opacity(0.6), radius: 3)
        .overlay(alignment: .top) {
            Text(model.centerDistance.map(NightModel.format) ?? "Out of range")
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(.black.opacity(0.62), in: Capsule())
                .fixedSize()
                .offset(y: 70)
        }
    }

    // MARK: Controls

    private var topBar: some View {
        ZStack {
            if let notice = model.notice {
                Text(notice)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .floating(in: Capsule(), tint: tint, plain: model.mode == .red)
                    .padding(.horizontal, showsControls ? 54 : 0)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if showsControls && isRunning {
                HStack {
                    Button {
                        withAnimation(.snappy) { model.showsAdjustments.toggle() }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(tint)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .floating(in: Circle(), tint: tint, plain: model.mode == .red)
                    .accessibilityLabel(model.showsAdjustments ? "Close adjustments" : "Adjust the picture")
                    Spacer()
                    Button {
                        model.toggleWholePicture()
                    } label: {
                        Image(systemName: model.showsWholePicture
                              ? "arrow.up.left.and.arrow.down.right"
                              : "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(tint)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .floating(in: Circle(), tint: tint, plain: model.mode == .red)
                    .accessibilityLabel(model.showsWholePicture ? "Fill the screen" : "Show the whole picture")
                }
                .transition(.opacity)
            }
        }
        .frame(minHeight: 44)
        .padding(.top, 6)
    }

    private var controls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                ForEach(VisionMode.allCases) { mode in
                    lookButton(mode)
                }
            }

            HStack(spacing: 12) {
                Text("Range")
                    .foregroundStyle(tint.opacity(0.75))
                TintedSlider(title: "Range", value: $model.range, limits: 1...8, step: 0.5,
                             tint: tint, describe: NightModel.format)
                Text(NightModel.format(model.range))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .frame(minWidth: 56, alignment: .trailing)
            }
            .font(.system(.subheadline, design: .rounded).weight(.medium))
            .padding(.horizontal, 6)

            HStack {
                toggle("Camera", icon: "camera.fill", isOn: $model.usesCamera)
                Spacer()
                shutter
                Spacer()
                toggle("Buzz", icon: "iphone.radiowaves.left.and.right", isOn: $model.buzzes)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .floating(in: RoundedRectangle(cornerRadius: 34, style: .continuous), tint: tint, plain: model.mode == .red)
        .disabled(!isRunning)
    }

    /// Sits low and leaves most of the picture visible, so changes show as you drag.
    private var adjustments: some View {
        VStack(spacing: 2) {
            HStack {
                Button("Reset") {
                    withAnimation(.snappy) { model.tuning = Tuning() }
                }
                .disabled(model.tuning == Tuning())
                .opacity(model.tuning == Tuning() ? 0.4 : 1)
                Spacer()
                Text("Adjust")
                    .fontWeight(.bold)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") {
                    withAnimation(.snappy) { model.showsAdjustments = false }
                }
            }
            .buttonStyle(AdjustButtonStyle())
            .font(.system(.body, design: .rounded).weight(.medium))

            ForEach(Tuning.dials) { dial in
                // Red has only one color, so the Color slider can't change it.
                let unused = dial.path == \Tuning.color && model.mode == .red
                HStack(spacing: 10) {
                    Text(dial.title)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: 92, alignment: .leading)
                    TintedSlider(title: dial.title, value: $model.tuning[dynamicMember: dial.path],
                                 limits: 0...1, step: 0.01, tint: tint, standard: 0.5,
                                 describe: { "\(Int(($0 * 100).rounded()))" })
                    Text("\(Int((model.tuning[keyPath: dial.path] * 100).rounded()))")
                        .monospacedDigit()
                        .frame(width: 34, alignment: .trailing)
                        .accessibilityHidden(true)
                }
                .disabled(unused)
                .opacity(unused ? 0.35 : 1)
            }
            .font(.system(.subheadline, design: .rounded).weight(.medium))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .floating(in: RoundedRectangle(cornerRadius: 34, style: .continuous), tint: tint, plain: model.mode == .red)
        .disabled(!isRunning)
    }

    private func lookButton(_ mode: VisionMode) -> some View {
        let selected = model.mode == mode
        return Button {
            model.mode = mode
        } label: {
            VStack(spacing: 6) {
                Circle()
                    .fill(LinearGradient(colors: mode.swatch(redOnly: model.mode == .red),
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 38, height: 38)
                    .padding(4)
                    .overlay {
                        Circle().strokeBorder(selected ? tint : .clear, lineWidth: 2)
                    }
                Text(mode.title)
                    .font(.system(.caption, design: .rounded).weight(selected ? .bold : .medium))
                    .foregroundStyle(tint.opacity(selected ? 1 : 0.7))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var shutter: some View {
        Button {
            model.savePhoto()
        } label: {
            ZStack {
                Circle().strokeBorder(tint, lineWidth: 3)
                Circle().fill(tint).padding(6)
            }
            .frame(width: 68, height: 68)
        }
        .buttonStyle(ShutterStyle())
        .accessibilityLabel("Save picture")
    }

    private func toggle(_ title: String, icon: String, isOn: Binding<Bool>) -> some View {
        let on = isOn.wrappedValue
        return Button {
            isOn.wrappedValue.toggle()
        } label: {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(on ? Color.black : tint)
                    .frame(width: 56, height: 40)
                    .background(on ? tint : tint.opacity(0.14), in: Capsule())
                Text(title)
                    .font(.system(.caption, design: .rounded).weight(.medium))
                    .foregroundStyle(tint.opacity(0.85))
            }
            .frame(width: 80)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(on ? "On" : "Off")
    }
}

// MARK: Look colors

private extension VisionMode {
    /// Controls match the picture. In Red, nothing on screen spoils your night vision.
    var tint: Color {
        switch self {
        case .green: return Color(red: 0.62, green: 0.98, blue: 0.62)
        case .white: return Color(red: 0.93, green: 0.95, blue: 1.0)
        case .red: return Color(red: 0.93, green: 0.13, blue: 0.09)
        case .distance: return Color(red: 1.0, green: 0.80, blue: 0.56)
        case .lines: return Color(red: 0.55, green: 0.98, blue: 0.95)
        }
    }

    func swatch(redOnly: Bool) -> [Color] {
        if redOnly {
            return self == .red
                ? [Color(red: 1, green: 0.12, blue: 0.08), Color(red: 0.45, green: 0, blue: 0)]
                : [Color(red: 0.42, green: 0, blue: 0), Color(red: 0.14, green: 0, blue: 0)]
        }
        switch self {
        case .green:
            return [Color(red: 0.80, green: 1, blue: 0.72), Color(red: 0.16, green: 0.72, blue: 0.32), Color(red: 0.01, green: 0.22, blue: 0.11)]
        case .white:
            return [Color(red: 1, green: 0.99, blue: 0.96), Color(red: 0.55, green: 0.62, blue: 0.72), Color(red: 0.14, green: 0.18, blue: 0.27)]
        case .red:
            return [Color(red: 1, green: 0.16, blue: 0.10), Color(red: 0.36, green: 0, blue: 0)]
        case .distance:
            return [Color(red: 1, green: 0.78, blue: 0.45), Color(red: 0.88, green: 0.28, blue: 0.48), Color(red: 0.24, green: 0.24, blue: 0.64)]
        case .lines:
            return [Color(red: 0.42, green: 1, blue: 0.94), Color(red: 0.10, green: 0.22, blue: 0.42), Color(red: 0.42, green: 0.40, blue: 1)]
        }
    }
}

// MARK: Pieces

private extension View {
    /// Liquid Glass on iOS 26 and later, and a blurred panel before that.
    /// Glass brightens its edges with white, so Red uses a plain dark panel.
    @ViewBuilder
    func floating<S: InsettableShape>(in shape: S, tint: Color, plain: Bool) -> some View {
        if plain {
            background(Color.black.opacity(0.72), in: shape)
                .overlay { shape.strokeBorder(tint.opacity(0.28), lineWidth: 1).allowsHitTesting(false) }
        } else if #available(iOS 26.0, *) {
            glassEffect(.regular.tint(.black.opacity(0.45)), in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }
}

/// Four short arcs around the center point.
private struct ReticleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for quarter in 0..<4 {
            let middle = Double(quarter) * 90 + 45
            let radius = rect.width / 2
            let start = Angle.degrees(middle - 22)
            // Lift the pen first, or the arcs get joined by straight lines.
            path.move(to: CGPoint(x: rect.midX + radius * cos(start.radians),
                                  y: rect.midY + radius * sin(start.radians)))
            path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: radius,
                        startAngle: start, endAngle: .degrees(middle + 22), clockwise: false)
        }
        return path
    }
}

/// A slider whose knob matches the look. The system knob is always white, which is too bright for Red.
private struct TintedSlider: View {
    let title: String
    @Binding var value: Float
    let limits: ClosedRange<Float>
    let step: Float
    let tint: Color
    /// Marks the standard setting, and clicks when the knob passes it.
    var standard: Float?
    let describe: (Float) -> String
    private let knob: CGFloat = 26

    private func position(_ value: Float) -> CGFloat {
        CGFloat((value - limits.lowerBound) / (limits.upperBound - limits.lowerBound))
    }

    var body: some View {
        GeometryReader { area in
            let travel = max(area.size.width - knob, 1)
            let x = position(value) * travel
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.18)).frame(height: 6)
                Capsule().fill(tint.opacity(0.75)).frame(width: x + knob / 2, height: 6)
                if let standard {
                    Capsule().fill(tint.opacity(0.5)).frame(width: 2, height: 16)
                        .offset(x: position(standard) * travel + knob / 2 - 1)
                }
                Circle().fill(tint).frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    let part = Float(min(max((drag.location.x - knob / 2) / travel, 0), 1))
                    let raw = limits.lowerBound + part * (limits.upperBound - limits.lowerBound)
                    var stepped = (raw / step).rounded() * step
                    // Makes the standard setting easy to land on.
                    if let standard, abs(position(raw) - position(standard)) < 0.03 { stepped = standard }
                    if stepped != value { value = stepped }
                }
            )
        }
        .frame(minHeight: 40, maxHeight: 44)
        .sensoryFeedback(.selection, trigger: value) { _, new in
            standard == nil || new == standard
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(describe(value))
        .accessibilityAdjustableAction { direction in
            let jump = max(step, (limits.upperBound - limits.lowerBound) / 14)
            switch direction {
            case .increment: value = min(value + jump, limits.upperBound)
            case .decrement: value = max(value - jump, limits.lowerBound)
            @unknown default: break
            }
        }
    }
}

private struct AdjustButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 56, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

private struct ShutterStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

private struct MetalPicture: UIViewRepresentable {
    let view: MTKView
    func makeUIView(context: Context) -> MTKView {
        // SwiftUI handles the taps and pinches.
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ uiView: MTKView, context: Context) {}
}

private struct StatusMessage: View {
    let status: DepthCamera.Status
    let tint: Color

    var body: some View {
        VStack(spacing: 14) {
            switch status {
            case .starting, .running:
                ProgressView()
            case .needsPermission:
                message("Camera access is off", "The LiDAR Scanner is part of the camera, so the app needs camera access to see.")
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
            case .noLidar:
                message("No LiDAR Scanner found", "This app needs an iPhone Pro or Pro Max, 12 Pro or newer.")
            case .failed(let reason):
                message("The scanner didn't start", reason)
            }
        }
        .padding(28)
    }

    private func message(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.headline).foregroundStyle(tint)
            Text(detail).font(.subheadline).foregroundStyle(tint.opacity(0.8))
        }
        .multilineTextAlignment(.center)
    }
}
