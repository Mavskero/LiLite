#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation

// A video has already forced the outer screen sideways. Opening the Duo does
// not guarantee a fresh orientation event or an unlocked orientation sample.
var outer = RotationAlignment(innerPhone: false)
outer.observe(device: 0, facing: 0)
var inner = RotationAlignment(innerPhone: true)
for facing in [1, 3] {
  for device in 0..<4 {
    let next = inner.action(device: device, facing: facing, landscapeOnly: true)
    precondition(next == (device.isMultiple(of: 2) ? .followDevice : .hold))
  }
}
// A forced landscape while the device is on the blocked axis is not usable.
inner.observe(device: 1, facing: 1)
precondition(inner.offset == nil)
precondition(inner.action(device: 0, facing: 1, landscapeOnly: false) == .hold)
precondition(inner.action(device: 1, facing: 1, landscapeOnly: false) == .followDevice)

// Either side can be the first to settle. Verify both mappings, both limits,
// the intermediate forbidden directions and repeated turns in both directions.
for delta in [1, 3] {
  inner.observe(device: 0, facing: delta)
  precondition(inner.offset == delta && outer.offset == 0)
  for landscape in [true, false] {
    for facing in 0..<4 {
      for device in 0..<4 {
        let target = (device + delta) % 4
        let allowed = (landscape ? [1, 3] : [0, 2]).contains(target)
        let action = inner.action(device: device, facing: facing, landscapeOnly: landscape)
        precondition(action == (allowed && target != facing ? .turn(to: target) : .hold))
      }
    }
  }
}
precondition(outer.action(device: 3, facing: 1, landscapeOnly: true) == .turn(to: 3))
precondition(outer.action(device: 2, facing: 1, landscapeOnly: true) == .hold)
let pad = RotationAlignment(innerPhone: false)
precondition(pad.action(device: 0, facing: 1, landscapeOnly: true) == .hold)
print("Fullscreen rotation checks passed")
SWIFT
swiftc Sources/PiliNative/Playback/FullscreenPolicy.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
