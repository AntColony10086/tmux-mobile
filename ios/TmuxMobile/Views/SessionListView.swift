import SwiftUI

enum SessionListHitTester {
    static func rowIndex(
        fromScrollContentPoint point: CGPoint,
        topPadding: CGFloat,
        rowHeight: CGFloat
    ) -> Int? {
        guard rowHeight > 0 else { return nil }
        let rowY = point.y - topPadding
        guard rowY >= 0 else { return nil }
        return Int(rowY / rowHeight)
    }
}

enum SessionListTapAction: Equatable {
    case enter(WarmKey)
    case delete(WarmKey)
    case closeReveal

    static func action(
        for entry: DrawerEntry,
        revealedEntryID: WarmKey? = nil,
        contentX: CGFloat = 0,
        containerWidth: CGFloat = 0,
        deleteActionWidth: CGFloat = 0
    ) -> SessionListTapAction {
        guard let revealedEntryID else {
            return .enter(entry.id)
        }

        let trailingStart = max(0, containerWidth - deleteActionWidth)
        if revealedEntryID == entry.id, contentX >= trailingStart {
            return .delete(entry.id)
        }
        return .closeReveal
    }
}

enum SessionListLongPressAction: Equatable {
    case rename

    static func action(for _: DrawerEntry) -> SessionListLongPressAction {
        .rename
    }
}

struct SessionListTrailingSwipeAction: Equatable, Identifiable {
    enum Kind: Hashable {
        case delete
    }

    let id: Kind
    let iconName: String
    let accessibilityLabel: String

    static func visibleActions(for _: WarmKey) -> [SessionListTrailingSwipeAction] {
        [
            SessionListTrailingSwipeAction(
                id: .delete,
                iconName: "trash",
                accessibilityLabel: "删除"
            )
        ]
    }
}

enum SessionListTrailingSwipeHitPolicy {
    private static let epsilon: CGFloat = 0.5

    static func actionRevealOffset(offset: CGFloat, actionWidth: CGFloat) -> CGFloat {
        max(0, actionWidth + offset)
    }

    static func isActionVisible(offset: CGFloat) -> Bool {
        offset < -epsilon
    }

    static func isActionInteractive(offset: CGFloat, actionWidth: CGFloat) -> Bool {
        offset <= -max(0, actionWidth) + epsilon
    }
}

enum SessionListSwipeMetrics {
    static let deleteActionWidth: CGFloat = 78
    static let swipeThreshold: CGFloat = 38
}

enum SessionListHomeState {
    static func statusText(entryCount: Int, connection: ConnectionState) -> String {
        if entryCount > 0 {
            return "\(entryCount) 个会话"
        }
        switch connection {
        case .connecting:
            return "正在连接"
        case .disconnected:
            return "未连接"
        case .error:
            return "连接失败"
        default:
            return "暂无会话"
        }
    }
}

enum SessionListStatusKind: Equatable {
    case running
    case tmux
    case direct
    case browser

    static func kind(for entry: DrawerEntry) -> SessionListStatusKind {
        switch entry {
        case .tmux(let session):
            return session.activePaneShowsActivity ? .running : .tmux
        case .direct:
            return .direct
        case .browser:
            return .browser
        }
    }

    var color: Color {
        switch self {
        case .running: return .accentColor
        case .tmux:    return .green
        case .direct:  return .orange
        case .browser: return .blue
        }
    }
}

/// Home session surface.
struct SessionListView: View {
    @Environment(AppState.self) private var appState
    let namespace: Namespace.ID

    @State private var listScrollOffset: CGPoint = .zero
    @State private var revealedDeleteEntryID: WarmKey? = nil

    /// Dialog state for creating / assigning groups.
    @State private var showGroupCreator: Bool = false
    @State private var newGroupName: String = ""

    /// Flat list of entries visible in the list (collapsed groups excluded).
    /// Sorted by cardOrder with name-fallback for stability.
    private var entries: [DrawerEntry] {
        let raw = appState.sessions.map(DrawerEntry.tmux) +
                  appState.directShells.map(DrawerEntry.direct) +
                  appState.browserSessions.map(DrawerEntry.browser)
        let order = appState.config.cardOrder
        let sorted: [DrawerEntry]
        if order.isEmpty {
            sorted = raw.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        } else {
            let orderMap = Dictionary(uniqueKeysWithValues:
                order.enumerated().map { ($0.element, $0.offset) }
            )
            sorted = raw.sorted { (a, b) in
                let ai = orderMap[a.id.encodedString] ?? Int.max
                let bi = orderMap[b.id.encodedString] ?? Int.max
                if ai == bi {
                    return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
                }
                return ai < bi
            }
        }
        let collapsed = appState.collapsedGroups
        if collapsed.isEmpty { return sorted }
        return sorted.filter { !collapsed.contains(appState.group(for: $0.id)) }
    }

