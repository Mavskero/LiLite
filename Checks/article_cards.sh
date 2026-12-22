#!/bin/bash
# Offline parser checks. Compile the same URL helper and card types used by the reader.
set -euo pipefail
cd "$(dirname "$0")/../Sources/PiliNative"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
  echo 'import Foundation'
  sed -n '/^func httpsURL(_ raw: String)/,/^}/p' Library/Video.swift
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
print("Article card checks passed")
SWIFT
swiftc Discover/ArticleBody.swift Discover/SharedLink.swift Social/RichNodes.swift \
  Library/GalleryPicture.swift "$tmp/URL.swift" "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
