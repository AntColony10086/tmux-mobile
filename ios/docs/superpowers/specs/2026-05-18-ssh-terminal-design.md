# SSH 直连终端 + 显式激活模型 + UI 重整

**日期**：2026-05-18
**状态**：设计稿，待实施

## 1. 概要

本设计在 TmuxMobile（iOS）里加入三类相关变更，作为一个统一的工程：

1. **SSH 直连终端**：抽屉里除了 tmux 会话，还能新建直连的 SSH shell row。每个直连 row 用 UUID 唯一标识，纯内存（不持久化到磁盘），跟 tmux 会话**混排**在同一个列表里、靠 row 上的图标区分。
2. **显式激活模型（取代自动 warm pool）**：所有 row（不论 tmux 还是 SSH 直连）默认未激活。用户在抽屉里通过 row 左侧的圆点显式 toggle 激活 / 取消激活。Arc switcher 只在已激活的 row 之间切换。LRU 自动淘汰**移除**。
3. **UI 重整**：
   - 抽屉顶部 "+" 删除，改成底部圆角矩形浮起按钮（action sheet 选 tmux/SSH）
   - 进入会话视图后，44pt 横标题栏改成顶部浮起 capsule
   - Capsule 右侧带 toggle 图标：tmux 会话里 ▣ = 开弹窗 / ✕ = 关弹窗；SSH 直连会话里隐藏
   - 弹窗终端 = 88% 几乎全屏 sheet，无 header，从当前 tmux 的 `pane_current_path` 开 fresh shell
   - Arc switcher 切换时**实时预览**对应会话内容（不仅是 arc 图示）
   - InputBar 左侧布局重整：⛶ 移到 text field 内左上角与 ✕ 对称、键盘按钮变 40×40 单按钮

## 2. 用户能看到的变化

### 抽屉列表

```
┌────────────────────────────────────────┐
│                                        ⚙ │  ← 仅保留 settings
├────────────────────────────────────────┤
│  ●  [▦] api          ● 1 win          │  ← tmux, 已激活
│  ○  [▦] notes                          │  ← tmux, 未激活
│  ●  [▸] shell-1                        │  ← SSH 直连, 已激活
│  ○  [▸] log-tail                       │  ← SSH 直连, 未激活
└────────────────────────────────────────┘
        ┌──────────────────┐
        │  +  新建        │  ← 底部浮起按钮（84% 宽）
        └──────────────────┘
```

- **左圆点 (44×44 hit area，内含 12pt 实心/空心圆)**：tap = toggle 激活；带 spring 动画 + `Haptics.commit()`
- **主区域 tap**：
  - 已激活 → 进入会话视图（沿用现有 morph 动画）
  - 未激活 → 横向 shake + `Haptics.soft()` + inline label "先激活" 0.8s 闪现
- **左滑 row**：rename / kill（kill 自动 deactivate）
- **底部新建按钮**：tap → action sheet "新建 tmux 会话" / "新建 SSH 直连终端"

### 会话视图

```
┌──────────────────────────────────┐
│       ┌──────────┐                │
│       │ api    ▣ │  ← capsule 浮起（.ultraThinMaterial、32pt、距 safe top 8pt）
│       └──────────┘                │
│  TerminalHost 占满全高度        │
│  $ vim file.swift                │
│  $ git status                    │
│  ...                              │
│  [InputBar]                       │
└──────────────────────────────────┘
```

- Capsule 名字 tap = 回列表；右侧 ▣ tap = 开弹窗；弹窗开后图标变 ✕ tap = 关弹窗
- SSH 直连会话里 capsule 收缩为纯名字（无右侧按钮）
- 右边缘从已激活 rows 之间切换；**拖拽中实时显示目标 session 的内容**，松手提交

### 弹窗终端

```
┌──────────────────────────────────┐
│  api    ✕                ← capsule 仍在顶部
│──────────────────────────────────│
│  ╭─────────────────────────────╮ │
│  │  ━━━ (grabber)              │ │  ← .regularMaterial 圆角 sheet
│  │  ~/dev/api $ ls -la          │ │
│  │  ...                         │ │
│  │  [InputBar]                  │ │
│  ╰─────────────────────────────╯ │
└──────────────────────────────────┘
```

