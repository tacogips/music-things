package main

import "core:fmt"
import rt "../../odin/rt"

// Emit the same journal as the Rust reference driver. The original callback
// did not report offsets, so check the new offset against rendered frames.
Journal :: struct {
    frames: int,
    count: int,
    entries: [9][2]int,
}

event :: proc(user: rawptr, offset: int, payload: ^int) {
    j := (^Journal)(user)
    assert(offset == j.frames)
    j.entries[j.count] = {-1, payload^}
    j.count += 1
}

render :: proc(user: rawptr, offset, frames: int) {
    j := (^Journal)(user)
    assert(offset == j.frames && frames > 0)
    j.entries[j.count] = {offset, frames}
    j.count += 1
    j.frames += frames
}

main :: proc() {
    for start in ([3]u64{0, max(u64)-2, max(u64)}) {
        for frames in ([5]int{0, 1, 2, 3, 128}) {
            for code in 0..<4096 {
                input, storage, scratch: [4]rt.Timed_Event(int)
                for &e, i in input {
                    v := u64((code >> uint(3*(3-i))) & 7)
                    e = {start + min(max(u64)-start, v/2), u32(v%2), i}
                }
                s: rt.Sample_Scheduler(int)
                err := rt.scheduler_init(&s, storage[:], scratch[:], input[:])
                assert(err == .None)
                rt.scheduler_seek(&s, start)
                j: Journal
                sink := rt.Event_Sink(int){&j, event, render}
                status := rt.scheduler_process_block(&s, frames, &sink)
                assert(status == .Ok && j.frames == frames)
                fmt.printf("%d %d ", rt.scheduler_playhead(&s), rt.scheduler_remaining_events(&s))
                for entry, i in j.entries[:j.count] {
                    if i > 0 { fmt.print(";") }
                    if entry[0] < 0 {
                        fmt.printf("e%d", entry[1])
                    } else {
                        fmt.printf("r%d,%d", entry[0], entry[1])
                    }
                }
                fmt.println()
            }
        }
    }
}
