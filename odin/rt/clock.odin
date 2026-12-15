package rt

import rtc "core"

// Drift-free musical clock.
//
// Preparation (`tempo_map_init`) validates, sorts in caller scratch and writes
// segments into caller storage. Queries are read-only, allocation free and
// O(log segments). Segment bases are accumulated once in unscaled seconds at
// speed 1; a conversion subtracts integer ticks first and never sums rounded
// frames.
//
// Precision (f64): tick/second/sample values are exact only below 2^53. The
// transport rejects timelines whose last boundary needs more; conversions
// beyond that still return finite, monotone results but cannot distinguish
// neighbouring frames.

Clock_Error :: enum u8 {
    None,
    Invalid_Sample_Rate,
    Invalid_Ppqn,
    Invalid_Bpm, // non-positive, non-finite, or no tempo entries
    Invalid_Speed_Ratio, // trainer configuration
    Invalid_Slope, // 60 / (bpm * ppqn) is zero, subnormal-unusable or non-finite, or the timeline overflows f64
    Invalid_Segment_Base, // bases not strictly increasing or not finite
    Short_Storage, // segment storage or sort scratch too small
    Size_Overflow,
}

Tempo_Change :: struct {
    tick: u64,
    bpm:  f64,
}

Tempo_Segment :: struct {
    start_tick:       u64,
    bpm:              f64,
    base_seconds:     f64, // seconds at speed 1 where the segment starts
    seconds_per_tick: f64,
}

// Immutable once published. Keep `segments` alive and unmodified while any
// transport or reader uses the map.
Tempo_Map :: struct {
    sample_rate: f64,
    ppqn:        u32,
    segments:    []Tempo_Segment,
}

// Segments needed for `change_count` inputs: one extra for the implicit tick 0.
tempo_map_required_segments :: proc(change_count: int) -> (segments: int, err: Clock_Error) {
    if change_count < 0 || change_count > max(int) / 4 {
        return 0, .Size_Overflow
    }
    return change_count + 1, .None
}

// Sort scratch needed: two buffers of `change_count` changes.
tempo_map_required_scratch :: proc(change_count: int) -> (changes: int, err: Clock_Error) {
    if change_count < 0 || change_count > max(int) / 4 {
        return 0, .Size_Overflow
    }
    return 2 * change_count, .None
}

// Build a map. All inputs are validated, including superseded entries. The
// stable sort keeps the last input at a tick. If the earliest winning tick is
// positive its BPM extends back to tick 0. On error `m` is unchanged.
// `storage` must not alias a map in use; `scratch` is dead after the call.
tempo_map_init :: proc(
    m: ^Tempo_Map,
    storage: []Tempo_Segment,
    scratch: []Tempo_Change,
    sample_rate: f64,
    ppqn: u32,
    changes: []Tempo_Change,
) -> Clock_Error {
    if !is_finite(sample_rate) || !(sample_rate > 0) {
        return .Invalid_Sample_Rate
    }
    if ppqn == 0 {
        return .Invalid_Ppqn
    }
    n := len(changes)
    if n == 0 {
        return .Invalid_Bpm
    }
    for c in changes {
        if !is_finite(c.bpm) || !(c.bpm > 0) {
            return .Invalid_Bpm
        }
    }
    need_segments, e1 := tempo_map_required_segments(n)
    if e1 != .None {
        return e1
    }
    need_scratch, e2 := tempo_map_required_scratch(n)
    if e2 != .None {
        return e2
    }
    if len(storage) < need_segments || len(scratch) < need_scratch {
        return .Short_Storage
    }

    work := scratch[:n]
    tmp := scratch[n:need_scratch]
    copy(work, changes)
    stable_sort(work, tmp)

    // Deduplicate: the last input at a tick wins.
    count := 0
    for i in 0 ..< n {
        if count > 0 && work[count - 1].tick == work[i].tick {
            work[count - 1].bpm = work[i].bpm
        } else {
            work[count] = work[i]
            count += 1
        }
    }

    ppqn_f := f64(ppqn)
    seg_count := 0
    if work[0].tick > 0 {
        storage[0] = Tempo_Segment{start_tick = 0, bpm = work[0].bpm}
        seg_count = 1
    }
    for i in 0 ..< count {
        storage[seg_count] = Tempo_Segment{start_tick = work[i].tick, bpm = work[i].bpm}
        seg_count += 1
    }

    for i in 0 ..< seg_count {
        slope := 60.0 / (storage[i].bpm * ppqn_f)
        if !is_finite(slope) || !(slope > 0) {
            return .Invalid_Slope
        }
        storage[i].seconds_per_tick = slope
        if i == 0 {
            storage[i].base_seconds = 0
        } else {
            prev := storage[i - 1]
            base := prev.base_seconds + f64(storage[i].start_tick - prev.start_tick) * prev.seconds_per_tick
            if !is_finite(base) || !(base > prev.base_seconds) {
                return .Invalid_Segment_Base
            }
            storage[i].base_seconds = base
        }
    }
    // The whole u64 tick range must convert to finite seconds.
    last := storage[seg_count - 1]
    horizon := last.base_seconds + f64(rtc.U64_MAX - last.start_tick) * last.seconds_per_tick
    if !is_finite(horizon) {
        return .Invalid_Slope
    }

    m^ = Tempo_Map {
        sample_rate = sample_rate,
        ppqn        = ppqn,
        segments    = storage[:seg_count],
    }
    return .None
}

// Convenience: constant tempo from tick 0. Needs storage >= 2 and scratch >= 2.
tempo_map_init_constant :: proc(
    m: ^Tempo_Map,
    storage: []Tempo_Segment,
    scratch: []Tempo_Change,
    sample_rate: f64,
    ppqn: u32,
    bpm: f64,
) -> Clock_Error {
    one := [1]Tempo_Change{{tick = 0, bpm = bpm}}
    return tempo_map_init(m, storage, scratch, sample_rate, ppqn, one[:])
}