- 关闭三条路径：capsule ✕ / sheet 下拉 / capsule 名字 tap（回列表副作用）
- 自动关闭：collapse 到列表、arc 切到别的会话、deactivate 当前会话、app 进后台

### InputBar 重整

```
原：
┌─────────────────────────────────────────────────────┐
│ ┌──┐  ┌────────────────────────────┐  ┌──┐ ┌──┐ │
│ │⛶ │  │ text                     × │  │🎤│ │ ✈ │ │
│ │KB│  │                            │  └──┘ └──┘ │
│ └──┘  └────────────────────────────┘             │
└─────────────────────────────────────────────────────┘

新：
┌─────────────────────────────────────────────────────┐
│       ┌────────────────────────────┐                │
│       │ ⛶                       × │                │
│       │                            │                │
│ ┌──┐  │  text                      │  ┌──┐ ┌──┐ │
│ │KB│  │                            │  │🎤│ │ ✈ │ │
│ └──┘  └────────────────────────────┘  └──┘ └──┘ │
└─────────────────────────────────────────────────────┘
```

- 键盘按钮：40×40 单按钮（不再 40×16 + 40×16 堆叠）
- ⛶ 放大按钮：text field 内左上角，始终可见，与右上角 ✕ 位置对称

## 3. 数据模型

### 新增类型

```swift
/// 已激活会话的统一 key。替代当前裸 Int sessionId。
enum WarmKey: Hashable {
    case tmux(Int)        // tmux session id（来自 tmux ls）
    case direct(UUID)     // direct shell row id
}

/// 抽屉里的 SSH 直连 row。仅内存，不持久化。
struct DirectShell: Identifiable, Hashable {
    let id: UUID
    var name: String
    var initialCwd: String?   // nil = home dir
}

/// TerminalSession 的启动模式。
enum TerminalMode {
    case tmuxAttach(sessionId: Int)
    case directShell(initialCwd: String?)
}

/// Drawer 视图层的合并清单项。
enum DrawerEntry: Identifiable {
    case tmux(TmuxSession)
    case direct(DirectShell)
    var id: WarmKey { /* 派生 */ }
}
```

### AppState 字段改动

```swift
// 改名 + 升级类型
- var activeTerminalId: Int? = nil
+ var activeKey: WarmKey? = nil

- var warmTerminals: [Int: TerminalSession] = [:]
+ var warmTerminals: [WarmKey: TerminalSession] = [:]

- private(set) var warmOrder: [Int] = []
+ private(set) var activationOrder: [WarmKey] = []   // 仅用于 ZStack 稳定顺序

// 新增
+ var directShells: [DirectShell] = []
+ var popupTerminal: TerminalSession? = nil
+ var popupActiveForTmuxId: Int? = nil
+ var arcPreviewKey: WarmKey? = nil    // arc 拖拽中的预览目标
```

### 行为改动

| 旧 | 新 |
|---|---|
| `expandSession(id)` 顺手 warm + foreground | 拆成 `activate(key)`（开 PTY）和 `enter(key)`（仅 foreground） |
| 自动 LRU 淘汰 `evictIfNeeded` | **改为 no-op**，保留方法签名 |
| `maxWarmSessions` 是硬 cap | 字段保留以防回滚；`evictIfNeeded` 不再生效；Settings UI Stepper 暂留 |
| `closeWarm(id)` | 改名 `deactivate(key)` |
| 后台 `tearDownAllWarm` 全断 | **保持** —— 后台所有 SSH 拆除；前台返回后 row 仍在但都是未激活 |
| Arc switcher 遍历所有 tmux 会话 | Arc switcher 仅遍历**已激活的 keys**（不论 tmux 还是 SSH 直连） |

### 新方法签名

```swift
// 激活生命周期
func activate(_ key: WarmKey) async       // 开 PTY 并加入 warm pool；不改 activeKey
func deactivate(_ key: WarmKey)           // 关 PTY；若是当前 active 回到列表
func enter(_ key: WarmKey)                 // 必须已激活；设置 activeKey
func collapseToList()                      // activeKey = nil

// 创建
func createTmuxSession(name:) async        // 已有，不变
func createDirectShell(name:, cwd: String?) -> UUID
func removeDirectShell(id:)                // 同时 deactivate(direct(id))

// 弹窗
func openPopupFromCurrentTmux() async
func closePopup()

// 视图层 helper
var drawerEntries: [DrawerEntry] {
    sessions.map(.tmux) + directShells.map(.direct)
}
```

