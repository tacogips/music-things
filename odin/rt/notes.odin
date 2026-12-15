package rt

import "base:intrinsics"
import rtc "core"

// 16 channels x 128 keys in 256 bytes (two u64 words per channel).
// Value type: copy it freely; no allocation. Invalid keys never touch the bits.

Active_Notes :: struct {
    words: [16][2]u64,
}

Note_Kind :: enum u8 {
    Other, // control change, program change, meta, anything else
    On,
    Off,
}

// Pure classification of a payload.
Note_Action :: struct {
    kind:    Note_Kind,
    channel: u8,
    note:    u8,
}

NOTE_KEY_COUNT :: 2048

notes_on :: proc(n: ^Active_Notes, channel: u8, note: u8) {
    if rtc.note_key_valid(channel, note) {
        n.words[channel][rtc.note_word(note)] |= rtc.note_bit(note)
    }
}

notes_off :: proc(n: ^Active_Notes, channel: u8, note: u8) {
    if rtc.note_key_valid(channel, note) {
        w := &n.words[channel][rtc.note_word(note)]
        w^ = rtc.mask_release(w^, rtc.note_bit(note))
    }
}

// Invalid keys are never active.
notes_is_active :: proc(n: ^Active_Notes, channel: u8, note: u8) -> bool {
    if !rtc.note_key_valid(channel, note) {
        return false
    }
    return n.words[channel][rtc.note_word(note)] & rtc.note_bit(note) != 0
}

notes_apply :: proc(n: ^Active_Notes, action: Note_Action) {
    switch action.kind {
    case .On:
        notes_on(n, action.channel, action.note)
    case .Off:
        notes_off(n, action.channel, action.note)
    case .Other:
    }
}

notes_count :: proc(n: ^Active_Notes) -> int {
    total := 0
    for ch in 0 ..< 16 {
        total += int(intrinsics.count_ones(n.words[ch][0]))
        total += int(intrinsics.count_ones(n.words[ch][1]))
    }
    return total
}

notes_clear :: proc(n: ^Active_Notes) {
    n^ = {}
}

// Ascending (channel, pitch) enumeration. Start with `from = 0`; returns the
// next active key at or after `from` and the cursor to continue with.
// At most 32 word probes per call.
notes_next :: proc(n: ^Active_Notes, from: int) -> (channel: u8, note: u8, next: int, ok: bool) {
    k := max(from, 0)
    for k < NOTE_KEY_COUNT {
        ch := k >> 7
        word := (k >> 6) & 1
        bit := uint(k & 63)
        remaining := n.words[ch][word] >> bit
        if remaining == 0 {
            k = (k | 63) + 1
            continue
        }
        k += int(intrinsics.count_trailing_zeros(remaining))
        return u8(k >> 7), u8(k & 127), k + 1, true
    }
    return 0, 0, NOTE_KEY_COUNT, false
}

// a \ b (notes in `a` that are not in `b`), enumerated by notes_next.
notes_difference :: proc(a: ^Active_Notes, b: ^Active_Notes) -> Active_Notes {
    out: Active_Notes
    for ch in 0 ..< 16 {
        for w in 0 ..< 2 {
            out.words[ch][w] = rtc.mask_release(a.words[ch][w], b.words[ch][w])
        }
    }
    return out
}

// a := a ∩ b
notes_intersect :: proc(a: ^Active_Notes, b: ^Active_Notes) {
    for ch in 0 ..< 16 {
        for w in 0 ..< 2 {
            a.words[ch][w] = rtc.mask_keep(a.words[ch][w], b.words[ch][w])
        }
    }
}
