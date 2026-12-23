#!/bin/bash
# Offline parser checks. Compile the same URL helper and card types used by the reader.
set -euo pipefail
cd "$(dirname "$0")/../Sources/PiliNative"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
  echo 'import Foundation'
  sed -n '/^func httpsURL(_ raw: String)/,/^}/p' Library/Video.swift
  sed -n '/^func clockText(_ seconds: Double)/,/^}/p' Library/Video.swift
} > "$tmp/URL.swift"
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation

typealias Object = ArticleBody.Object
let oid = "1284257026134769687"
let destination = RichNode.Target.route(.opus(oid))
let images: [Object] = [
  ["src": "//i0.hdslb.com/a.jpg", "width": "1920", "height": 1080],
  ["src": "http://i0.hdslb.com/b.jpg"],
]

func card(_ info: Object, outerID: Any = NSNull(), url: Any = NSNull()) -> ArticleResource {
  let value: Object = [
    "type": "LINK_CARD_TYPE_EVA3_OPUS", "oid": outerID,
    "eva3_opus": ["info": info, "resource_url": url],
  ]
  let rows: [Object] = [["link_card": ["card": value]]]
  guard case .card(let result) = ArticleBody.opus(rows).first else { fatalError("Missing opus card") }
  return result
}

let full = card(["title": "A", "content": "B", "pics": images, "block": NSNull(),
                 "jump_url": "//www.bilibili.com/opus/" + oid], outerID: "99")
precondition(full.target == destination && full.opusPreview?.text == "B")
precondition(full.opusPreview?.pictures.map { $0.url.absoluteString } ==
  ["https://i0.hdslb.com/a.jpg", "https://i0.hdslb.com/b.jpg"])
precondition(full.opusPreview?.aspect == 16.0 / 9.0)
let sparse = card(["link_show_text": "A"], outerID: oid)
precondition(sparse.target == destination && sparse.opusPreview == nil)
precondition(card(["title": "A", "opus_id": Int64(oid)!]).target == destination)
for empty in [NSNull(), ""] as [Any] {
  let fallback = card(["title": "A", "jump_url": empty], url: "//www.bilibili.com/opus/" + oid)
  precondition(fallback.target == destination)
}
for invalid in [true, 0, -1, "11.2", "bad", "9223372036854775808"] as [Any] {
  precondition(card(["title": "A"], outerID: invalid).target == nil)
}
for restriction in [["block": ["title": "Restricted"]], ["is_only_fans": true]] as [Object] {
  let gated = card(restriction.merging(["title": "A", "pics": images, "content": "B"]) { a, _ in a },
                   outerID: oid)
  precondition(gated.opusPreview == nil && gated.target == nil && gated.cover == nil)
}
let removed = ArticleResource.parse([
  "type": "LINK_CARD_TYPE_ITEM_NULL", "oid": oid, "item_null": ["title": "Gone"],
])
precondition(removed.count == 1 && removed[0].target == nil && removed[0].opusPreview == nil)
let legacy = ArticleResource.parse([
  "type": "LINK_CARD_TYPE_OPUS", "opus": ["title": "C", "id": oid],
])
precondition(legacy.first?.target == destination)