## 4. TerminalSession 改动

加 `mode: TerminalMode` 参数，覆盖两条启动路径：

```swift
final class TerminalSession {
    let mode: TerminalMode
    
    init(mode: TerminalMode, config: ConnectionConfig, password: String) { ... }
    
    func start(cols: Int, rows: Int) {
        // ... 已有 SSH + PTY 协商不变 ...
        
        // 启动 payload 分流：
        switch mode {
        case .tmuxAttach(let sid):
            let cmd = "tmux attach -t \(shellSingleQuote("$\(sid)"))\n"
            try await outbound.write(buf(cmd))
        
        case .directShell(let cwd):
            if let cwd, !cwd.isEmpty {
                let cmd = "cd \(shellSingleQuote(cwd)); clear\n"
                try await outbound.write(buf(cmd))
            }
            // 否则什么也不发，默认 shell 起在 home
        }
    }
}
```

- 滚屏 helper（`sendEnterScrollback` / `sendScrollLineUp` / `sendScrollLineDown`）保留但仅 tmux mode 有意义；direct mode 下视图层不渲染 `ScrollbackWheelOverlay`，所以这些方法不会被调用

## 5. UI 组件改动详表

### 5.1 SessionRow（抽屉 row）

| 元素 | 规格 |
|---|---|
| 圆点 hit area | 44×44 |
| 圆点视觉 | 12pt 实心 accent（激活）/ 12pt 空心 secondary（未激活）/ 12pt spinner（PTY 协商中） |
| 主区域 | 沿用现有 row 布局，左侧加 type icon（`▦` for tmux, `▸` for SSH 直连） |
| 已激活 row 强调 | `tertiarySystemFill` 背景 + scale 1.02 + accent.opacity(0.5) 描边 |
| 激活动画 | spring(response: 0.32, dampingFraction: 0.7) |
| 取消激活动画 | spring(response: 0.28, dampingFraction: 0.85) |
| 未激活主区域 tap 反馈 | 横向 shake 12pt × 2 周期 0.3s + `Haptics.soft()` + inline label "先激活" 0.8s |

### 5.2 底部新建按钮

| 属性 | 值 |
|---|---|
| 宽度 | 84% drawer 宽 |
| 距底部 | safe area bottom + 12pt |
| 高度 | 52pt |
| 圆角 | 20pt |
| 背景 | accent fill |
| 内容 | SF Symbol `plus.circle.fill` 18pt + "新建" |
| Tap 动画 | spring scale 0.96 → 1.0 |
| Tap haptic | `Haptics.tap()` |
| Tap 动作 | 弹 `confirmationDialog`："新建 tmux 会话" / "新建 SSH 直连终端" / 取消 |
| 后续 sheet | tmux: name 必填；SSH: name 必填 + cwd 可选 |

### 5.3 Capsule 标题栏

| 属性 | 值 |
|---|---|
| 位置 | 顶部居中，距 safe area top 8pt |
| 高度 | 32pt |
| 圆角 | `.capsule` |
| 内 padding | 水平 14pt，垂直 6pt |
| 背景 | `.ultraThinMaterial` |
| 阴影 | `.shadow(color: .black.opacity(0.18), radius: 8, y: 2)` |
| 内容（tmux 会话） | 名字 + 右侧 16pt 图标（▣ 或 ✕） |
| 内容（SSH 直连会话） | 仅名字 |
| 名字字体 | `.subheadline.weight(.medium)` |
| 名字最大宽 | 160pt，超出 `.lineLimit(1)` + `.truncationMode(.middle)` |
| 右侧图标切换动画 | `.symbolEffect(.replace)` + `easeInOut(duration: 0.18)` |
| Hit area | 整 capsule + 上下扩 8pt 容差；右侧图标独立 32×32 hit area |
| 始终可见，无 auto-hide | |
| 名字 tap | `collapseToList()`（弹窗开时副作用关弹窗） + `Haptics.commit()` |
| 右侧图标 tap | toggle 弹窗 + `Haptics.commit()` |
| matchedGeometryEffect | id = `WarmKey`；从 row 圆点+名字 morph 到 capsule |

