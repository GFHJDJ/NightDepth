import MetalKit
import SwiftUI

struct ContentView: View {
    @StateObject private var model = NightModel()
    @Environment(\.scenePhase) private var scenePhase

    /// Controls match the picture. In Red mode nothing on screen spoils your night vision.
    private var tint: Color {
        switch model.mode {
        case .green: return Color(red: 0.42, green: 0.95, blue: 0.47)
        case .white: return Color(red: 0.85, green: 0.93, blue: 1.0)
        case .red: return Color(red: 0.92, green: 0.16, blue: 0.12)
        case .distance: return Color(red: 1.0, green: 0.78, blue: 0.30)
        case .lines: return Color(red: 0.50, green: 0.92, blue: 1.0)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            viewfinder
            controls
                .frame(maxHeight: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .tint(tint)
        .statusBarHidden()
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .onAppear { model.start() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.start()
            case .background: model.stop()
            default: break
            }
        }
    }

    private var viewfinder: some View {
        ZStack {
            Color.black
            if let renderer = model.renderer {
                MetalPicture(view: renderer.view)
            }
            if model.status == .running {
                crosshair
            } else {
                StatusMessage(status: model.status, tint: tint)
            }
            if let notice = model.notice {
                Text(notice)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.75), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 14)
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipped()
    }

    private var crosshair: some View {
        VStack(spacing: 8) {
            Circle()
                .strokeBorder(tint, lineWidth: 1.5)
                .frame(width: 22, height: 22)
            Text(model.centerDistance.map(NightModel.format) ?? "Out of range")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.black.opacity(0.55), in: Capsule())
        }
        // Keeps the circle, not the label, on the exact center.
        .alignmentGuide(VerticalAlignment.center) { $0[VerticalAlignment.top] + 11 }
        .accessibilityElement(children: .combine)
    }

    private var controls: some View {
        VStack(spacing: 14) {
            HStack(spacing: 4) {
                ForEach(VisionMode.allCases) { mode in
                    modeButton(mode)
                }
            }

            HStack(spacing: 12) {
                Text("Range")
                    .foregroundStyle(tint.opacity(0.75))
                Slider(value: $model.range, in: 1...8, step: 0.5)
                    .accessibilityLabel("Range")
                    .accessibilityValue(NightModel.format(model.range))
                Text(NightModel.format(model.range))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .frame(minWidth: 58, alignment: .trailing)
            }
            .font(.subheadline)

            HStack {
                toggle("Camera", icon: "camera", isOn: $model.usesCamera)
                Spacer()
                shutter
                Spacer()
                toggle("Buzz", icon: "iphone.radiowaves.left.and.right", isOn: $model.buzzes)
            }
        }
        .padding(.horizontal, 18)
    }

    private func modeButton(_ mode: VisionMode) -> some View {
        let selected = model.mode == mode
        return Button {
            model.mode = mode
        } label: {
            Text(mode.title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(selected ? Color.black : tint.opacity(0.8))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? tint : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var shutter: some View {
        Button {
            model.savePhoto()
        } label: {
            ZStack {
                Circle().strokeBorder(tint, lineWidth: 3)
                Circle().fill(tint).padding(7)
            }
            .frame(width: 66, height: 66)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Save picture")
        .disabled(model.status != .running)
        .opacity(model.status == .running ? 1 : 0.35)
    }

    private func toggle(_ title: String, icon: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 48, height: 40)
                    .background(isOn.wrappedValue ? tint : tint.opacity(0.14), in: Capsule())
                    .foregroundStyle(isOn.wrappedValue ? Color.black : tint)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(tint.opacity(0.85))
            }
            .frame(width: 76)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn.wrappedValue ? "On" : "Off")
    }
}

private struct MetalPicture: UIViewRepresentable {
    let view: MTKView
    func makeUIView(context: Context) -> MTKView { view }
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
