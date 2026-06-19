import SwiftUI

enum Page: String, Hashable { case hosts, terminal }

enum ContentChromePolicy {
    static func showsBottomConnectionBar(on page: Page) -> Bool {
        switch page {
        case .hosts, .terminal:
            true
        }
    }
}

struct ContentView: View {
    @Environment(AppState.self) private var appState
    @State private var screen: Page = .hosts

    @State private var showShortcutGrid = false
    @State private var gridHighlightedId: UUID? = nil

    private var hasTerminal: Bool { appState.activeKey != nil }

    var body: some View {
        @Bindable var bindableAppState = appState

        ZStack {
            switch screen {
            case .hosts: HostListView()
            case .terminal:
                if hasTerminal {
                    TerminalPage(
                        showShortcutGrid: $showShortcutGrid,
                        gridHighlightedId: $gridHighlightedId
                    ) {
                        Haptics.tap()
                        appState.activeKey = nil
                        screen = .hosts
                    }
                } else { HostListView() }
            }

            if ContentChromePolicy.showsBottomConnectionBar(on: screen) {
                bottomTabBar
            }

            if showShortcutGrid {
                ShortcutDragGrid(isPresented: $showShortcutGrid, highlightedId: $gridHighlightedId)
            }
        }
        .onChange(of: appState.activeKey) { _, newKey in
            if newKey != nil { screen = .terminal }
        }
        .sheet(isPresented: $bindableAppState.showSettings) { SettingsView() }
    }

    // MARK: - Bottom tab bar

    /// Shows Hosts pill + each active connection as a tab + Settings gear.
    private var bottomTabBar: some View {
        let connections = appState.activationOrder.compactMap { key -> (WarmKey, String)? in
            guard let tabId = key.directTabId,
                  let tab = appState.tabs.first(where: { $0.id == tabId }),
                  let host = appState.host(for: tab.hostId) else { return nil }
            return (key, host.label)
        }

        return VStack {
            Spacer()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    // Hosts tab
                    connPill(icon: "list.bullet", label: "Hosts", active: screen == .hosts) {
                        Haptics.tap()
                        appState.activeKey = nil
                        screen = .hosts
                    }

                    // Connection tabs
                    ForEach(connections, id: \.0) { key, label in
                        connPill(icon: "terminal.fill", label: label, active: appState.activeKey == key) {
                            Haptics.tap()
                            appState.enter(key)
                            screen = .terminal
                        }
                    }

                    // Settings
                    connPill(icon: "gearshape", label: nil, active: false) {
                        Haptics.tap(); appState.showSettings = true
                    }
                }
                .padding(.horizontal, 8)
            }
            .padding(.bottom, 6)
        }
    }

    @ViewBuilder
    private func connPill(icon: String, label: String?, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 12, weight: .medium))
                if let label {
                    Text(label).font(.system(size: 12)).lineLimit(1)
                }
            }
            .foregroundStyle(active ? .white : .secondary)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background { Capsule().fill(active ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.ultraThinMaterial)) }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Terminal page

private struct TerminalPage: View {
    @Environment(AppState.self) private var appState
    @StateObject private var keyboard = KeyboardObserver()
    @State private var stableTerminalSize: CGSize = .zero
    @State private var showTextComposer = false

    @Binding var showShortcutGrid: Bool
    @Binding var gridHighlightedId: UUID?
    let showHosts: () -> Void

    private var isBrowserActive: Bool {
        if case .browser = appState.activeKey { return true }
        return false
    }

