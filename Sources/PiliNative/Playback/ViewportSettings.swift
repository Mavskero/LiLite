import SwiftUI

struct ViewportSettings: View {
  @AppStorage("player.bottomProgress") private var progress = 0
  @AppStorage("player.longControls") private var longer = false
  @AppStorage(ControlsAutoHide.key) private var hideDelay = ControlsAutoHide.standard
  @AppStorage(UpscaleSession.key) private var upscaleMode = 0
  @AppStorage("player.shrink") private var shrink = true
  @AppStorage("player.edgeToEdge") private var edges = false
  var body: some View {
    Form {
      Section {
        Picker(selection: $progress) {
          ForEach(ViewportProgress.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
        } label: {
          SettingsRowLabel(title: "底部进度条", symbol: "minus", color: .pink)
        }.settingAnchor("ViewportSettings/底部进度条")
        Picker(selection: $hideDelay) {
          ForEach(ControlsAutoHide.choices, id: \.self) { Text(ControlsAutoHide.label($0)).tag($0) }
        } label: {
          SettingsRowLabel(title: "控件自动隐藏", symbol: "eye.slash", color: .indigo)
        }.settingAnchor("ViewportSettings/控件自动隐藏")
        SettingToggle(title: "延长播放控件显示时间", symbol: "timer", color: .orange, isOn: $longer)
          .settingAnchor("ViewportSettings/延长播放控件显示时间")
      } header: {
        Text("播放控件")
      } footer: {
        Text("点击画面显示播放控件，播放时到时自动隐藏；暂停时不隐藏。「延长」开启时至少 30 秒，便于切换控件焦点")
      }
      Section("画面") {
        Picker(selection: $upscaleMode) {
          ForEach(UpscaleMode.allCases) { Text($0.label).tag($0.rawValue) }
        } label: {
          SettingsRowLabel(title: "番剧与国创超分辨率", symbol: "wand.and.stars", color: .purple)
        }.settingAnchor("ViewportSettings/番剧与国创超分辨率")
        SettingToggle(title: "双指允许缩小画面", symbol: "arrow.down.right.and.arrow.up.left", color: .teal, isOn: $shrink)
          .settingAnchor("ViewportSettings/双指允许缩小画面")
        SettingToggle(title: "播放画面延伸到屏幕边缘", symbol: "rectangle.expand.vertical", color: .blue, isOn: $edges)
          .settingAnchor("ViewportSettings/播放画面延伸到屏幕边缘")
      }
    }.navigationTitle("画面与控件").navigationBarTitleDisplayMode(.inline)
  }
}

struct ViewportAspect: Layout {
  let expanded: Bool
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let w = max(1, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 320)
    if expanded {
      // Fullscreen takes whatever height it is offered, down to none: answering 16:9 to a zero
      // proposal made a stack measure it as rigid and give it only its share of the screen.
      return CGSize(width: w, height: proposal.height.flatMap { $0.isFinite ? max(0, $0) : nil } ?? (w * 9 / 16))
    }
    let h = proposal.height.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? (w * 9 / 16)
    return CGSize(width: w, height: min(h, w * 9 / 16))
  }
  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(
      at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
  }
}

struct PlaybackEdgeInsets: ViewModifier {
  var fullscreen = false
  @AppStorage("player.edgeToEdge") private var edges = false
  func body(content: Content) -> some View {
    // Fullscreen, the picture always fills the screen (the reference player's look); its
    // controls keep to the window's safe area themselves (Theater reads `WindowMetrics`).
    content.ignoresSafeArea(
      .container, edges: fullscreen ? .all : edges ? [.top, .horizontal] : []
    )
    .statusBarHidden(edges || fullscreen)
  }
}

/// How long the player's controls stay up after a tap while playing (画面与控件 → 控件自动隐藏).
enum ControlsAutoHide {
  static let key = "player.hideDelay"
  static let standard = 3.0
  /// 0 = never hide by itself.
  static let choices: [Double] = [2, 3, 5, 8, 10, 15, 30, 60, 0]
  static func label(_ v: Double) -> String { v == 0 ? "不自动隐藏" : v.formatted() + " 秒" }
  static func seconds(_ stored: Double, longer: Bool) -> Double {
    let v = stored.isFinite ? min(60, max(0, stored)) : standard
    if v == 0 { return 0 }
    return longer ? max(30, v) : v
  }
}
