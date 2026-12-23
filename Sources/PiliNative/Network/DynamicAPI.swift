import Foundation

struct TopicLink: Decodable, Identifiable, Hashable {
  let id: Int64, name: String
  var description: String? = nil
  var view: Int64? = nil, discuss: Int64? = nil
}
/// The video-like attachment of a moment (an upload, a collection, an episode or a course), shown
/// as a full-width cover like the original client's videoSeasonWidget.
struct MomentVideo {
  let title: String, cover: URL?, duration: String?, plays: String?, danmaku: String?,
    badge: String?, route: SharedLink, preview: Video?
  init?(_ major: [String: Any], author: String?) {
    typealias Map = [String: Any]
    func text(_ v: Any?) -> String? {
      if let s = v as? String, !s.isEmpty { return s }
      if let n = v as? NSNumber { return n.stringValue }
      return nil
    }
    func number(_ v: Any?) -> Int64? {
      ((v as? NSNumber)?.int64Value ?? (v as? String).flatMap(Int64.init)).flatMap { $0 > 0 ? $0 : nil }
    }
    func jump(_ v: Any?) -> SharedLink? {
      guard var s = v as? String, !s.isEmpty else { return nil }
      if s.hasPrefix("//") { s = "https:" + s }
      return SharedLink.parse(s)
    }
    for key in ["archive", "ugc_season", "pgc", "courses"] {
      guard let card = major[key] as? Map else { continue }
      let bvid = (card["bvid"] as? String).flatMap { SharedLink.parse($0) != nil ? $0 : nil }
      let route: SharedLink?
      switch key {
      case "pgc":
        route = number(card["epid"]).map(SharedLink.episode) ?? jump(card["jump_url"])
          ?? number(card["season_id"]).map(SharedLink.season)
      case "courses":
        route = jump(card["jump_url"]) ?? number(card["season_id"] ?? card["id"]).map { .course($0, false) }
      default:
        route = bvid.flatMap(SharedLink.parse) ?? jump(card["jump_url"])
          ?? number(card["aid"]).map { .archive($0, nil) }
      }
      guard let route else { continue }
      let stat = card["stat"] as? Map
      title = text(card["title"]) ?? "查看视频"
      cover = text(card["cover"]).flatMap(httpsURL)
      duration = text(card["duration_text"])
      plays = text(stat?["play"])
      danmaku = text(stat?["danmaku"])
      badge = text((card["badge"] as? Map)?["text"])
      self.route = route
      preview = bvid.map {
        Video.preview(id: $0, title: text(card["title"]) ?? $0, cover: text(card["cover"]) ?? "", author: author)
      }
      return
    }
    return nil
  }
}
struct DynamicEntry: Identifiable {
  let id: String, author: String, body: String, date: String
  /// Seconds since 1970 (`pub_ts`) and the "IP属地" line, for the detail page header.
  let timestamp: Int64?, location: String?
  /// The attached video, collection, episode or course, if any.
  let card: MomentVideo?
  let opusTitle: String?
  /// The reposted moment's own attachments, shown inside the forwarded band.
  let originalCard: MomentVideo?, originalMedia: [GalleryPicture], originalTopic: TopicLink?,
    originalVote: Int64?, originalHasOpus: Bool, originalDate: String?, originalNavigable: Bool
  /// The reposted moment's other resources (live, music, goods…), without the ones above.
  let originalExtras: MomentResources?
  let signature: ReplyAuthor, originalAuthor: ReplyAuthor?
  let originalAuthorID: Int64?, tag: String?, authorBadge: String?, authorNavigable: Bool
  let forwardCount: Int64?, likeCount: Int64?, commentCount: Int64?
  let shareResource: String?, authorFace: URL?, blockedAttachment: Bool
  let bodyNodes: [RichNode], originalNodes: [RichNode]
  let resources: MomentResources, originalResources: MomentResources?
  let interactionLines: [(type: Int, nodes: [RichNode])]
  let presentation: DynamicModules
  let hasOpus: Bool, opensAsArticle: Bool, originalOpensAsArticle: Bool
  let visible: Bool, foldIDs: [String], foldTitle: String, filterTexts: [String], hasGoods: Bool
  let voteID: Int64?, laterBVID: String?
  let authorID: Int64?, replyOID: Int64?, replyType: Int?
  let media: [GalleryPicture]
  var pictures: [URL] { media.map(\.url) }
  let video: Video?, topic: TopicLink?, originalID: String?, summary: String?,
    liked: Bool, pinned: Bool
  init?(_ dict: [String: Any]) {
    typealias Map = [String: Any]
    func int(_ value: Any?) -> Int64? {
      if let n = value as? NSNumber { return n.int64Value }
      return (value as? String).flatMap(Int64.init)
    }
    guard let id = dict["id_str"] as? String, let m = dict["modules"] as? Map else { return nil }
    self.id = id
    let a = m["module_author"] as? Map ?? [:]
    let d = m["module_dynamic"] as? Map ?? [:]
    author = a["name"] as? String ?? ""
    authorID = int(a["mid"])
    signature = ReplyAuthor(dynamic: a)
    authorBadge = (a["icon_badge"] as? Map)?["text"] as? String
    authorNavigable = (a["type"] as? String).map { $0 == "AUTHOR_TYPE_NORMAL" } ?? true
    tag = (m["module_tag"] as? Map)?["text"] as? String
    let stat = m["module_stat"] as? Map
    commentCount = int((stat?["comment"] as? Map)?["count"])
    forwardCount = int((stat?["forward"] as? Map)?["count"])
    likeCount = int((stat?["like"] as? Map)?["count"])
    date = [a["pub_time"] as? String, a["pub_action"] as? String, authorBadge].compactMap { $0 }
      .filter { !$0.isEmpty }.joined(separator: " · ")
    timestamp = int(a["pub_ts"]).flatMap { $0 > 0 ? $0 : nil }
    location = (a["pub_location_text"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    voteID = int(((d["additional"] as? Map)?["vote"] as? Map)?["vote_id"])
    let major = d["major"] as? Map ?? [:]
    card = MomentResources.restricted(major) ? nil : MomentVideo(major, author: a["name"] as? String)
    opusTitle = ((major["opus"] as? Map)?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    resources = MomentResources(d)
    interactionLines = (((m["module_interaction"] as? Map)?["items"]) as? [Map] ?? []).compactMap {
      item in
      guard let d = item["desc"] as? Map else { return nil }
      var nodes = RichNode.body(d,dynamicID:id)
      if nodes.isEmpty, let text = d["text"] as? String, !text.isEmpty {
        nodes = [RichNode(text: text)]
      }
      return nodes.isEmpty ? nil : (Int(exactly: int(item["type"]) ?? 0) ?? 0, nodes)
    }
    presentation = DynamicModules(m, major: major)
    shareResource = ((dict["basic"] as? Map)?["rid_str"] as? String)
    authorFace = (a["face"] as? String).flatMap(httpsURL)
    blockedAttachment = MomentResources.restricted(major)
    let opus = major["opus"] as? Map ?? [:]
    let fold = m["module_fold"] as? Map ?? [:]
    visible = dict["visible"] as? Bool ?? true
    foldIDs = (fold["ids"] as? [Any] ?? []).compactMap {
      ($0 as? String) ?? ($0 as? NSNumber)?.stringValue
    }
    foldTitle = fold["statement"] as? String ?? "展开折叠的动态"
    let filterFields=MomentFilterFields(current:d,original:((dict["orig"] as? Map)?["modules"] as? Map)?["module_dynamic"] as? Map)
    filterTexts=filterFields.texts;hasGoods=filterFields.goods
    hasOpus = !opus.isEmpty
    let description = d["desc"] as? Map
    let opusSummary = opus["summary"] as? Map
    let primary = RichNode.body(description,dynamicID:id)
    let rawSummaryNodes = primary.isEmpty ? RichNode.body(opusSummary,dynamicID:id) : []
    let rawSummaryText = opusSummary?["text"] as? String
    let cleanedSummary = Self.cleanOpusSummary(nodes: rawSummaryNodes, text: rawSummaryText)
    bodyNodes = primary.isEmpty ? cleanedSummary.nodes : primary
    if let descText = description?["text"] as? String {
      body = descText
    } else if rawSummaryText != nil {
      body = cleanedSummary.text
    } else {
      body = opus["title"] as? String ?? ""
    }
    if let arc = major["archive"] as? Map, let bv = arc["bvid"] as? String {
      video = Video.preview(
        id: bv, title: arc["title"] as? String ?? bv, cover: arc["cover"] as? String ?? "",
        author: a["name"] as? String)
    } else {
      video = nil
    }
    let draw = major["draw"] as? Map
    media = (opus["pics"] as? [Map] ?? draw?["items"] as? [Map] ?? []).compactMap(
      GalleryPicture.init)
    let basic = dict["basic"] as? Map
    replyOID = int(basic?["comment_id_str"]).flatMap { $0 > 0 ? $0 : nil }
    replyType = int(basic?["comment_type"]).flatMap(Int.init(exactly:)).flatMap {
      $0 > 0 ? $0 : nil
    }
    opensAsArticle = Self.needsOpusReader(
      dynamicType: dict["type"] as? String, replyType: replyType, opus: opus,
      hasPlaceholder: cleanedSummary.hadPlaceholder)
    liked = MomentResources.likeStatus(dict) ?? false
    pinned = ((m["module_tag"] as? Map)?["text"] as? String)?.contains("置顶") == true
    if let t = d["topic"] as? Map, let tid = int(t["id"]), let name = t["name"] as? String {
      topic = TopicLink(id: tid, name: name)
    } else {
      topic = nil
    }
    let orig = dict["orig"] as? Map
    originalID = orig?["id_str"] as? String
    let originalModule = (orig?["modules"] as? Map)?["module_dynamic"] as? Map
    let originalVisible = (orig?["visible"] as? Bool) != false
    let originalAvailable =
      originalVisible && !MomentResources.restricted(originalModule?["major"] as? Map ?? [:])
    let srcAuthor = originalAvailable ? (orig?["modules"] as? Map)?["module_author"] as? Map : nil
    originalAuthor = srcAuthor.map(ReplyAuthor.init(dynamic:))
    originalAuthorID = int(srcAuthor?["mid"])
    let origDyn = originalAvailable ? originalModule : nil
    originalResources =
      originalVisible
      ? originalModule.map { MomentResources($0, quotedID: orig?["id_str"] as? String) } : nil
    originalExtras = originalVisible ? originalModule.map { MomentResources($0) } : nil
    let origMajorMap = origDyn?["major"] as? Map ?? [:]
    originalCard = origDyn == nil ? nil : MomentVideo(origMajorMap, author: srcAuthor?["name"] as? String)
    let origOpus = origMajorMap["opus"] as? Map
    originalMedia = (origOpus?["pics"] as? [Map] ?? (origMajorMap["draw"] as? Map)?["items"] as? [Map] ?? [])
      .compactMap(GalleryPicture.init)
    originalHasOpus = origOpus != nil
    if let t = origDyn?["topic"] as? Map, let tid = int(t["id"]), let name = t["name"] as? String {
      originalTopic = TopicLink(id: tid, name: name)
    } else {
      originalTopic = nil
    }
    originalVote = int(((origDyn?["additional"] as? Map)?["vote"] as? Map)?["vote_id"])
    originalNavigable = (srcAuthor?["type"] as? String).map { $0 == "AUTHOR_TYPE_NORMAL" } ?? true
    let origTime = (srcAuthor?["pub_time"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    originalDate = origTime ?? int(srcAuthor?["pub_ts"]).flatMap { $0 > 0 ? MediaStats.published($0) : nil }
    func watched(_ m: Map?) -> String? {
      guard let m, !MomentResources.restricted(m) else { return nil }
      return
        ([m["archive"], m["ugc_season"]].compactMap { $0 as? Map }.compactMap {
          $0["bvid"] as? String
        }).first { SharedLink.parse($0) != nil }
    }
    laterBVID = watched(major) ?? watched(origDyn?["major"] as? Map)
    let origDescription = origDyn?["desc"] as? Map
    let indexed = RichNode.body(origDescription,dynamicID:originalID)
    let origMajor = origDyn?["major"] as? Map
    let origOpusSummary = (origMajor?["opus"] as? Map)?["summary"] as? Map
    let origRawNodes = indexed.isEmpty ? RichNode.body(origOpusSummary,dynamicID:originalID) : []
    let origRawText = origOpusSummary?["text"] as? String
    let origCleaned = Self.cleanOpusSummary(nodes: origRawNodes, text: origRawText)
    let origReplyType = int((orig?["basic"] as? Map)?["comment_type"]).flatMap(Int.init(exactly:)).flatMap {
      $0 > 0 ? $0 : nil
    }
    originalOpensAsArticle = Self.needsOpusReader(
      dynamicType: orig?["type"] as? String, replyType: origReplyType, opus: origOpus,
      hasPlaceholder: origCleaned.hadPlaceholder)
    originalNodes = indexed.isEmpty ? origCleaned.nodes : indexed
    summary =
      (origDyn?["desc"] as? Map)?["text"] as? String
      ?? (origRawText != nil ? origCleaned.text : nil)
      ?? (((origDyn?["major"] as? Map)?["archive"] as? Map)?["title"] as? String)
  }
  private static func isImagePlaceholderLine(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed == "[图片]" || trimmed == "[图片]..." || trimmed == "[图片]…"
  }
  private static func isEllipsisOnly(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed == "..." || trimmed == "…"
  }
  private static func cleanPlainSummaryText(_ text: String) -> (text: String, removed: Bool) {
    let lines = text.components(separatedBy: "\n")
    guard lines.contains(where: isImagePlaceholderLine) else { return (text, false) }
    var kept = [String]()
    var lastWasRemoved = false
    for line in lines {
      if isImagePlaceholderLine(line) {
        lastWasRemoved = true
        continue
      }
      if lastWasRemoved && line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
      if lastWasRemoved && isEllipsisOnly(line) { continue }
      kept.append(line)
      lastWasRemoved = false
    }
    while let first = kept.first, first.trimmingCharacters(in: .whitespaces).isEmpty { kept.removeFirst() }
    while let last = kept.last, last.trimmingCharacters(in: .whitespaces).isEmpty { kept.removeLast() }
    return (kept.joined(separator: "\n"), true)
  }
  /// Bilibili's feed and dynamic detail APIs flatten inline opus image paragraphs into literal
  /// `[图片]` text lines inside `opus.summary` without sending the image URLs (those live in
  /// `/opus/detail`). Detect and strip those placeholders so cards stay readable and open in the
  /// full article reader.
  private static func cleanOpusSummary(nodes: [RichNode], text: String?) -> (
    nodes: [RichNode], text: String, hadPlaceholder: Bool
  ) {
    let textResult = cleanPlainSummaryText(text ?? "")
    let nodesHavePlaceholder = nodes.contains { node in
      node.target == nil && node.emote == nil
        && node.text.components(separatedBy: "\n").contains(where: isImagePlaceholderLine)
    }
    let hadPlaceholder = textResult.removed || nodesHavePlaceholder
    guard hadPlaceholder else { return (nodes, text ?? "", false) }
    var out = [RichNode]()
    var pendingNewline = false
    var removedTail = false
    for node in nodes {
      if node.target == nil && node.emote == nil {
        let trimmed = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
          if node.text.contains("\n") {
            if !out.isEmpty { pendingNewline = true }
          } else if !pendingNewline && !out.isEmpty {
            out.append(node)
          }
          continue
        }
        if isImagePlaceholderLine(trimmed) {
          removedTail = true
          if !out.isEmpty { pendingNewline = true }
          continue
        }
        if removedTail && isEllipsisOnly(trimmed) {
          continue
        }
        let cleaned = cleanPlainSummaryText(node.text)
        if cleaned.removed {
          removedTail = true
          if cleaned.text.isEmpty {
            if !out.isEmpty { pendingNewline = true }
            continue
          }
        } else {
          removedTail = false
        }
        if pendingNewline && !out.isEmpty {
          out.append(RichNode(text: "\n"))
          pendingNewline = false
        }
        var copy = node
        if cleaned.removed {
          copy = RichNode(
            text: cleaned.text, bold: node.bold, italic: node.italic, strike: node.strike)
        }
        out.append(copy)
      } else {
        if pendingNewline && !out.isEmpty {
          out.append(RichNode(text: "\n"))
          pendingNewline = false
        }
        removedTail = false
        out.append(node)
      }
    }
    return (out, textResult.text, true)
  }
  private static func needsOpusReader(
    dynamicType: String?, replyType: Int?, opus: [String: Any]?, hasPlaceholder: Bool
  ) -> Bool {
    guard let opus, !opus.isEmpty else { return false }
    if dynamicType == "DYNAMIC_TYPE_ARTICLE" || replyType == 12 { return true }
    if (opus["summary"] as? [String: Any])?["has_more"] as? Bool == true { return true }
    if let fold = opus["fold_action"] as? [Any], !fold.isEmpty { return true }
    return hasPlaceholder
  }
}
extension BiliAPI {
  func dynamicData(_ path: String, _ q: [String: String], expectedAccount: String? = nil)
    async throws -> [String: Any]
  {
    let bytes = try await fetch(path, q, host: "api.bilibili.com", expectedAccount: expectedAccount)
    guard let root = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
      root["code"] as? Int == 0, let data = root["data"] as? [String: Any]
    else {
      struct Failed: Decodable { let code:Int?; let message:String? }
      let failure=try? JSONDecoder().decode(Failed.self, from:bytes)
      throw ServiceError.readFailure(path,fields:q,code:failure?.code,message:failure?.message ?? "无法加载内容")
    }
    return data
  }
  func dynamics(
    offset: String?, author: Int64? = nil,
    videoOnly: Bool = false, keyword: String = "", feedType: String? = nil,
    followedCreator: Int64? = nil, user: String? = nil
  ) async throws -> Page<DynamicEntry> {
    var fields = [
      "offset": offset ?? "", "type": feedType ?? (videoOnly ? "video" : "all"),
      "features": "itemOpusStyle",
      "timezone_offset": "-480",
    ]
    var path = "/x/polymer/web-dynamic/v1/feed/all"
    if let author {
      path = "/x/polymer/web-dynamic/v1/feed/space"
      fields["host_mid"] = "\(author)"
      if !keyword.isEmpty { fields["q"] = keyword }
    }
    if let followedCreator {
      fields["type"] = nil
      fields["host_mid"] = String(followedCreator)
    }
    let data = try await dynamicData(path, fields, expectedAccount: user)
    if offset == nil, let uid = user, feedType == "all", author == nil,
      followedCreator == nil, let baseline = data["update_baseline"] as? String, !baseline.isEmpty
    {
      UserDefaults.standard.set(baseline, forKey: "social.feed.baseline." + uid)
    }
    let rows = data["items"] as? [[String: Any]] ?? []
    let filter=try MomentListFilter.current()
    let items=rows.compactMap{DynamicEntry($0["dynamic_card_item"] as? [String:Any] ?? $0)}.filter(filter.accepts)
    let next = data["offset"] as? String
    return Page(
      items: items, next: data["has_more"] as? Bool == true && next != offset ? next : nil)
  }
  func dynamic(_ id: String, byAlbum: Bool = false, expectedAccount: String? = nil) async throws
    -> DynamicEntry
  {
    if expectedAccount == "" { try await DeviceActivationService.shared.waitForGuestRefresh() }
    let p = try await dynamicData(
      "/x/polymer/web-dynamic/v1/detail",
      [
        "features": "itemOpusStyle", "timezone_offset": "-480",
        "web_location": "333.1330",
      ].merging(byAlbum ? ["rid": id, "type": "2"] : ["id": id]) { $1 },
      expectedAccount: expectedAccount)
    guard let row = p["item"] as? [String: Any], let entry = DynamicEntry(row) else {
      throw ServiceError("该动态暂不可用")
    }
    return entry
  }
  func dynPost(
    _ path: String, _ body: [String: Any], expectedAccount: String? = nil,
    signedQuery: [String: String]? = nil
  ) async throws
    -> [String: Any]
  {
    guard let user = try await AccountJar.shared.current(), let csrf = user.csrf else {
      throw ServiceError("请先登录")
    }
    if let expectedAccount, user.id != expectedAccount { throw ServiceError("账号已切换") }
    var c = URLComponents()
    c.scheme = "https"
    c.host = "api.bilibili.com"
    c.path = path
    if let signedQuery {
      guard signedQuery["csrf"] == csrf else { throw ServiceError("账号凭据已更新，请重试") }
      c.queryItems = signedQuery.sorted { $0.key < $1.key }.map(URLQueryItem.init)
    } else {
      c.queryItems = [.init(name: "csrf", value: csrf), .init(name: "platform", value: "web")]
    }
    guard let url = c.url else { throw URLError(.badURL) }
    var r = URLRequest(url: url, timeoutInterval: 20)
    r.httpMethod = "POST"
    r.httpShouldHandleCookies = false
    r.setValue(user.header, forHTTPHeaderField: "Cookie")
    r.setValue("https://t.bilibili.com/", forHTTPHeaderField: "Referer")
    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    r.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (d, h) = try await webResponse(r, identity: user)
    guard let result = try JSONSerialization.jsonObject(with: d) as? [String: Any] else {
      throw URLError(.cannotParseResponse)
    }
    guard (h as? HTTPURLResponse)?.statusCode == 200, result["code"] as? Int == 0 else {
      throw ServiceError(result["message"] as? String ?? "操作失败")
    }
    return result["data"] as? [String: Any] ?? [:]
  }
}

extension MomentListFilter{func accepts(_ item:DynamicEntry)->Bool{accepts(texts:item.filterTexts,goods:item.hasGoods)}}
