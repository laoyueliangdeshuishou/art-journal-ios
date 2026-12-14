import SwiftUI
import UIKit
import LocalAuthentication

// MARK: - 让浅色 / 深色真正作用到整个窗口

struct WindowStyleSetter: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> UIView {
        let v = UIView(frame: .zero)
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            guard let window = uiView.window ?? Self.keyWindow() else { return }
            if window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
        }
    }

    static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }
}

@main
struct ArtJournalApp: App {
    @StateObject private var store = JournalStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .tint(.white)
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var store: JournalStore
    @AppStorage("studio.faceid") private var useFaceID = false
    @State private var unlocked = false

    var body: some View {
        ZStack {
            if useFaceID && !unlocked {
                StudioLockView()
                    .environmentObject(store)
            } else {
                MainView()
                    .environmentObject(store)
            }
            if let notice = store.loadNotice {
                VStack {
                    Spacer()
                    Text(notice)
                        .font(.footnote)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 96)
                        .onTapGesture { store.loadNotice = nil }
                }
            }
        }
        .onAppear {
            if !useFaceID {
                unlocked = true
            } else {
                store.lockIfNeeded()
            }
        }
    }
}

// MARK: - MainView

struct MainView: View {
    @EnvironmentObject var store: JournalStore
    @AppStorage("studio.appearance") private var appearance = "dark"

    @State private var tab: MainTab = .navi
    @State private var showSettings = false

    var body: some View {
        ZStack {
            Group {
                switch tab {
                case .navi:
                    NaviView()
                case .ihor:
                    IhorView()
                case .history:
                    HistoryView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack {
                Spacer()
                MainTabBar(selection: $tab)
                    .padding(.bottom, 8)
            }
        }
        .background(Color.paper.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.ink(0.75))
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding(.trailing, 16)
            .padding(.top, 4)
            .accessibilityLabel("设置")
        }
        .sheet(isPresented: $showSettings) {
            StudioSettingsView()
                .environmentObject(store)
        }
        .background(WindowStyleSetter(style: windowStyle))
    }

    private var windowStyle: UIUserInterfaceStyle {
        switch appearance {
        case "light":
            return .light
        case "dark":
            return .dark
        default:
            return .unspecified
        }
    }
}

enum MainTab: String, CaseIterable, Identifiable {
    case navi, ihor, history

    var id: String { rawValue }

    var title: String {
        switch self {
        case .navi: return "NAVI"
        case .ihor: return "IHOR"
        case .history: return "HISTORY"
        }
    }

    var icon: String {
        switch self {
        case .navi: return "square.grid.2x2"
        case .ihor: return "book"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

struct MainTabBar: View {
    @Binding var selection: MainTab

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MainTab.allCases) { t in
                let isSel = t == selection
                Button {
                    if !isSel {
                        Haptics.select()
                    }
                    withAnimation(.easeInOut(duration: 0.16)) {
                        selection = t
                    }
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: t.icon)
                            .font(.system(size: 16, weight: isSel ? .semibold : .regular))
                        Text(t.title)
                            .font(.scaled(9, weight: isSel ? .semibold : .regular, design: .default))
                            .tracking(1.2)
                    }
                    .foregroundStyle(isSel ? Color.ink(0.92) : Color.ink(0.32))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t.title)
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.ink(0.07), lineWidth: 0.6)
                )
        )
        .padding(.horizontal, 16)
    }
}
