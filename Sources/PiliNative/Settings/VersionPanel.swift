import SwiftUI

enum LiLiteProject {
  static let source = URL(string: "https://github.com/Mavskero/LiLite")!
  static let upstream = URL(string: "https://github.com/liuliuya2333/LiLite")!
}

struct VersionPanel: View {
  private var version: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
  }

  var body: some View {
    Form {
      LabeledContent("轻哩 LiLite 个人版", value: version)
      Link("个人版提交记录", destination: LiLiteProject.source.appendingPathComponent("commits/main"))
    }
    .navigationTitle("版本信息")
  }
}