    var body: some View {
        GeometryReader { proxy in
            let viewport = proxy.size
            let keyboardVisible = keyboard.height > 0
            let protectsTerminalGeometry = keyboardVisible || showTextComposer
            let terminalViewport = TerminalViewportKeyboardPolicy.terminalSize(
                proposed: viewport,
                stableSize: stableTerminalSize,
                keyboardVisible: protectsTerminalGeometry
            )

            ZStack {
                Color.black.ignoresSafeArea()
                if isBrowserActive {
                    NavigationStack {
                        if case .browser(let id) = appState.activeKey {
                            BrowserSurfaceView(sessionId: id)
                        }
                    }
                    .frame(width: viewport.width, height: viewport.height)
                } else {
                    terminalContent(size: terminalViewport, keyboardVisible: protectsTerminalGeometry)
                }
            }
            .frame(width: viewport.width, height: viewport.height, alignment: .topLeading)
            .clipped()
            .onAppear { recordStableTerminalSize(viewport) }
            .onChange(of: viewport) { _, newSize in
                recordStableTerminalSize(newSize)
            }
            .onChange(of: keyboard.height) { _, _ in
                recordStableTerminalSize(viewport)
            }
            .onChange(of: showTextComposer) { _, _ in
                recordStableTerminalSize(viewport)
            }
        }
        .ignoresSafeArea(.container, edges: .all)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .overlay(alignment: .bottomTrailing) {
            if !isBrowserActive && !showTextComposer {
                FloatingToolbar(
                    showShortcutGrid: $showShortcutGrid,
                    gridHighlightedId: $gridHighlightedId,
                    showHosts: showHosts,
                    showTextEditor: {
                        withAnimation(.easeOut(duration: 0.16)) {
                            showTextComposer = true
                        }
                    }
                )
            }
        }
        .overlay(alignment: .bottom) {
            if showTextComposer {
                GeometryReader { proxy in
                    VStack {
                        Spacer(minLength: 0)
                        TerminalTextComposer(isPresented: $showTextComposer)
                            .frame(maxWidth: 560)
                            .frame(height: TerminalTextInputOverlayLayout.defaultComposerHeight)
                            .padding(.horizontal, 12)
                            .padding(.bottom, TerminalTextInputOverlayLayout.defaultBottomMargin)
                            .offset(y: -TerminalTextInputOverlayLayout.lift(
                                keyboardHeight: keyboard.height,
                                viewportHeight: proxy.size.height,
                                composerHeight: TerminalTextInputOverlayLayout.defaultComposerHeight,
                                bottomMargin: TerminalTextInputOverlayLayout.defaultBottomMargin,
                                topMargin: TerminalTextInputOverlayLayout.defaultTopMargin,
                                isPresented: showTextComposer
                            ))
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.22), value: keyboard.height)
        .animation(.easeOut(duration: 0.16), value: showTextComposer)
    }

    private func terminalContent(size: CGSize, keyboardVisible: Bool) -> some View {
        let terminals = appState.activationOrder.compactMap { key -> RenderedTerminal? in
            guard let session = appState.warmTerminals[key] else { return nil }
            return RenderedTerminal(id: key, session: session)
        }

        return ZStack {
            ForEach(terminals) { item in
                TerminalLayer(
                    item: item,
                    activeKey: appState.activeKey,
                    size: size,
                    keyboardVisible: keyboardVisible
                )
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
    }

    private func recordStableTerminalSize(_ size: CGSize) {
        guard TerminalViewportKeyboardPolicy.shouldRecordStableSize(
            proposed: size,
            keyboardVisible: keyboard.height > 0 || showTextComposer
        ) else { return }
        if stableTerminalSize != size {
            stableTerminalSize = size
        }
    }
}

private struct RenderedTerminal: Identifiable {
    let id: WarmKey
    let session: TerminalSession
}

private struct TerminalLayer: View {
    let item: RenderedTerminal
    let activeKey: WarmKey?
    let size: CGSize
    let keyboardVisible: Bool

    private var isActive: Bool {
        item.id == activeKey
    }

    var body: some View {
        TerminalHostView(
            session: item.session,
            isActive: isActive,
            keyboardVisible: keyboardVisible
        )
        .id(item.id)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(Color.black)
        .opacity(isActive ? 1 : 0)
        .allowsHitTesting(isActive)
    }
}

// MARK: - Shortcut drag grid

private struct ShortcutDragGrid: View {
    @Environment(AppState.self) private var appState
    @Binding var isPresented: Bool
    @Binding var highlightedId: UUID?

    var body: some View {
        let keys = appState.config.inputBarKeys
        let cols = 4; let rows = (keys.count + cols - 1) / cols
        let cw: CGFloat = 72; let ch: CGFloat = 44; let pad: CGFloat = 10; let gap: CGFloat = 5

        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
                .onTapGesture { isPresented = false }
            VStack(spacing: 0) {
                Spacer()
                VStack(spacing: gap) {
                    ForEach(0..<rows, id: \.self) { r in
                        HStack(spacing: gap) {
                            ForEach(0..<cols, id: \.self) { c in
                                let i = r * cols + c
                                if i < keys.count {
                                    let hl = highlightedId == keys[i].id
                                    let k = keys[i]
                                    Text(k.label)
                                        .font(.system(size: 14, weight: .medium, design: .monospaced))
                                        .foregroundStyle(hl ? .white : .primary)
                                        .frame(width: cw, height: ch)
                                        .background(hl ? Color.accentColor : Color(.tertiarySystemFill))
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                        .onTapGesture {
                                            if !k.bytes.isEmpty {
                                                Haptics.commit()
                                                Task { @MainActor in await appState.sendBytesToTarget(k.bytes) }
                                                isPresented = false
                                            }
                                        }
                                } else { Color.clear.frame(width: cw, height: ch) }
                            }
                        }
                    }
                }
                .padding(pad)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color(.systemBackground)).shadow(radius: 20))
                .padding(.horizontal, 16).padding(.bottom, 70)
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { v in highlightedId = hit(v.location, keys: keys, cw: cw, ch: ch, pad: pad, gap: gap) }
                .onEnded { v in
                    if let id = highlightedId, let k = keys.first(where: { $0.id == id }), !k.bytes.isEmpty {
                        Haptics.commit()
                        Task { @MainActor in await appState.sendBytesToTarget(k.bytes) }
                    }
                    isPresented = false
                }
        )
    }

    private func hit(_ p: CGPoint, keys: [CustomKey], cw: CGFloat, ch: CGFloat, pad: CGFloat, gap: CGFloat) -> UUID? {
        guard !keys.isEmpty else { return nil }
        let cols = 4; let rows = (keys.count + cols - 1) / cols
        let gw = CGFloat(cols) * cw + CGFloat(cols - 1) * gap + pad * 2
        let gh = CGFloat(rows) * ch + CGFloat(rows - 1) * gap + pad * 2
        let gx = (UIScreen.main.bounds.width - gw) / 2
        let gy = UIScreen.main.bounds.height - 70 - gh
        let rx = p.x - gx; let ry = p.y - gy
        guard rx >= 0, ry >= 0 else { return nil }
        let col = Int(rx / (cw + gap)); let row = Int(ry / (ch + gap))
        guard col >= 0, col < cols, row >= 0, row < rows else { return nil }
        let cx = rx - CGFloat(col) * (cw + gap); let cy = ry - CGFloat(row) * (ch + gap)
        guard cx >= 0, cx <= cw, cy >= 0, cy <= ch else { return nil }
        let i = row * cols + col
        return i < keys.count ? keys[i].id : nil
    }
}

#Preview { ContentView().environment(AppState.shared) }
