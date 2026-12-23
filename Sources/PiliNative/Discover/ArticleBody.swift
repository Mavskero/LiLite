import Foundation

struct ArticleSpan: Equatable {
  var value: String, bold = false, italic = false, strike = false
  var url: URL?
  var node: RichNode? = nil
  var formula: String? = nil, fontSize: Double? = nil, hexRGB: UInt32? = nil, lottery = false
  func inline(heading: Bool = false, quote: Bool = false) -> RichNode {
    var n = node ?? RichNode(text: value, target: url.map(RichNode.Target.url))
    n.bold = bold || heading
    n.italic = italic || quote
    n.strike = strike
    return n
  }
}
struct ArticleResource: Equatable {
  typealias Map = [String: Any]
  struct OpusPreview: Equatable {
    let text: String, pictures: [GalleryPicture]
    let aspect: Double
  }
  struct VideoPreview: Equatable {
    let duration: String?, stats: String
  }
  var title: String, detail: String = "", cover: URL?, target: RichNode.Target?
  var opusPreview: OpusPreview? = nil
  var videoPreview: VideoPreview? = nil

  private static func text(_ value: Any?) -> String? {
    if let s = value as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s }
    if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.stringValue }
    if let m = value as? Map { return text(m["text"]) ?? text(m["title"]) }
    return nil
  }
  private static func positiveInteger(_ value: Any?) -> Int64? {
    guard let s = text(value), s.utf8.allSatisfy({ (48...57).contains($0) }),
      let n = Int64(s), n > 0 else { return nil }
    return n
  }
  private static func route(_ v: Any?) -> RichNode.Target? {
    guard let s = text(v) else { return nil }
    if let r = SharedLink.parse(s) { return .route(r) }
    return GalleryPicture.source(s).map(RichNode.Target.url)
  }
  private static func image(_ fields: [Any?]) -> URL? {
    fields.lazy.compactMap { text($0).flatMap(GalleryPicture.source) }.first
  }

  /// Both the lead player and embedded videos can carry a part and a starting time.
  /// Preserve these when the server supplies a bare BV/AV number instead of a full URL.
  private static func video(_ f: Map, card: Map, links: [RichNode.Target]) -> Self {
    let ts = f["video_ts"] as? Map
    let title = [f["title"], f["link_show_text"], f["alt"], card["title"]].lazy.compactMap(text).first
    let cover = image([f["cover"], f["pic"], f["poster"], f["url"]])
    let bvid: String? = {
      guard let bv = text(f["bvid"]), case .video(let id, nil) = SharedLink.parse(bv) else { return nil }
      return id
    }()
    let aid = positiveInteger(f["avid"]) ?? positiveInteger(f["aid"])
    var part = positiveInteger(f["cid"])
    let seconds = positiveInteger(ts?["start_time"]) ?? positiveInteger(f["play_from_time"])
    var start = seconds.flatMap { $0 < Int32.max ? Double($0) : nil }
    func playable(_ link: SharedLink) -> SharedLink? {
      switch link {
      case .positioned(let base, let seconds):
        guard let video = playable(base) else { return nil }
        start = seconds
        return video
      case .archivePart(let base, let cid):
        guard let video = playable(base) else { return nil }
        part = cid
        return video
      case .archive(let id, let page):
        // Mobile jump URLs often contain the AV number even when the BV is available.
        if let bvid, aid == id { return .video(bvid, page) }
        return link
      case .video, .episode, .season, .course: return link
      default: return nil
      }
    }
    var dest: SharedLink?
    for case .route(let link) in links {
      if let match = playable(link) { dest = match; break }
    }
    if dest == nil, let n = positiveInteger(f["epid"]) ?? positiveInteger(f["ep_id"]) {
      dest = .episode(n)
    }
    if dest == nil, let bvid { dest = .video(bvid, nil) }
    if dest == nil, let id = text(f["id"]), let link = SharedLink.parse(id) { dest = playable(link) }
    if dest == nil, aid == nil, let season = positiveInteger(f["ssid"]) { dest = .season(season) }
    if dest == nil, let n = aid ?? positiveInteger(f["id"]) ?? positiveInteger(card["oid"]) {
      dest = .archive(n, nil)
    }
    if let link = dest, let cid = part {
      switch link {
      case .video, .archive: dest = .archivePart(link, cid)
      default: break
      }
    }
    if let link = dest, let start { dest = .positioned(link, start) }
    let target = dest.map(RichNode.Target.route) ?? links.first
    var result = Self(title: title ?? (target == nil ? "视频暂不可用" : "查看视频"),
                      cover: cover, target: target)
    guard target != nil else { return result }
    let stats = (f["stat_infos"] as? [Map] ?? []).compactMap(text)
    var duration = text(ts?["duration_text"]) ?? text(f["duration_text"])
    if duration == nil, let seconds = positiveInteger(ts?["duration"]) ?? positiveInteger(f["duration"]),
      seconds < Int32.max
    {
      duration = clockText(Double(seconds))
    }
    result.videoPreview = VideoPreview(duration: duration, stats: stats.joined(separator: "  "))
    return result
  }

  static func parse(_ card: [String: Any]) -> [Self] {
    typealias M = Map
    let raw = card["type"] as? String ?? ""
    let k = raw.replacingOccurrences(of: "LINK_CARD_TYPE_", with: "").lowercased()
    let isOpus = k == "eva3_opus" || k == "opus"
    let c = card[k] as? M ?? card
    let f = c["info"] as? M ?? c
    let links = [
      f["jump_url"], f["jump_uri"], f["uri"], f["link"], c["jump_url"], c["jump_uri"],
      c["resource_url"], f["resource_url"], card["jump_url"], card["resource_url"],
    ].compactMap(route)
    let restricted = [f, c, card].contains { value in
      value["is_only_fans"] as? Bool == true || value["block"] is M
    }
    let removedUser = k == "eva3_user" && f["is_remove_account"] as? Bool == true
    if k == "item_null" || removedUser || restricted {
      let title = [f["title"], f["text"], f["link_show_text"], card["title"]].lazy.compactMap(text).first
      let fallback = removedUser ? "账号已注销" : (restricted ? "内容受限" : "内容已失效")
      let target = removedUser || k == "item_null" ? nil : links.first
      return [Self(title: title ?? fallback, cover: nil, target: target)]
    }
    if ["eva3_video", "video", "archive", "ugc"].contains(k) {
      return [video(f, card: card, links: links)]
    }
    if isOpus {
      // The compact variant can carry just link_show_text and the outer oid.
      // Try each field independently: an empty string or JSON null is not a link.
      let title = [
        f["title"], f["link_show_text"], c["title"], c["link_show_text"], card["title"],
        f["name"], f["text"],
      ].lazy.compactMap(text).first
      var target = links.first
      if target == nil {
        let ids = [f["opus_id"], c["opus_id"], card["oid"], f["id"], c["id"]]
        if let oid = ids.lazy.compactMap(positiveInteger).first { target = .route(.opus(String(oid))) }
      }
      guard title != nil || target != nil else { return [] }
      var resource = Self(title: title ?? "查看动态", cover: nil, target: target)
      let media = f["pics"] as? [M] ?? []
      let pictures = media.compactMap(GalleryPicture.init)
      let summary = text(f["content"]) ?? text(f["summary"]) ?? text(f["desc"]) ?? ""
      let author = text(f["author_name"]) ?? text((f["author"] as? M)?["name"])
      resource.detail = [author, text(f["view"]), text(f["reply"])].compactMap { $0 }
        .joined(separator: " · ")
      let cover = text(f["cover"]) ?? (f["covers"] as? [String])?.first
      resource.cover = pictures.first?.url ?? cover.flatMap(GalleryPicture.source)
      if !pictures.isEmpty || !summary.isEmpty {
        // Reserve the row height before images arrive. Opus dimensions can be strings.
        let width = positiveInteger(media.first?["width"]) ?? 0
        let height = positiveInteger(media.first?["height"]) ?? 0
        let aspect = width > 0 && height > 0 ? Double(width) / Double(height) : 1
        resource.opusPreview = .init(
          text: summary, pictures: pictures, aspect: min(2, max(0.75, aspect)))
      }
      return [resource]
    }
    if k == "goods" {
      return (c["items"] as? [M] ?? []).compactMap { i in
        guard let n = text(i["name"]) else { return nil }
        return .init(
          title: n,
          detail: [i["price"], i["brief"], i["jump_desc"]].compactMap(text).joined(
            separator: " · "), cover: text(i["cover"]).flatMap(GalleryPicture.source),
          target: route(i["jump_url"]))
      }
    }
    let user = f["user"] as? M
    var title = [
      f["title"], f["name"], f["text"], f["link_show_text"], user?["name"], c["title"],
      card["title"], (f["match_info"] as? M)?["title"],
    ].lazy.compactMap(text).first
    var target = links.first
    switch k {
    case "comment", "eva3_comment":
      let source = f["source"] as? M
      let content = f["content"] as? M
      let words = content.map { ArticleBody.spans($0).map(\.value).joined() }
      let message = [words, content?["raw_text"], f["content"], f["message"]].lazy.compactMap(text).first
      let author = text(user?["name"]) ?? text(f["user_name"])
      let heading = author.map { $0 + " 的评论" } ?? "引用评论"
      if let oid = positiveInteger(source?["oid"]),
        let type = positiveInteger(source?["reply_biz_type"]).flatMap(Int.init(exactly:)),
        let reply = positiveInteger(f["id"]) ?? positiveInteger(f["rpid"])
      {
        let root = positiveInteger(f["root"]) ?? reply
        target = .route(.replies(oid, type, root, root == reply ? nil : reply))
      }
      let detail = [heading, text(source?["title"])].compactMap { $0 }.joined(separator: " · ")
      return [Self(title: message ?? title ?? heading, detail: detail,
                   cover: image([user?["face"], source?["cover"]]),
                   target: target ?? route(source?["jump_url"]))]
    case "vote", "eva3_vote":
      title = title ?? "投票"
      if let n = positiveInteger(f["vote_id"]) ?? positiveInteger(card["oid"]) { target = .vote(n) }
    case "eva3_user":
      if let n = [user?["mid"], f["mid"], card["oid"]].lazy.compactMap(positiveInteger).first {
        target = .route(.creator(n))
        title = title ?? "查看 UP 主"
      }
    case "topic":
      if let n = positiveInteger(f["id"]) { target = .route(.topic(n)) }
    case "music": if target == nil, let n = positiveInteger(f["id"]) { target = .route(.song(n)) }
    case "live": if target == nil, let n = positiveInteger(f["id"]) { target = .route(.room(n)) }
    default: break
    }
    guard let title = title ?? (target == nil ? nil : "查看详情") else { return [] }
    let pic = image([f["cover"], f["poster"], user?["face"], f["face"],
                     (f["covers"] as? [String])?.first, (f["pics"] as? [M])?.first?["src"]])
    let detail = [
      f["desc_first"], f["content"], (f["author"] as? M)?["name"], f["desc"], f["desc1"],
      f["desc2"], f["desc_second"], f["label"], f["author_name"], f["view"], f["reply"],
      f["stat_text"], f["sub_text"], (f["source"] as? M)?["desc"],
    ].compactMap(text).joined(separator: " · ")
    return [.init(title: title, detail: detail, cover: pic, target: target)]
  }
}
enum ArticleBlock: Equatable {
  case card(ArticleResource)
  case paragraph([ArticleSpan])
  case heading([ArticleSpan])
  case quote([ArticleSpan])
  case code(String)
  case image(URL, String)
  case motion(GalleryPicture, String)
  var picture: GalleryPicture? {
    switch self {
    case .image(let u, _): return .init(u)
    case .motion(let p, _): return p
    default: return nil
    }
  }
  case divider
}
enum ArticleBody {
  typealias Object = [String: Any]
  // Without each of the EVA3 flags the server may replace that card with ITEM_NULL.
  static let opusFeatures = [
    "htmlNewStyle", "articleEnhance", "cardsEnhance", "ugcDelete", "editable",
    "eva3CardOpus", "eva3CardVideo", "eva3CardComment", "eva3CardVote", "eva3CardUser",
  ].joined(separator: ",")

