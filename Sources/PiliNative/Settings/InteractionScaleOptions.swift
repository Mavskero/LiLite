import SwiftUI

struct PlaybackEntryOptions: View {
  @AppStorage(InterfaceInteraction.preinitialize) private var early = false
  @AppStorage(InterfaceInteraction.pauseWhenBackground) private var pause = false
  var body: some View {
    Toggle(isOn: $early) {
      Text("提前载入播放器")
      Text("进入详情页前先准备播放器，起播更快但更耗流量").font(.caption).foregroundStyle(.secondary)
    }.settingAnchor("PlayerPreferencePanel/提前载入播放器")
    Toggle(isOn: $pause) {
      Text("切到后台时暂停视频")
      Text("返回时继续播放，画中画和后台收听除外").font(.caption).foregroundStyle(.secondary)
    }.settingAnchor("PlayerPreferencePanel/切到后台时暂停视频")
  }
}
struct InteractionScaleOptions: View {
  @AppStorage(InterfaceInteraction.horizontal) private var threshold = 24.0
  @AppStorage(BackSwipe.widthKey(.outer, .left)) private var outerLeft = BackSwipe.defaultWidth(.outer, .left)
  @AppStorage(BackSwipe.widthKey(.outer, .right)) private var outerRight = BackSwipe.defaultWidth(.outer, .right)
  @AppStorage(BackSwipe.widthKey(.inner, .left)) private var innerLeft = BackSwipe.defaultWidth(.inner, .left)
  @AppStorage(BackSwipe.widthKey(.inner, .right)) private var innerRight = BackSwipe.defaultWidth(.inner, .right)
  @AppStorage(BackSwipe.triggerKey) private var backTrigger = BackSwipe.defaultTrigger
  @AppStorage(InterfaceInteraction.displacement) private var displacement = 20.0
  @AppStorage(InterfaceInteraction.trigger) private var trigger = InterfaceInteraction.defaultTrigger
  @AppStorage(InterfaceInteraction.refreshHaptics) private var refreshHaptics = true
  @AppStorage(InterfaceInteraction.backHaptics) private var backHaptics = true
  @AppStorage(InterfaceInteraction.scale) private var scale = 1.0
  @AppStorage(MainColumnSwipe.key) private var swipeColumns = false
  @AppStorage(RotationLimit.compactKey) private var compactRotation = RotationLimit.free.rawValue
  @AppStorage(RotationLimit.largeKey) private var largeRotation = RotationLimit.free.rawValue
  @State private var proposed = 1.0
  var body: some View {
    Form {
      Section {
        SettingSlider(title: "比例", value: $proposed, range: 0.5...2, step: 0.05)
          .settingAnchor("InteractionScaleOptions/比例")
        Button("应用缩放") { withAnimation { scale = proposed } }
          .frame(maxWidth: .infinity)
          .disabled(abs(proposed - scale) < 0.001)
          .settingAnchor("InteractionScaleOptions/应用缩放")
      } header: {
        Text("界面缩放")
      } footer: {
        Text("缩放整个界面的元素大小，点“应用缩放”后生效。")
      }.settingAnchor("InteractionScaleOptions/界面缩放")
      Section {
        EdgeWidthSlider(screen: .outer, side: .left, value: $outerLeft, range: BackSwipe.widths)
          .settingAnchor("InteractionScaleOptions/外屏左侧侧滑宽度")
        EdgeWidthSlider(screen: .outer, side: .right, value: $outerRight, range: BackSwipe.widths)
          .settingAnchor("InteractionScaleOptions/外屏右侧侧滑宽度")
        EdgeWidthSlider(screen: .inner, side: .left, value: $innerLeft, range: BackSwipe.widths)
          .settingAnchor("InteractionScaleOptions/内屏左侧侧滑宽度")
        EdgeWidthSlider(screen: .inner, side: .right, value: $innerRight, range: BackSwipe.widths)
          .settingAnchor("InteractionScaleOptions/内屏右侧侧滑宽度")
        SettingSlider(title: "返回触发距离", value: $backTrigger, range: BackSwipe.triggers, step: 1) { $0.formatted() + " 点" }
          .settingAnchor("InteractionScaleOptions/返回触发距离")
        Toggle("触感反馈", isOn: $backHaptics)
          .settingAnchor("InteractionScaleOptions/侧滑返回触感反馈")
      } header: {
        Text("返回手势")
      } footer: {
        Text("从左侧或右侧边缘向内滑动时，页面保持静止。松手时达到返回触发距离才会返回，滑回触发距离以内再松手可取消。开启触感反馈后，滑到触发距离时会轻震一下。窄窗格的触发距离按比例缩短。\n\n返回时优先收起键盘、退出全屏或关闭当前弹层，再返回上一页。\n\n左右两侧和内外屏的感应宽度可以分别设置。iPhone Duo 展开后和 iPad 使用内屏设置。内屏左侧默认加宽 40%，为保护壳边框留出空间。拖动滑杆时，半透明区域会显示实际感应宽度。")
      }
      Section {
        SettingSlider(title: "起始距离", value: $threshold, range: 0...200, step: 1) { $0.formatted() + " 点" }
          .settingAnchor("InteractionScaleOptions/起始距离")
        Toggle("首页横滑切换栏目", isOn: $swipeColumns)
          .settingAnchor("InteractionScaleOptions/首页横滑切换栏目")
      } header: {
        Text("横向滑动")
      } footer: {
        Text("手指横向移动超过这个距离后才开始切换页面，数值越大越不容易误触。开启「首页横滑切换栏目」后，在首页、动态、我的之间横滑切换，首页分区改为点选切换。")
      }.settingAnchor("InteractionScaleOptions/横向滑动")
      Section {
        Picker("外屏 / iPhone", selection: $compactRotation) {
          ForEach(RotationLimit.allCases) { Text($0.label).tag($0.rawValue) }
        }.settingAnchor("InteractionScaleOptions/外屏自动旋转")
        Picker("内屏 / iPad", selection: $largeRotation) {
          ForEach(RotationLimit.allCases) { Text($0.label).tag($0.rawValue) }
        }.settingAnchor("InteractionScaleOptions/内屏自动旋转")
      } header: {
        Text("自动旋转")
      } footer: {
        Text("屏蔽不需要的方向，例如选「仅横屏」后只响应左右两个横屏方向。内屏和 iPad 上，iOS 可能不采纳应用的方向限制（系统按全屏可调窗口处理），此时请配合控制中心的方向锁定。")
      }.settingAnchor("InteractionScaleOptions/自动旋转")
      Section {
        SettingSlider(title: "指示器高度", value: $displacement, range: 10...100, step: 10) { $0.formatted() + " 点" }
          .settingAnchor("InteractionScaleOptions/指示器高度")
        SettingSlider(title: "触发距离", value: $trigger, range: InterfaceInteraction.triggers, step: 5) { $0.formatted() + " 点" }
          .settingAnchor("InteractionScaleOptions/触发距离")
        Toggle("触感反馈", isOn: $refreshHaptics)
          .settingAnchor("InteractionScaleOptions/下拉刷新触感反馈")
      } header: {
        Text("下拉刷新")
      } footer: {
        Text("下拉超过触发距离后松手才会刷新，数值越大越不容易误触。开启触感反馈后，拉到刷新位时震动一下。")
      }.settingAnchor("InteractionScaleOptions/下拉刷新")
      Section {
        Button("恢复默认", role: .destructive) {
          withAnimation {
            threshold = 24
            BackSwipe.resetWidths()
            outerLeft = BackSwipe.defaultWidth(.outer, .left)
            outerRight = BackSwipe.defaultWidth(.outer, .right)
            innerLeft = BackSwipe.defaultWidth(.inner, .left)
            innerRight = BackSwipe.defaultWidth(.inner, .right)
            backTrigger = BackSwipe.defaultTrigger
            displacement = 20
            trigger = InterfaceInteraction.defaultTrigger
            refreshHaptics = true
            backHaptics = true
            proposed = 1; scale = 1
            swipeColumns = false
            compactRotation = RotationLimit.free.rawValue
            largeRotation = RotationLimit.free.rawValue
          }
        }.frame(maxWidth: .infinity)
      }
    }.navigationTitle("界面与手势").onChange(of: scale, initial: true) { _, v in proposed = InterfaceInteraction.interfaceScale(v) }
    .onChange(of: "\(compactRotation):\(largeRotation)") { _, _ in TheaterOrientation.refreshAll() }
  }
}
struct PlaybackCover: View {
  let title: String, url: URL?, enabled: Bool, play: () -> Void
  var body: some View {
    ZStack {
      Color.black
      if let url {
        SiteThumbnail(url: url) {
          $0.resizable().scaledToFit()
        } placeholder: {
          Color.clear
        }
      }
      Button(action: play) {
        Image(systemName: "play.circle.fill").font(.system(size: 52)).symbolRenderingMode(.palette)
          .foregroundStyle(.white, .black.opacity(0.65))
      }.buttonStyle(.plain).disabled(!enabled).accessibilityLabel("播放" + title)
    }.clipped()
  }
}
