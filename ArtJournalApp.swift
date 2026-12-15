import SwiftUI
import UIKit

// MARK: - 让浅色 / 深色真正作用到整个窗口（连系统控件和 sheet 一起）

struct WindowStyleSetter: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> UIView {
        let v = UIView(frame: .zero)
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            guard let window = uiView.window ?? keyWindow() else { return }
            if window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
        }
    }

    private func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }
}

// MARK: - 撤销手势：摇一摇 / 双指轻点

final class UndoGestureController: UIViewController, UIGestureRecognizerDelegate {
    var onUndo: (() -> Void)?
    private var tapInstalled = false

    override var canBecomeFirstResponder: Bool { true }

    override func loadView() {
        let v = UIView(frame: .zero)
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        view = v
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        installTwoFingerTap()
    }

    private func installTwoFingerTap() {
        guard !tapInstalled, let window = view.window else { return }
        tapInstalled = true
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.numberOfTouchesRequired = 2
        tap.numberOfTapsRequired = 1
        tap.cancelsTouchesInView = false
        tap.delegate = self
        window.addGestureRecognizer(tap)
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        Haptics.select()
        onUndo?()
    }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake {
            Haptics.select()
            onUndo?()
        } else {
            super.motionEnded(motion, with: event)
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

struct UndoGestureBridge: UIViewControllerRepresentable {
    let onUndo: () -> Void

    func makeUIViewController(context: Context) -> UndoGestureController {
        let vc = UndoGestureController()
        vc.onUndo = onUndo
        return vc
    }

    func updateUIViewController(_ vc: UndoGestureController, context: Context) {
        vc.onUndo = onUndo
    }
}

// MARK: - App

@main
struct ArtJournalApp: App {
    @StateObject private var store = JournalStore()
    @StateObject private var cloudSync = CloudSyncManager()
    var body: some Scene {
        WindowGroup {
            MainView()
                .environmentObject(store)
                .environmentObject(cloudSync)
        }
    }
}

// MARK: - MainView

struct MainView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.colorScheme) private var systemScheme
    @State private var tab = 0
    @State private var keyboardUp = false
    @State private var safeBottom: CGFloat = 34
    @State private var safeTop: CGFloat = 50
    @State private var showSettings = false
    @State private var unlocked = false
    @AppStorage("studio.lock.enabled") private var lockEnabled = false
    @AppStorage("studio.appearance") private var appearance = "dark"
    @AppStorage("studio.logo.selected") private var selectedLogoID = "logo-one"
    @State private var appIconSwitchError: String? = nil
    @Namespace private var pill