tempo_sample_rate :: proc(m: ^Tempo_Map) -> f64 {
    return m.sample_rate
}

tempo_ppqn :: proc(m: ^Tempo_Map) -> u32 {
    return m.ppqn
}

// Index of the last segment whose start tick is <= tick. O(log n).
tempo_segment_for_tick :: proc(m: ^Tempo_Map, tick: u64) -> int {
    lo, hi := 0, len(m.segments)
    for lo < hi {
        mid := lo + (hi - lo) / 2
        if m.segments[mid].start_tick <= tick {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    return max(lo - 1, 0)
}

// Same search in the fractional tick domain.
tempo_segment_for_tick_f :: proc(m: ^Tempo_Map, tick: f64) -> int {
    lo, hi := 0, len(m.segments)
    for lo < hi {
        mid := lo + (hi - lo) / 2
        if f64(m.segments[mid].start_tick) <= tick {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    return max(lo - 1, 0)
}

// Same search over segment base seconds.
tempo_segment_for_seconds :: proc(m: ^Tempo_Map, seconds: f64) -> int {
    lo, hi := 0, len(m.segments)
    for lo < hi {
        mid := lo + (hi - lo) / 2
        if m.segments[mid].base_seconds <= seconds {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    return max(lo - 1, 0)
}

tempo_bpm_at_tick :: proc(m: ^Tempo_Map, tick: u64) -> f64 {
    return m.segments[tempo_segment_for_tick(m, tick)].bpm
}

// Seconds at speed 1.
tempo_tick_to_seconds :: proc(m: ^Tempo_Map, tick: u64) -> f64 {
    seg := m.segments[tempo_segment_for_tick(m, tick)]
    return seg.base_seconds + f64(tick - seg.start_tick) * seg.seconds_per_tick
}

// Fractional ticks; non-finite or non-positive input gives 0.
tempo_tick_f_to_seconds :: proc(m: ^Tempo_Map, tick: f64) -> f64 {
    if !is_finite(tick) || !(tick > 0) {
        return 0
    }
    seg := m.segments[tempo_segment_for_tick_f(m, tick)]
    return seg.base_seconds + (tick - f64(seg.start_tick)) * seg.seconds_per_tick
}

// Inverse of the above (speed 1 seconds -> fractional tick).
tempo_seconds_to_tick :: proc(m: ^Tempo_Map, seconds: f64) -> f64 {
    if !(seconds > 0) { // NaN and non-positive
        return 0
    }
    if !is_finite(seconds) {
        return seconds // +Inf: an overflowed conversion saturates, it never becomes tick 0
    }
    seg := m.segments[tempo_segment_for_seconds(m, seconds)]
    return f64(seg.start_tick) + (seconds - seg.base_seconds) / seg.seconds_per_tick
}

// An invalid conversion speed means 1.
sanitize_speed :: proc(speed: f64) -> f64 {
    if is_finite(speed) && speed > 0 {
        return speed
    }
    return 1
}

// seconds * rate / speed
tempo_tick_to_sample_f64 :: proc(m: ^Tempo_Map, tick: u64, speed: f64) -> f64 {
    return tempo_tick_to_seconds(m, tick) * m.sample_rate / sanitize_speed(speed)
}

tempo_tick_to_sample :: proc(m: ^Tempo_Map, tick: u64, speed: f64) -> u64 {
    return round_half_up_u64(tempo_tick_to_sample_f64(m, tick, speed))
}

// Non-positive or non-finite samples give 0.
tempo_sample_to_tick_f64 :: proc(m: ^Tempo_Map, sample: f64, speed: f64) -> f64 {
    if !is_finite(sample) || !(sample > 0) {
        return 0
    }
    seconds := sample * sanitize_speed(speed) / m.sample_rate
    return tempo_seconds_to_tick(m, seconds)
}

tempo_sample_to_tick :: proc(m: ^Tempo_Map, sample: u64, speed: f64) -> u64 {
    return round_half_up_u64(tempo_sample_to_tick_f64(m, f64(sample), speed))
}

// ---------------------------------------------------------------- trainer

// Loop-pass speed progression toward a target, clamped on arrival.
Speed_Trainer :: struct {
    start_ratio:     f64,
    target_ratio:    f64,
    step_ratio:      f64, // >= 0
    passes_per_step: u32, // >= 1
}

speed_trainer_is_valid :: proc(t: Speed_Trainer) -> bool {
    if !is_finite(t.start_ratio) || !(t.start_ratio > 0) {
        return false
    }
    if !is_finite(t.target_ratio) || !(t.target_ratio > 0) {
        return false
    }
    if !is_finite(t.step_ratio) || !(t.step_ratio >= 0) {
        return false
    }
    return t.passes_per_step > 0
}

speed_trainer_init :: proc(start, target, step: f64, passes_per_step: u32) -> (t: Speed_Trainer, err: Clock_Error) {
    t = Speed_Trainer{start, target, step, passes_per_step}
    if !speed_trainer_is_valid(t) {
        return {}, .Invalid_Speed_Ratio
    }
    return t, .None
}

// Computed from the pass index each time, never accumulated.
speed_trainer_ratio_for_pass :: proc(t: Speed_Trainer, pass: u32) -> f64 {
    steps := rtc.trainer_steps(pass, t.passes_per_step)
    delta := f64(steps) * t.step_ratio
    if t.start_ratio <= t.target_ratio {
        return min(t.start_ratio + delta, t.target_ratio)
    }
    return max(t.start_ratio - delta, t.target_ratio)
}