    /// Flat entries for list mode (same as entries, used by listBody).
    private var listEntries: [DrawerEntry] { entries }

    var body: some View {
        listBody
    }

    // MARK: - Group tab bar

    private var groupTabBar: some View {
        let groups = appState.activeGroups
        guard !groups.isEmpty else {
            return AnyView(EmptyView())
        }
        return AnyView(
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    // "All" toggle that expands everything
                    let allCollapsed = Set(groups) == appState.collapsedGroups
                    GroupTabChip(
                        label: "All",
                        isCollapsed: allCollapsed
                    ) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if allCollapsed {
                                appState.collapsedGroups.removeAll()
                            } else {
                                appState.collapsedGroups = Set(groups)
                            }
                        }
                    }
                    Divider()
                        .frame(height: 20)
                    ForEach(groups, id: \.self) { group in
                        let count = appState.sessions.filter { appState.group(for: WarmKey.tmux($0.id)) == group }.count +
                                    appState.directShells.filter { appState.group(for: WarmKey.direct($0.id)) == group }.count +
                                    appState.browserSessions.filter { appState.group(for: WarmKey.browser($0.id)) == group }.count
                        let collapsed = appState.collapsedGroups.contains(group)
                        GroupTabChip(
                            label: "\(group) (\(count))",
                            isCollapsed: collapsed
                        ) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                appState.toggleGroupCollapsed(group)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .frame(height: 40)
            .background(.ultraThinMaterial)
        )
    }

    private struct GroupTabChip: View {
        let label: String
        let isCollapsed: Bool
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                HStack(spacing: 4) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                    Text(label)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isCollapsed ? Color(.tertiarySystemFill) : Color.accentColor.opacity(0.15),
                            in: Capsule())
                .foregroundStyle(isCollapsed ? .secondary : .primary)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Floating menu

    private var floatingMenu: some View {
        Menu {
            Button {
                Haptics.tap()
                _ = appState.createAndEnterDirectShell(cwd: nil)
            } label: { Label("新建 SSH 终端", systemImage: "terminal") }
            Button {
                Haptics.tap()
                appState.showNewTmuxSheet = true
            } label: { Label("新建 tmux 会话", systemImage: "rectangle.3.group") }
            Button {
                Haptics.tap()
                appState.showNewBrowserSheet = true
            } label: { Label("新建文件浏览器", systemImage: "folder") }
            Divider()
            Button {
                Haptics.tap()
                appState.showSettings = true
            } label: { Label("设置", systemImage: "gearshape") }
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.system(size: 44, weight: .medium))
                .foregroundStyle(.primary, .ultraThinMaterial)
                .padding(12)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Menu")
    }

    // MARK: - Group creator sheet

    private var groupCreatorSheet: some View {
        NavigationStack {
            List {
                Section("新建分组") {
                    HStack {
                        TextField("分组名称", text: $newGroupName)
                        Button("添加") {
                            let trimmed = newGroupName.trimmingCharacters(in: .whitespaces)
                            guard !trimmed.isEmpty else { return }
                            var cfg = appState.config
                            if !cfg.groupOrder.contains(trimmed) {
                                cfg.groupOrder.append(trimmed)
                            }
                            appState.config = cfg
                            newGroupName = ""
                        }
                        .disabled(newGroupName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if !appState.activeGroups.isEmpty {
                    Section("现有分组") {
                        ForEach(appState.activeGroups, id: \.self) { group in
                            Button {
                                var cfg = appState.config
                                cfg.groupOrder.removeAll { $0 == group }
                                // Remove group assignment from all sessions
                                for (k, v) in cfg.sessionGroup where v == group {
                                    cfg.sessionGroup[k] = ""
                                }
                                appState.config = cfg
                            } label: {
                                HStack {
                                    Text(group)
                                    Spacer()
                                    Image(systemName: "trash")
                                        .foregroundStyle(.red)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("管理分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showGroupCreator = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - List body

    private static let listRowHeight: CGFloat = 62
    private static let listTopPadding: CGFloat = 60

    private var listStatusText: String {
        SessionListHomeState.statusText(
            entryCount: listEntries.count,
            connection: appState.connection
        )
    }

    private var listBody: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                groupTabBar
                GeometryReader { geo in
                    GestureAwareScrollView(
                        isScrollEnabled: true,
                        onSingleTap: { contentPt in
                            guard !appState.editMode else { return }
                            guard let idx = SessionListHitTester.rowIndex(
                                fromScrollContentPoint: contentPt,
                                topPadding: Self.listTopPadding,
                                rowHeight: Self.listRowHeight
                            ), idx < listEntries.count else { return }
                            let entry = listEntries[idx]
                            switch SessionListTapAction.action(
                                for: entry,
                                revealedEntryID: revealedDeleteEntryID,
                                contentX: contentPt.x,
                                containerWidth: geo.size.width,
                                deleteActionWidth: SessionListSwipeMetrics.deleteActionWidth
                            ) {
                            case .enter(let key):
                                Haptics.tap()
                                appState.enterCard(key)
                            case .delete:
                                Haptics.tap()
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.9)) {
                                    revealedDeleteEntryID = nil
                                }
                                appState.pendingKill = entry
                            case .closeReveal:
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.9)) {
                                    revealedDeleteEntryID = nil
                                }
                            }
                        },
                        onDoubleTap: { _ in },
                        onLongPressBegan: { anchorScreen, _ in
                            guard !appState.editMode else { return }
                            // Long-press callbacks are screen coordinates, so convert through
                            // visible position + current scroll offset.
                            let scrollOrigin = geo.frame(in: .global).origin
                            let contentY = anchorScreen.y - scrollOrigin.y + listScrollOffset.y - Self.listTopPadding
                            let idx = Int(contentY / Self.listRowHeight)
                            guard idx >= 0, idx < listEntries.count else { return }
                            let entry = listEntries[idx]
                            Haptics.tap()
                            switch SessionListLongPressAction.action(for: entry) {
                            case .rename:
                                appState.pendingRename = entry
                            }
                        },
                        onLongPressChanged: { _ in },
                        onLongPressEnded: { _ in },
                        onLongPressCancelled: { },
                        onScroll: { offset in
                            listScrollOffset = offset
                        },
                        contentFingerprint: listContentFingerprint(),
                        content: {
                            VStack(spacing: 0) {
                                listHeader
                                LazyVStack(spacing: 0) {
                                    ForEach(listEntries) { entry in
                                        SessionListRow(
                                            entry: entry,
                                            revealedDeleteEntryID: $revealedDeleteEntryID
                                        )
                                    }
                                }
                                if listEntries.isEmpty {
                                    emptyListState
                                }
                                Color.clear.frame(height: 60)
                            }
                        }
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.keyboard, edges: .bottom)

        }
        .overlay(alignment: .topLeading) {
            floatingMenu
        }
        .background(Color(.systemBackground))
        .sheet(isPresented: $showGroupCreator) {
            groupCreatorSheet
        }
    }

    private var listHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("会话列表")
                .font(.system(size: 20, weight: .semibold, design: .default))
                .foregroundStyle(.primary)
            Text(listStatusText)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
        .frame(height: Self.listTopPadding, alignment: .bottom)
        .background(Color(.systemBackground))
    }

    private var emptyListState: some View {
        VStack(spacing: 10) {
            Image(systemName: appState.connection == .connecting ? "arrow.triangle.2.circlepath" : "list.bullet")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(listStatusText)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 180)
    }

    // MARK: - List refresh fingerprint

    private func listContentFingerprint() -> Int {
        var hasher = Hasher()
        hasher.combine(visibleEntriesFingerprint(listEntries))
        hasher.combine(appState.editMode)
        hasher.combine(listStatusText)
        hasher.combine(revealedDeleteEntryID?.encodedString ?? "")
        return hasher.finalize()
    }

    private func visibleEntriesFingerprint(_ visibleEntries: [DrawerEntry]) -> Int {
        var hasher = Hasher()
        for entry in visibleEntries {
            hasher.combine(entry.id.encodedString)
            hasher.combine(entry.displayName)
            hasher.combine(entry.subtitle)
            hasher.combine(appState.group(for: entry.id))
            switch entry {
            case .tmux(let session):
                hasher.combine(session.attached)
                hasher.combine(session.windows)
                hasher.combine(session.activePaneIndex)
                hasher.combine(session.activePaneTitle ?? "")
                hasher.combine(session.activePaneCommand ?? "")
            case .direct(let shell):
                hasher.combine(shell.initialCwd ?? "")
            case .browser(let browser):
                hasher.combine(browser.startingPath)
            }
        }
        return hasher.finalize()
    }
}

// MARK: - DrawerEntry subtitle

private extension DrawerEntry {
    var subtitle: String {
        switch self {
        case .tmux(let s): return "tmux: \(s.name)"
        case .direct: return "shell"
        case .browser(let b): return b.startingPath
        }
    }

    var listTitle: String {
        switch self {
        case .tmux(let s): return s.paneBorderTitle
        default:           return displayName
        }
    }
}

// MARK: - SessionListRow

/// A single row in the list-only home surface. It mirrors the tmux pane-border
/// title, shows a status dot, enters on row tap, and exposes rename/delete
/// through row gestures.
private struct SessionListRow: View {
    @Environment(AppState.self) private var appState
    let entry: DrawerEntry
    @Binding var revealedDeleteEntryID: WarmKey?

    @GestureState private var swipeTranslation: CGSize = .zero

    private static let deleteActionWidth = SessionListSwipeMetrics.deleteActionWidth
    private static let swipeThreshold = SessionListSwipeMetrics.swipeThreshold

    private var statusColor: Color {
        SessionListStatusKind.kind(for: entry).color
    }

    private var committedSwipeOffset: CGFloat {
        revealedDeleteEntryID == entry.id ? -Self.deleteActionWidth : 0
    }

    private var effectiveSwipeOffset: CGFloat {
        let horizontal = abs(swipeTranslation.width) > abs(swipeTranslation.height)
            ? swipeTranslation.width
            : 0
        let raw = committedSwipeOffset + horizontal
        return min(0, max(-Self.deleteActionWidth, raw))
    }

    private var trailingActionRevealOffset: CGFloat {
        SessionListTrailingSwipeHitPolicy.actionRevealOffset(
            offset: effectiveSwipeOffset,
            actionWidth: Self.deleteActionWidth
        )
    }

    private var trailingActionsAreVisible: Bool {
        SessionListTrailingSwipeHitPolicy.isActionVisible(offset: effectiveSwipeOffset)
    }

    private var trailingActionsAreInteractive: Bool {
        SessionListTrailingSwipeHitPolicy.isActionInteractive(
            offset: effectiveSwipeOffset,
            actionWidth: Self.deleteActionWidth
        )
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            rowContent
                .offset(x: effectiveSwipeOffset)
                .contentShape(Rectangle())
                .simultaneousGesture(rowSwipeGesture)
            trailingActions
                .frame(width: Self.deleteActionWidth)
                .offset(x: trailingActionRevealOffset)
                .opacity(trailingActionsAreVisible ? 1 : 0)
                .allowsHitTesting(trailingActionsAreInteractive)
                .accessibilityHidden(!trailingActionsAreInteractive)
                .zIndex(1)
        }
        .clipped()
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.listTitle)
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(entry.subtitle)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            let currentGroup = appState.group(for: entry.id)
            if !currentGroup.isEmpty {
                Text(currentGroup)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary.opacity(0.6))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(.quaternarySystemFill), in: Capsule())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color(.systemBackground))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.secondary.opacity(0.2))
                .frame(height: 0.5)
        }
    }

    private var trailingActions: some View {
        HStack(spacing: 0) {
            ForEach(SessionListTrailingSwipeAction.visibleActions(for: entry.id)) { action in
                trailingButton(action)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func trailingButton(_ action: SessionListTrailingSwipeAction) -> some View {
        Button {
            Haptics.tap()
            withAnimation(.spring(response: 0.24, dampingFraction: 0.9)) {
                revealedDeleteEntryID = nil
            }
            appState.pendingKill = entry
        } label: {
            VStack(spacing: 3) {
                Image(systemName: action.iconName)
                    .font(.system(size: 16, weight: .semibold))
                Text(action.accessibilityLabel)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(.white)
            .frame(width: Self.deleteActionWidth)
            .frame(maxHeight: .infinity)
            .background(Color.red)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.accessibilityLabel)
    }

    private var rowSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .local)
            .updating($swipeTranslation) { value, state, _ in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                state = value.translation
            }
            .onEnded { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                let projected = committedSwipeOffset + value.translation.width
                withAnimation(.spring(response: 0.24, dampingFraction: 0.9)) {
                    if projected < -Self.swipeThreshold {
                        revealedDeleteEntryID = entry.id
                    } else {
                        if revealedDeleteEntryID == entry.id {
                            revealedDeleteEntryID = nil
                        }
                    }
                }
            }
    }
}