  // A footer alone does not count as readable content.
  static func attribution(_ info: Object) -> (notice: String, number: String)? {
    func field(_ key: String) -> String {
      (info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
    let left = field("left_text"), number = field("right_text")
    let notice = left.isEmpty ? field("text") : left
    return notice.isEmpty && number.isEmpty ? nil : (notice, number)
  }

  /// Preserve the order of standalone resources around the main paragraphs.
  static func module(_ module: Object) -> [ArticleBlock] {
    if let rows = (module["module_content"] as? Object)?["paragraphs"] as? [Object] {
      return opus(rows)
    }
    if let source = module["module_reprint_source"] as? Object {
      if let original = source["source_opus"] as? Object {
        var card: Object = ["type": "eva3_opus", "eva3_opus": original]
        card["oid"] = source["source_oid"]
        return ArticleResource.parse(card).map(ArticleBlock.card)
      }
      if let text = source["text"] as? String, !text.isEmpty { return [.paragraph([.init(value: text)])] }
    }
    if let items = (module["module_extend"] as? Object)?["items"] as? [Object] {
      return items.flatMap { ArticleResource.parse(["type": "common", "common": $0]) }.map(ArticleBlock.card)
    }
    if let paywall = module["module_paywall"] as? Object {
      let hint = (paywall["hint_text"] as? String).flatMap { $0.isEmpty ? nil : $0 }
      return [.card(.init(title: hint ?? "后续内容需解锁", cover: nil, target: nil))]
    }
    for kind in ["topic", "dispute", "item_null"] {
      if let info = module["module_" + kind] as? Object {
        return ArticleResource.parse(["type": kind, kind: info]).map(ArticleBlock.card)
      }
    }
    return []
  }
  static func spans(_ node: Object) -> [ArticleSpan] {
    (node["nodes"] as? [Object] ?? []).compactMap { n in
      let w = n["word"] as? Object
      let r = n["rich"] as? Object
      let style = (w?["style"] ?? r?["style"]) as? Object
      let rich = r.flatMap(RichNode.parse)
      guard
        let text =
          (w?["words"] ?? rich?.text ?? r?["text"] ?? r?["orig_text"]
          ?? (n["formula"] as? Object)?["latex_content"]) as? String, !text.isEmpty
      else { return nil }
      return ArticleSpan(
        value: text, bold: style?["bold"] as? Bool ?? false,
        italic: style?["italic"] as? Bool ?? false,
        strike: style?["strikethrough"] as? Bool ?? false,
        url: (r?["jump_url"] as? String).flatMap(httpsURL),
        node: rich.flatMap { $0.target == nil && $0.emote == nil ? nil : $0 },
        formula: (n["formula"] as? Object)?["latex_content"] as? String,
        fontSize: (w?["font_size"] as? NSNumber)?.doubleValue
          ?? ["small": 13.0, "xxLarge": 24.0][
            (w?["font_level"] ?? style?["font_level"]) as? String ?? ""],
        hexRGB: (w?["color"] as? String).flatMap {
          $0.count == 7 && $0.hasPrefix("#") ? UInt32($0.dropFirst(), radix: 16) : nil
        }, lottery: r?["type"] as? String == "RICH_TEXT_NODE_TYPE_LOTTERY")
    }
  }
  /// The older /x/article/view type 3 format is Quill ops, not the HTML version of the article.
  static func legacyOps(_ values: [Object]) -> [ArticleBlock] {
    var blocks = [ArticleBlock]()
    var line = [ArticleSpan]()
    func emit() {
      if !line.isEmpty {
        blocks.append(.paragraph(line))
        line = []
      }
    }
    for op in values {
      let attr = op["attributes"] as? Object ?? [:]
      if let raw = op["insert"] as? String {
        let parts = raw.components(separatedBy: "\n")
        for (i, part) in parts.enumerated() {
          if i > 0 { emit() }
          if !part.isEmpty {
            line.append(
              .init(
                value: part, bold: attr["bold"] as? Bool == true,
                italic: attr["italic"] as? Bool == true, strike: attr["strike"] as? Bool == true,
                url: (attr["link"] as? String).flatMap(httpsURL)))
          }
        }
        continue
      }
      guard let embeds = op["insert"] as? Object else { continue }
      emit()
      for key in [
        "article-card", "video-card", "vote-card", "live-card", "goods-card", "mall-card",
      ] {
        guard let value = embeds[key] as? Object else { continue }
        if key == "video-card" {
          blocks += ArticleResource.parse(["type": "video", "video": value]).map(ArticleBlock.card)
          break
        }
        let id = (value["id"] as? String) ?? (value["id"] as? NSNumber)?.stringValue ?? ""
        let target: RichNode.Target?
        switch key {
        case "article-card":
          target = SharedLink.parse(id).map(RichNode.Target.route)
            ?? Int64(id).flatMap { $0 > 0 ? RichNode.Target.route(.article($0)) : nil }
        case "vote-card": target = Int64(id).flatMap { $0 > 0 ? RichNode.Target.vote($0) : nil }
        case "live-card":
          target = Int64(id).flatMap { $0 > 0 ? RichNode.Target.route(.room($0)) : nil }
        default: target = (value["jump_url"] as? String).flatMap(httpsURL).map(RichNode.Target.url)
        }
        let title =
          (value["alt"] as? String) ?? [
            "article-card": "专栏", "live-card": "直播", "vote-card": "投票",
            "goods-card": "商品", "mall-card": "商品",
          ][key] ?? "查看内容"
        blocks.append(
          .card(
            .init(
              title: title, cover: (value["url"] as? String).flatMap(GalleryPicture.source),
              target: target)))
        break
      }
    }
    emit()
    return blocks
  }
  static func opus(_ rows: [Object], depth: Int = 0) -> [ArticleBlock] {
    guard depth < 16 else { return [] }
    var out: [ArticleBlock] = []
    for i in rows {
      if let h = i["heading"] as? Object {
        let a = spans(h)
        if !a.isEmpty { out.append(.heading(a)) }
      }
      if let t = i["text"] as? Object {
        let a = spans(t)
        if !a.isEmpty { out.append((i["para_type"] as? Int) == 4 ? .quote(a) : .paragraph(a)) }
      }
      if let pic = i["pic"] as? Object {
        for p in pic["pics"] as? [Object] ?? [pic] {
          if let photo = GalleryPicture(p) {
            let caption =
              (p["desc"] as? String).flatMap { $0.isEmpty ? nil : $0 }
              ?? (p["comment"] as? String) ?? ""
            out.append(photo.motion == nil ? .image(photo.url, caption) : .motion(photo, caption))
          }
        }
      }
      if let line = i["line"] as? Object {
        if let url = ((line["pic"] as? Object)?["url"] as? String).flatMap(httpsURL) {
          out.append(.image(url, ""))
        } else {
          out.append(.divider)
        }
      }
      if let code = (i["code"] as? Object)?["content"] as? String { out.append(.code(code)) }
      if let quote = (i["blockquote"] as? Object)?["children"] as? [Object] {
        out += opus(quote, depth: depth + 1).map {
          if case .paragraph(let s) = $0 { return .quote(s) }
          return $0
        }
      }
      if let list = i["list"] as? Object {
        for element in list["items"] as? [Object] ?? [] {
          var a = spans(element)
          if !a.isEmpty {
            a.insert(.init(value: (element["order"] as? Int).map { "\($0). " } ?? "• "), at: 0)
            out.append(.paragraph(a))
          }
        }
        for child in list["children"] as? [Object] ?? [] {
          out += opus(child["children"] as? [Object] ?? [], depth: depth + 1)
        }
      }
      if let card = (i["link_card"] as? Object)?["card"] as? Object {
        let cards = ArticleResource.parse(card)
        if !cards.isEmpty {
          out += cards.map(ArticleBlock.card)
        } else if let title = card["title"] as? String {
          out.append(.paragraph([.init(value: title)]))
        }

      }
    }
    return out
  }
}