let features = Set(ArticleBody.opusFeatures.split(separator: ",").map(String.init))
precondition(SharedLink.parse("https://www.bilibili.com/opus/1284970132446117891") == .opus("1284970132446117891"))
precondition(SharedLink.parse("https://t.bilibili.com/1284970132446117891") == .dynamic("1284970132446117891"))
for type in ["Opus", "Video", "Vote", "User", "Comment"] {
  precondition(features.contains("eva3Card" + type))
}
func embedded(_ kind: String, _ info: Object, oid: Any = NSNull()) -> Object {
  let value: Object = [
    "type": "LINK_CARD_TYPE_" + kind.uppercased(), "oid": oid,
    kind: ["info": info, "card_style": 1] as Object,
  ]
  return ["para_type": 6, "link_card": ["card": value]]
}
func resource(_ row: Object) -> ArticleResource {
  guard case .card(let c) = ArticleBody.opus([row]).first else { fatalError("Missing resource") }
  return c
}
let bv = "BV1PASwzXE2F"
let av: Int64 = 117824039164145, cid: Int64 = 44643060605
let video: Object = [
  "title": "PV", "bvid": bv, "avid": String(av), "cid": String(cid),
  "jump_url": "bilibili://video/\(av)?cid=\(cid)&page=0",
  "cover": "http://i1.hdslb.com/a.jpg", "video_ts": ["duration_text": "01:28", "start_time": "0"],
  "stat_infos": [["text": "4.7万观看"], ["text": "69弹幕"]],
]
let first = embedded("eva3_video", video, oid: String(av))
let second = embedded("eva3_video", ["jump_url": NSNull(), "bvid": "BV16hSczyEJf", "cid": 25])
let actual = resource(first)
precondition(actual.target == .route(.archivePart(.video(bv, nil), cid)))
precondition(actual.cover?.absoluteString == "https://i1.hdslb.com/a.jpg")
precondition(actual.videoPreview?.duration == "01:28" && actual.videoPreview?.stats.contains("69弹幕") == true)
let rows: [Object] = [["pic": ["pics": images]], first, second, ["line": [:]]]
let blocks = ArticleBody.module(["module_content": ["paragraphs": rows]])
precondition(blocks.count == 5 && blocks[2] == .card(actual) && blocks[3] == .card(resource(second)))
precondition(resource(second).target == .route(.archivePart(.video("BV16hSczyEJf", nil), 25)))
let web = embedded("eva3_video", [
  "jump_url": "//www.bilibili.com/video/\(bv)?p=2&cid=81&t=7", "cid": "1",
  "video_ts": ["duration": 91, "start_time": 44],
])
precondition(resource(web).target == .route(.positioned(.archivePart(.video(bv, 2), 81), 7)))
precondition(resource(web).videoPreview?.duration == "1:31")
let timed = embedded("eva3_video", ["aid": av, "video_ts": ["start_time": "8"]])
precondition(resource(timed).target == .route(.positioned(.archive(av, nil), 8)))
let lead: Object = ["bvid": bv, "cid": cid, "play_from_time": 21]
let player = ArticleResource.parse(["type": "video", "video": lead]).first
precondition(player?.target == .route(.positioned(.archivePart(.video(bv, nil), cid), 21)))
precondition(resource(embedded("eva3_video", ["ssid": 13])).target == .route(.season(13)))
precondition(resource(embedded("eva3_video", [:], oid: av)).target == .route(.archive(av, nil)))
precondition(resource(embedded("eva3_video", ["epid": 18, "avid": 42])).target == .route(.episode(18)))
for invalid in [true, -1, "0", "7.1", "9223372036854775808", "javascript:alert(1)"] as [Any] {
  let missing = resource(embedded("eva3_video", ["jump_url": "", "bvid": "not-a-BV"], oid: invalid))
  precondition(missing.target == nil && missing.videoPreview == nil)
}
for restricted in [["is_only_fans": true], ["block": ["title": "Restricted"]]] as [Object] {
  let locked = resource(embedded("eva3_video", restricted.merging(["cover": "//i0.hdslb.com/a.jpg"]) { a, _ in a }, oid: av))
  precondition(locked.target == nil && locked.videoPreview == nil && locked.cover == nil)
}
let deleted: Object = ["type": "LINK_CARD_TYPE_ITEM_NULL", "oid": av, "item_null": ["text": "视频"]]
let nullVideo = ArticleResource.parse(deleted).first!
precondition(nullVideo.target == nil && nullVideo.videoPreview == nil)
let old = ArticleBody.legacyOps([["insert": ["video-card": ["id": av, "alt": "Video"] as Object]]])
guard case .card(let oldVideo) = old.first else { fatalError("Missing Quill video") }
precondition(oldVideo.target == .route(.archive(av, nil)) && oldVideo.videoPreview != nil)
let vote = resource(embedded("eva3_vote", ["vote_id": NSNull(), "title": NSNull()], oid: "42"))
precondition(vote.target == .vote(42))
let user = resource(embedded("eva3_user", ["name": NSNull(), "user": ["name": "up", "mid": "21"]]))
precondition(user.title == "up" && user.target == .route(.creator(21)))
let removedUser = resource(embedded("eva3_user", ["is_remove_account": true, "mid": 21], oid: "21"))
precondition(removedUser.target == nil)
let comment = resource(embedded("eva3_comment", [
  "id": "987", "user": ["name": "UP"], "source": ["oid": "345", "reply_biz_type": "1"],
  "content": ["nodes": [["word": ["words": "quoted reply"]]]],
]))
precondition(comment.title == "quoted reply" && comment.target == .route(.replies(345, 1, 987, nil)))
let repost = ArticleBody.module(["module_reprint_source": ["source_oid": oid, "source_opus": ["title": "A"]] as Object])
guard case .card(let source) = repost.first, source.target == destination else { fatalError("Missing original") }
let topic = ArticleBody.module(["module_topic": ["id": "7", "name": "Topic"]])
guard case .card(let topicCard) = topic.first, topicCard.target == .route(.topic(7)) else { fatalError("Missing topic") }
let ext = ArticleBody.module(["module_extend": ["items": [["text": "UP", "jump_url": "//space.bilibili.com/8"]]]])
guard case .card(let extra) = ext.first, extra.target == .route(.creator(8)) else { fatalError("Missing attachment") }
let hint = ArticleBody.module(["module_paywall": ["hint_text": "Limited"]])
guard case .card(let paywall) = hint.first, paywall.target == nil, paywall.title == "Limited" else {
  fatalError("Missing paywall hint")
}
let footer = ArticleBody.attribution(["text": "", "right_text": "cv54523646", "left_text": ""])
precondition(footer?.number == "cv54523646" && footer?.notice == "")
precondition(ArticleBody.attribution(["left_text": " ", "text": "Copyright"])?.notice == "Copyright")
precondition(ArticleBody.attribution(["left_text": NSNull(), "right_text": " "]) == nil)
let inline = RichNode.parse(["text": "clip", "type": "RICH_TEXT_NODE_TYPE_AV", "rid": String(av)])
precondition(inline?.target == .route(.archive(av, nil)))
precondition(RichNode.parse(["text": "clip", "type": "RICH_TEXT_NODE_TYPE_AV", "rid": true])?.target == nil)
print("Article card checks passed")
SWIFT
swiftc Discover/ArticleBody.swift Discover/SharedLink.swift Social/RichNodes.swift \
  Library/GalleryPicture.swift "$tmp/URL.swift" "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