### 5.4 弹窗终端 sheet

| 属性 | 值 |
|---|---|
| 呈现方式 | `.sheet(isPresented:) { PopupTerminalView() }` |
| 高度 | `.presentationDetents([.fraction(0.88)])` |
| Grabber | `.presentationDragIndicator(.visible)` |
| 背景 | `.regularMaterial` |
| 圆角 | 16pt（系统 sheet 默认） |
| 内容 | TerminalHost（占满）+ InputBar（底部） |
| 无 header / 无路径栏 / 无 ✕ | shell prompt 自带 cwd echo |
| ScrollbackWheelOverlay | 不渲染（direct mode） |
| ArcSwitcherOverlay | 不渲染 |
| Special keys / 输入 / 发送 / 长按麦克风 | 全部生效（InputBar 完整复用） |

### 5.5 Arc switcher 实时预览

| 阶段 | `arcPreviewKey` | 屏幕显示 |
|---|---|---|
| 静止 | nil | `activeKey` 的 terminal |
| 拖动开始 | 设为 `activeKey` | 同 active |
| 焦点变化 | 跟随 arc 焦点 | 预览的 key 的 terminal（实时） |
| 松手 + 切换 | `enter(target)` + 置 nil | 提交后的 active |
| 松手 + 未切换 | 置 nil | 原 active |

```swift
// DrawerListView 渲染层（一行改动）
let displayKey = appState.arcPreviewKey ?? appState.activeKey
ForEach(warmTerminals, id: \.key) { key, _ in
    TerminalHostView(session: …)
        .opacity(key == displayKey ? 1 : 0)
        .allowsHitTesting(key == displayKey && appState.arcPreviewKey == nil)
}
```

预览态：标题 capsule 文字跟随 displayKey 实时更新，`.contentTransition(.opacity)` + 0.12s ease。InputBar 视觉保留但冻结输入。ScrollbackWheelOverlay 隐藏。

### 5.6 InputBar 布局重整

| 元素 | 旧 | 新 |
|---|---|---|
| 键盘 toggle | 40×16（堆叠顶部） | 40×40（独立按钮） |
| ⛶ 放大 toggle | 40×16（堆叠底部） | 移入 text field 内左上角，14×14 |
| × 删除 toggle | text field 右上角，14×14 | 不变 |
| mic | 40×40 | 不变 |
| send / paperclip | 40×40 | 不变 |

⛶ 始终可见（无论 text 是否为空）；× 仅在有 text 时显示（沿用现有）。

## 6. 数据流走读

### A. 创建并激活一个 SSH 直连

```
User tap 底部 + 按钮
 └─ confirmationDialog: "新建 SSH 直连终端"
 └─ sheet 收集 name + cwd?
 └─ AppState.createDirectShell(name:, cwd:) -> UUID
     └─ directShells.append(DirectShell(...))
     
Row 出现在 drawer，未激活

User tap 圆点
 └─ AppState.activate(.direct(uuid)) async
     ├─ 圆点切到 spinner，UI 显示协商中
     ├─ TerminalSession(mode: .directShell(cwd), config, password)
     ├─ session.onClose 闭包 wired
     ├─ warmTerminals[.direct(uuid)] = session
     ├─ activationOrder.append(.direct(uuid))
     ├─ session.start(cols, rows) → SSH 协商 → PTY → `cd <cwd>; clear`
     └─ 圆点切到实心 accent，row 强调动画

User tap row 主区域
 └─ AppState.enter(.direct(uuid))
     └─ activeKey = .direct(uuid)
     └─ Drawer morph + capsule 展示
```

### B. 创建 tmux 会话

```
User tap 底部 + 按钮
 └─ "新建 tmux 会话" → sheet 收集 name
 └─ AppState.createTmuxSession(name:) async
     └─ SSHTmuxClient.createSession(name:)  // 服务端 tmux new-session -d
     └─ pollListOnce() → 拉新的 sessions 列表

Row 出现，未激活

User tap 圆点
 └─ AppState.activate(.tmux(newSid)) async
     └─ TerminalSession(mode: .tmuxAttach(newSid), ...)
     └─ session.start → SSH → PTY → `tmux attach -t '$N'`
```

