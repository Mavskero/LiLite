import SwiftUI

struct ReplyEdgeDismiss: ViewModifier {
  var standalone = true
  @AppStorage("reply.edgeDismiss") private var enabled = true
  @Environment(\.dismiss) private var dismiss

  func body(content: Content) -> some View {
    content.background {
      PageEdgeAction(active: standalone && enabled, requiresPresentedOrPushed: true) { dismiss() }
        .frame(width: 0, height: 0)
    }
  }
}

/// Keep the search and its loaded page when Back is pressed during a bulk selection.
struct SelectionCancelBack: ViewModifier {
  let active: Bool
  let cancel: () -> Void
  func body(content: Content) -> some View {
    content
      .navigationBarBackButtonHidden(active)
      .toolbar {
        if active {
          ToolbarItem(placement: .topBarLeading) {
            Button("取消选择", systemImage: "chevron.backward", action: cancel)
          }
        }
      }
      .background {
        PageEdgeAction(active: active, action: cancel).frame(width: 0, height: 0)
      }
  }
}