    /// 深色 / 浅色 / 跟随系统
    private var preferredScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "system": return nil
        default: return .dark
        }
    }

    // 同时在窗口层面覆写，保证 SwiftUI 之外的控件也跟着变
    private var windowStyle: UIUserInterfaceStyle {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return .unspecified
        }
    }

    /// 实际是不是浅色（跟随系统时要看系统，而不是只看字符串）
    private var isLight: Bool {
        AppTheme.isLight(appearance: appearance, scheme: systemScheme)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            baseBackground.ignoresSafeArea()
                .animation(.easeInOut(duration: 0.4), value: store.currentPage.backgroundImageName)

            ZStack {
                IHORView()
                    .opacity(tab == 0 ? 1 : 0)
                    .allowsHitTesting(tab == 0)
                NAVIView()
                    .opacity(tab == 1 ? 1 : 0)
                    .allowsHitTesting(tab == 1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.3), value: tab)

            if !keyboardUp && !store.uiHidden {
                tabBar
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
            }

            UndoBanner(bottom: max(safeBottom, 20) + 70)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .overlay(alignment: .top) { storageBanner }
        .overlay {
            if lockEnabled && !unlocked {
                StudioLockView(unlocked: $unlocked)
                    .transition(.opacity)
            }
        }
        .background(
            UndoGestureBridge {
                if store.undo != nil { store.performUndo() }
            }
            .frame(width: 0, height: 0)
        )
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: keyboardUp)
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: store.uiHidden)
        .preferredColorScheme(preferredScheme)
        .environment(\.pageLight, isLight)
        .background(WindowStyleSetter(style: windowStyle))
        .sheet(isPresented: $showSettings) {
            StudioSettingsView().environmentObject(store).preferredColorScheme(preferredScheme).environment(\.pageLight, isLight)
        }
        .onChange(of: selectedLogoID) { _, id in
            syncAlternateAppIcon(for: id)
        }
        .alert("无法切换应用图标", isPresented: Binding(
            get: { appIconSwitchError != nil },
            set: { if !$0 { appIconSwitchError = nil } }
        )) {
            Button("确定", role: .cancel) { appIconSwitchError = nil }
        } message: {
            Text(appIconSwitchError ?? "请稍后重试。")
        }
        .onChange(of: tab) { _, t in
            if t == 1 { store.uiHidden = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardUp = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardUp = false
        }
        .onAppear {
            let insets = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
                .windows.first?.safeAreaInsets
            safeBottom = insets?.bottom ?? 34
            safeTop = insets?.top ?? 50
            syncAlternateAppIcon(for: selectedLogoID)
            if lockEnabled && !unlocked {
                StudioAuth.authenticate { ok in if ok { unlocked = true } }
            }
        }
    }

    private func syncAlternateAppIcon(for logoID: String) {
        let iconName: String?
        switch logoID {
        case "logo-one":
            iconName = nil
        case "logo-two":
            iconName = "AppIconTwo"
        default:
            appIconSwitchError = "当前图标选项无效，请重新选择第一款或第二款。"
            return
        }

        guard UIApplication.shared.supportsAlternateIcons else {
            appIconSwitchError = "当前安装包未启用备用应用图标，请重新安装最新构建。"
            return
        }
        guard UIApplication.shared.alternateIconName != iconName else { return }

        UIApplication.shared.setAlternateIconName(iconName) { error in
            DispatchQueue.main.async {
                if let error {
                    appIconSwitchError = "切换失败：\(error.localizedDescription)"
                }
            }
        }
    }

    /// 浅色（含跟随系统的浅色）用浅底，深色保持原来的暗色环境光
    private var baseBackground: Color {
        isLight ? Color.paper : ambientColor
    }

    // 读取/写入存档出错时的可见提示，点一下关闭
    @ViewBuilder
    private var storageBanner: some View {
        if let msg = store.loadNotice ?? store.storageError {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.yellow)
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(Color.ink(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.ink(0.5))
                    .padding(.top, 2)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.ink(0.12), lineWidth: 0.5)
            )
            .padding(.horizontal, 16)
            .padding(.top, safeTop + 6)
            .onTapGesture {
                store.loadNotice = nil
                store.storageError = nil
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var ambientColor: Color {
        guard let img = store.uiImage(named: store.currentPage.backgroundImageName) else {
            return Color(red: 0.07, green: 0.07, blue: 0.08)
        }
        return .ambient(from: img)
    }

    private var tabBar: some View {
        GeometryReader { geo in
            let segmentWidth = (geo.size.width - 8) / 3
            let selectedIndex = showSettings ? 2 : tab
            ZStack(alignment: .leading) {
                Capsule().fill(.ultraThinMaterial)
                Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.6)
                Capsule().fill(Color.clear).glassCapsule()
                    .frame(width: segmentWidth, height: 40)
                    .offset(x: CGFloat(selectedIndex) * segmentWidth)
                    .animation(.spring(response: 0.46, dampingFraction: 0.78), value: selectedIndex)
                HStack(spacing: 0) {
                    tabBtn("IHOR", 0)
                    tabBtn("NAVI", 1)
                    settingsTabBtn
                }
                .padding(4)
            }
            .shadow(color: .black.opacity(0.22), radius: 12, y: 5)
        }
        .frame(width: 270, height: 48)
        .padding(.bottom, max(safeBottom, 20) + 2)
    }

    private var settingsTabBtn: some View {
        Button {
            Haptics.tap()
            withAnimation(.spring(response: 0.46, dampingFraction: 0.78)) {
                showSettings = true
            }
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(showSettings ? Color.ink(0.95) : Color.ink(0.45))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel("设置")
        .accessibilityHint("打开设置")
    }

    private func tabBtn(_ label: String, _ idx: Int) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .tracking(2)
            .foregroundStyle(tab == idx && !showSettings ? Color.ink(0.95) : Color.ink(0.45))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Capsule())
            .onTapGesture {
                guard tab != idx || showSettings else { return }
                Haptics.tap()
                withAnimation(.spring(response: 0.46, dampingFraction: 0.78)) {
                    showSettings = false
                    tab = idx
                }
            }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(tab == idx && !showSettings ? "已选中" : "")
            .accessibilityHint(tab == idx ? "" : "轻点切换标签")
    }
}
