import SwiftUI
import UIKit

// MARK: - App

@main
struct ArtJournalApp: App {
    @StateObject private var store = JournalStore()
    var body: some Scene {
        WindowGroup { MainView().environmentObject(store) }
    }
}

// MARK: - MainView

struct MainView: View {
    @EnvironmentObject var store: JournalStore
    @State private var tab = 0
    @State private var keyboardUp = false
    @State private var safeBottom: CGFloat = 34
    @State private var safeTop: CGFloat = 50
    @State private var showSettings = false
    @Namespace private var pill

    var body: some View {
        ZStack(alignment: .bottom) {
            ambientColor.ignoresSafeArea()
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

            if !keyboardUp && !store.uiHidden && !store.locked {
                tabBar
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
            }

            UndoBanner(bottom: max(safeBottom, 20) + 70)

            // 隐私锁：开启后冷启动先停在锁屏
            if store.locked {
                LockScreenView()
                    .environmentObject(store)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .overlay(alignment: .top) { storageBanner }
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: keyboardUp)
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: store.uiHidden)
        .animation(.easeInOut(duration: 0.2), value: store.locked)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSettings) {
            SettingsView().environmentObject(store)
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
        }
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
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.top, 2)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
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
        HStack(spacing: 2) {
            tabBtn("IHOR", 0)
            tabBtn("NAVI", 1)
            settingsBtn
        }
        .padding(4)
        .frame(width: 248, height: 48)
        .glassCapsule()
        .padding(.bottom, max(safeBottom, 20) + 2)
    }

    private var settingsBtn: some View {
        Button {
            Haptics.tap()
            showSettings = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 36, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("设置")
    }

    private func tabBtn(_ label: String, _ idx: Int) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .tracking(2)
            .foregroundStyle(tab == idx ? Color.white : Color.white.opacity(0.45))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if tab == idx {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                        .matchedGeometryEffect(id: "tabPill", in: pill)
                }
            }
            .contentShape(Capsule())
            .onTapGesture {
                guard tab != idx else { return }
                Haptics.tap()
                withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) { tab = idx }
            }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(tab == idx ? "已选中" : "")
            .accessibilityHint(tab == idx ? "" : "轻点切换标签")
    }
}