### C. Arc 预览 + 切换

```
User 右边缘起手 drag
 └─ ArcSwitcherOverlay.onChange
     ├─ anchor = startLocation
     ├─ 取 AppState.warmTerminals.keys 的稳定排序作为可切目标
     │  （非已激活的 keys 根本不在列表里）
     ├─ AppState.arcPreviewKey = activeKey  // 预览态开
     └─ 跟随焦点更新 arcPreviewKey + haptic.tap()

Render（每帧）
 └─ DrawerListView 的 ZStack 用 displayKey = arcPreviewKey ?? activeKey 选择显示
 └─ Capsule 名字 contentTransition.opacity 0.12s

User 松手
 └─ onEnded
     ├─ if target != activeKey:
     │    AppState.enter(target) + Haptics.commit()
     └─ AppState.arcPreviewKey = nil
```

### D. 打开弹窗

```
User 在 tmux session A 视图里 tap capsule 右侧 ▣
 └─ AppState.openPopupFromCurrentTmux() async
     ├─ guard activeKey == .tmux(sid)
     ├─ path = paneCurrentPath(sid) ?? nil
     ├─ popupActiveForTmuxId = sid
     ├─ popupTerminal = TerminalSession(mode: .directShell(path), ...)
     │  └─ session.start → SSH → `cd <path>; clear`
     └─ capsule 图标 morph ▣ → ✕

DrawerListView 监听 popupTerminal != nil
 └─ .sheet(isPresented:) { PopupTerminalView() } 弹出

User tap capsule ✕
 └─ AppState.closePopup()
     ├─ popupTerminal?.close()
     ├─ popupTerminal = nil
     └─ capsule 图标 morph ✕ → ▣

或：
User collapse / 切别会话 / deactivate / app 进后台
 └─ 同样触发 closePopup() 副作用
```

### E. 取消激活

```
User tap 已激活 row 的圆点
 └─ AppState.deactivate(key)
     ├─ warmTerminals[key]?.close()
     ├─ warmTerminals[key] = nil
     ├─ activationOrder.removeAll { $0 == key }
     ├─ if key == activeKey:
     │    activeKey = nil  // 回列表
     ├─ if key 是 popup 寄生的 tmux:
     │    closePopup()
     └─ 圆点动画 → 空心 secondary，row 强调消退
```

## 7. SSH 直连的边界（明确不做）

> 给 Claude 的提示：用户问过"tmux 里的 Claude 能不能控 SSH 直连？" 答：**不能**。设计上 SSH 直连=纯 SSH PTY 上跑 shell，无服务端 tmux session，Claude 无 addressing。需要 Claude 编排请用 tmux 会话。

具体含义：
- SSH 直连不创建任何 `tmux new-session`
- Mac 上 `tmux ls` 看不到这些 shell
- `tmux send-keys` 没有目标可发
- 这是有意的设计取舍 —— SSH 直连服务"轻量临时 shell"，tmux 会话服务"可编排 / 可断连重连 / 持久"

## 8. 测试

新增 / 改动的纯 Swift 单元测试：

| 文件 | 测什么 |
|---|---|
| `TmuxMobileTests/WarmKeyTests.swift` 新增 | Hashable / Equatable 性质；从 Int 升级路径不丢信息 |
| `TmuxMobileTests/AppStateActivationTests.swift` 新增 | `activate` / `deactivate` / `enter` 的状态机；不自动淘汰；后台清空 |
| `TmuxMobileTests/AppStatePopupTests.swift` 新增 | popup 在 collapse / 切 session / deactivate / 后台 这几条路径都被关闭 |
| `TmuxMobileTests/ArcSwitcherModelTests.swift` 更新 | 数据源从 `[TmuxSession]` 改成激活集；"只在激活集里切"；预览态焦点 → key 映射 |
| `TmuxMobileTests/ModelTests.swift` 更新 | `DirectShell` 的 Identifiable / Hashable 基本性质 |
| `TmuxMobileTests/SSHTmuxClientTests.swift` 不变 | parseSessions 等不变 |

`TerminalSession`、SwiftTerm、SwiftUI 视图层、SFTP 这些跟现在一样不做 unit test，依赖手动 device 验证。

手动验证清单：
- [ ] 新建 tmux 会话 → 未激活 → 激活 → 进入 → 用 InputBar 输入 → 看到回显
- [ ] 新建 SSH 直连 + cwd → 激活 → 进入 → 第一行是该 cwd 下的 prompt
- [ ] 已激活 2+ row，arc 切换实时预览，松手提交
- [ ] tmux 会话里 capsule ▣ tap → 弹窗起来在 tmux pane_current_path
- [ ] 弹窗里跑 `pwd` 与底层 tmux 一致
- [ ] 弹窗 ✕、capsule ✕、sheet 下拉、collapse、切 session、deactivate 都能关弹窗
- [ ] App 后台 → 前台 → 所有 row 仍在但未激活
- [ ] Direct 模式下 ScrollbackWheelOverlay 不渲染
- [ ] InputBar：⛶ 在 text field 左上角始终可见、键盘按钮 40×40

## 9. 显式不做 / Follow-up

- **SSH 直连的 scrollback**：direct 模式下 `ScrollbackWheelOverlay` 不渲染。未来用 SwiftTerm 自己的 scroll API 包一层。
- **direct shell 持久化**：app 退出全清空，不写盘。
- **`maxWarmSessions` 字段**：保留但 `evictIfNeeded` 改为 no-op。Settings UI Stepper 暂留。下一个清理 PR 一起删。
- **横屏**：仍 portrait-only。
- **direct shell 重名**：允许（UUID 区分）。
- **direct shell 的 cwd 校验**：不做，传给 SSH 让 cd 自己报错。
- **multi-select / 批量激活**：不做。
- **Row 排序**：drawer 排序固定（tmux 在前按 id；direct 在后按创建顺序）。后续可加 lastUsedAt 排序。
- **iPad 适配**：现有就是 portrait-only iPhone-first；iPad 上不专门优化弹窗几何。

## 10. 兼容性 / 迁移

- `activeTerminalId: Int?` → `activeKey: WarmKey?`：所有 callsite 替换。grep `activeTerminalId` 全部跟进。
- `warmTerminals: [Int: ...]` → `[WarmKey: ...]`：同上。
- `expandedSessionId` 的 back-compat alias：可以删，没有外部依赖。
- `expandSession(_ id: Int)` → 拆为 `activate / enter`。callsite 需要重新适配。
- 现有 UserDefaults / Keychain / StateCache 数据：**不动**。`maxWarmSessions` 还能正常读写，只是不再驱动行为。

## 11. 风险

- **TerminalHost ZStack 在 arc 预览时实时切换 opacity** → SwiftTerm 已经做过此类切换（warm pool 本来就这样工作）。低风险。
- **MatchedGeometry 从大横条改成小 capsule** → SwiftUI 自动 morph；做过类似变换；如果 spring 参数不顺再调。
- **Sheet detent `.fraction(0.88)`** → iOS 17 原生支持。
- **手势冲突**：弹窗 sheet 下拉 vs InputBar 内文字 vs 右边缘 arc 手势 → 弹窗时 arc 不渲染，下拉手势在 grabber 区域优先级最高。
- **多激活情况下后台清空 → 前台没 row 是已激活**：行为上 arc 切不动了；用户需要再激活。可以接受（明确告知）。

---

**变更摘要**：

- 新文件：`Models/DirectShell.swift`、`Models/WarmKey.swift`、`Views/PopupTerminalView.swift`、`Views/SessionRow.swift`（如果尚未单独提取）、`TmuxMobileTests/WarmKeyTests.swift`、`TmuxMobileTests/AppStateActivationTests.swift`、`TmuxMobileTests/AppStatePopupTests.swift`
- 重大改动：`Models/AppState.swift`、`Networking/TerminalSession.swift`、`Views/DrawerListView.swift`、`Views/InputBar.swift`、`Views/ArcSwitcherOverlay.swift`、`Views/ArcSwitcherModel.swift`
- 删除：抽屉顶部 "+" header 按钮
- 不动：`SSHClient.swift`、`SSHTmuxClient.swift`（除非新增 method）、`SFTPTransferClient.swift`、`ConnectionConfig.swift`（除可能 deprecate `maxWarmSessions`）
