package rt

import "core:math"
import "core:testing"

// ---------------------------------------------------------------- independent arithmetic
//
// Exact rational reference for tick -> frame conversion. It reads only the raw,
// hand-resolved tempo segments (never the production map, sort or conversion
// helpers) and uses u128 numerator/denominator pairs. Rounding is integer
// quotient/remainder half-up.

Ref_Seg :: struct {
    start: u64,
    bn:    u64, // bpm numerator
    bd:    u64, // bpm denominator
}

gcd128 :: proc(a, b: u128) -> u128 {
    x, y := a, b
    for y != 0 {
        x, y = y, x % y
    }
    return x
}

frac_add :: proc(an, ad, bn, bd: u128) -> (u128, u128) {
    n := an * bd + bn * ad
    d := ad * bd
    g := gcd128(n, d)
    if g > 1 {
        n /= g
        d /= g
    }
    return n, d
}

// frames = sum over segments of dt * 60 * rate * speed_den * bd / (bn * ppqn * speed_num)
ref_frames :: proc(ticks: u64, segs: []Ref_Seg, rate: u64, ppqn: u64, snum: u64, sden: u64) -> (u128, u128) {
    n, d := u128(0), u128(1)
    for i in 0 ..< len(segs) {
        lo := segs[i].start
        hi := u64(max(u64))
        if i + 1 < len(segs) {
            hi = segs[i + 1].start
        }
        if ticks <= lo {
            break
        }
        dt := u128(min(ticks, hi) - lo)
        tn := dt * 60 * u128(rate) * u128(sden) * u128(segs[i].bd)
        td := u128(segs[i].bn) * u128(ppqn) * u128(snum)
        n, d = frac_add(n, d, tn, td)
    }
    return n, d
}

round_half_up_exact :: proc(n, d: u128) -> u128 {
    return (2 * n + d) / (2 * d)
}

// Distance of n/d from the nearest half-integer tie, in units of 1/d, as f64.
near_tie :: proc(n, d: u128) -> bool {
    // n/d is within 1e-6 of k + 1/2  <=>  |2n - (2k+1)d| < 2e-6 d
    twice := 2 * n
    r := twice % (2 * d) // position inside [0, 2d); a tie sits at d
    dist := r - d if r >= d else d - r
    return f64(dist) < 2e-6 * f64(d)
}

make_map :: proc(
    segs: []Tempo_Segment,
    scratch: []Tempo_Change,
    rate: f64,
    ppqn: u32,
    changes: []Tempo_Change,
) -> (
    m: Tempo_Map,
    err: Clock_Error,
) {
    err = tempo_map_init(&m, segs, scratch, rate, ppqn, changes)
    return
}

// ---------------------------------------------------------------- validation

@(test)
clock_validation_errors :: proc(t: ^testing.T) {
    segs: [8]Tempo_Segment
    scr: [16]Tempo_Change
    m: Tempo_Map
    nan := math.nan_f64()
    inf := math.inf_f64(1)

    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], 0, 480, 120), Clock_Error.Invalid_Sample_Rate)
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], -48000, 480, 120), Clock_Error.Invalid_Sample_Rate)
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], nan, 480, 120), Clock_Error.Invalid_Sample_Rate)
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], inf, 480, 120), Clock_Error.Invalid_Sample_Rate)
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], 48000, 0, 120), Clock_Error.Invalid_Ppqn)
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], 48000, 480, -10), Clock_Error.Invalid_Bpm)
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], 48000, 480, 0), Clock_Error.Invalid_Bpm)
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], 48000, 480, nan), Clock_Error.Invalid_Bpm)
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], 48000, 480, inf), Clock_Error.Invalid_Bpm)
    testing.expect_value(t, tempo_map_init(&m, segs[:], scr[:], 48000, 480, []Tempo_Change{}), Clock_Error.Invalid_Bpm)
    // Rate error wins over PPQN, PPQN over BPM; superseded entries are validated too.
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], 0, 0, 0), Clock_Error.Invalid_Sample_Rate)
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], 48000, 0, 0), Clock_Error.Invalid_Ppqn)
    superseded := [?]Tempo_Change{{0, nan}, {0, 120}}
    testing.expect_value(t, tempo_map_init(&m, segs[:], scr[:], 48000, 480, superseded[:]), Clock_Error.Invalid_Bpm)
    // Unusable derived slope: bpm * ppqn overflows, so 60 / inf == 0.
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], 48000, 480, 1e308), Clock_Error.Invalid_Slope)
    // Timeline horizon (u64 max ticks) overflows f64 seconds.
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], 48000, 1, 1e-300), Clock_Error.Invalid_Slope)

    // Non-increasing segment bases: a tiny slope cannot move a large base.
    flat := [?]Tempo_Change{{0, 1}, {1_000_000, 1.7e308}, {1_000_001, 1}}
    testing.expect_value(t, tempo_map_init(&m, segs[:], scr[:], 48000, 1, flat[:]), Clock_Error.Invalid_Segment_Base)

    // Storage and scratch.
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:1], scr[:], 48000, 480, 120), Clock_Error.Short_Storage)
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:1], 48000, 480, 120), Clock_Error.Short_Storage)
    // A failed build leaves the previous map untouched.
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], 48000, 480, 120), Clock_Error.None)
    before := m
    _ = tempo_map_init_constant(&m, segs[:], scr[:], 48000, 480, -1)
    testing.expect_value(t, m.sample_rate, before.sample_rate)
    testing.expect_value(t, m.ppqn, before.ppqn)
    testing.expect_value(t, len(m.segments), len(before.segments))
}

@(test)
trainer_validation :: proc(t: ^testing.T) {
    nan := math.nan_f64()
    inf := math.inf_f64(1)
    _, e := speed_trainer_init(0, 1, 0.05, 1)
    testing.expect_value(t, e, Clock_Error.Invalid_Speed_Ratio)
    _, e = speed_trainer_init(0.5, 0, 0.05, 1)
    testing.expect_value(t, e, Clock_Error.Invalid_Speed_Ratio)
    _, e = speed_trainer_init(0.5, 1, -0.05, 1)
    testing.expect_value(t, e, Clock_Error.Invalid_Speed_Ratio)
    _, e = speed_trainer_init(0.5, 1, 0.05, 0)
    testing.expect_value(t, e, Clock_Error.Invalid_Speed_Ratio)
    _, e = speed_trainer_init(nan, 1, 0.05, 1)
    testing.expect_value(t, e, Clock_Error.Invalid_Speed_Ratio)
    _, e = speed_trainer_init(0.5, inf, 0.05, 1)
    testing.expect_value(t, e, Clock_Error.Invalid_Speed_Ratio)
    _, e = speed_trainer_init(0.5, 1, nan, 1)
    testing.expect_value(t, e, Clock_Error.Invalid_Speed_Ratio)
    tr, ok := speed_trainer_init(0.5, 1, 0, 3)
    testing.expect_value(t, ok, Clock_Error.None)
    testing.expect_value(t, tr.passes_per_step, u32(3))
}

// ---------------------------------------------------------------- tempo map

@(test)
clock_dedup_implicit_zero_and_joins :: proc(t: ^testing.T) {
    segs: [8]Tempo_Segment
    scr: [16]Tempo_Change
    // Unsorted, with a duplicate tick 0: the last input wins.
    changes := [?]Tempo_Change{{960, 60}, {0, 100}, {0, 120}, {1920, 240}}
    m, err := make_map(segs[:], scr[:], 48000, 480, changes[:])
    testing.expect_value(t, err, Clock_Error.None)
    testing.expect_value(t, m.sample_rate, 48000.0)
    testing.expect_value(t, m.ppqn, u32(480))
    testing.expect_value(t, len(m.segments), 3)
    testing.expect_value(t, tempo_bpm_at_tick(&m, 0), 120.0)
    testing.expect_value(t, tempo_bpm_at_tick(&m, 959), 120.0)
    testing.expect_value(t, tempo_bpm_at_tick(&m, 960), 60.0)
    testing.expect_value(t, tempo_bpm_at_tick(&m, 1919), 60.0)
    testing.expect_value(t, tempo_bpm_at_tick(&m, 1920), 240.0)
    testing.expect_value(t, tempo_bpm_at_tick(&m, max(u64)), 240.0)

    testing.expect(t, math.abs(tempo_tick_to_seconds(&m, 960) - 1.0) < 1e-12, "960 -> 1 s")
    testing.expect(t, math.abs(tempo_tick_to_seconds(&m, 1920) - 3.0) < 1e-12, "1920 -> 3 s")
    testing.expect(t, math.abs(tempo_tick_to_seconds(&m, 2880) - 3.5) < 1e-12, "2880 -> 3.5 s")
    // Exact join: the value at a boundary is the same from either segment formula.
    testing.expect(t, math.abs(tempo_tick_to_seconds(&m, 959) + 1.0 / 960.0 - 1.0) < 1e-12, "join at 960")

    // The earliest change after tick 0 extends back to zero.
    late := [?]Tempo_Change{{480, 90}}
    m2, err2 := make_map(segs[:], scr[:], 48000, 480, late[:])
    testing.expect_value(t, err2, Clock_Error.None)
    testing.expect_value(t, tempo_bpm_at_tick(&m2, 0), 90.0)
    testing.expect_value(t, len(m2.segments), 2)
    // Duplicate bpm at distinct ticks still yields strictly increasing bases.
    same := [?]Tempo_Change{{0, 120}, {480, 120}, {960, 120}}
    m3, err3 := make_map(segs[:], scr[:], 48000, 480, same[:])
    testing.expect_value(t, err3, Clock_Error.None)
    testing.expect_value(t, len(m3.segments), 3)
}

@(test)
clock_one_hour_has_no_drift :: proc(t: ^testing.T) {
    segs: [8]Tempo_Segment
    scr: [16]Tempo_Change
    m: Tempo_Map
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], 48000, 480, 120), Clock_Error.None)
    ticks := u64(7200 * 480)
    testing.expect_value(t, ticks, u64(3_456_000))
    testing.expect_value(t, tempo_tick_to_sample(&m, ticks, 1), u64(172_800_000))
    testing.expect_value(t, tempo_tick_to_sample(&m, ticks, 0.5), u64(345_600_000))
    testing.expect_value(t, tempo_sample_to_tick(&m, 172_800_000, 1), ticks)
    testing.expect_value(t, tempo_sample_to_tick(&m, 345_600_000, 0.5), ticks)
    testing.expect(t, math.abs(tempo_tick_to_seconds(&m, ticks) - 3600.0) < 1e-9, "3600 s")
    // Independent check.
    ref := [?]Ref_Seg{{0, 120, 1}}
    n, d := ref_frames(ticks, ref[:], 48000, 480, 1, 1)
    testing.expect_value(t, round_half_up_exact(n, d), u128(172_800_000))
    n, d = ref_frames(ticks, ref[:], 48000, 480, 1, 2)
    testing.expect_value(t, round_half_up_exact(n, d), u128(345_600_000))
}

@(test)
clock_roundtrip_sweep :: proc(t: ^testing.T) {
    segs: [8]Tempo_Segment
    scr: [16]Tempo_Change
    changes := [?]Tempo_Change{{960, 60}, {0, 100}, {0, 120}, {1920, 240}}
    m, _ := make_map(segs[:], scr[:], 48000, 480, changes[:])
    speeds := [?]f64{0.5, 0.75, 1.0, 1.5}
    for speed in speeds {
        for tick := u64(0); tick <= 3840; tick += 120 {
            sample := tempo_tick_to_sample_f64(&m, tick, speed)
            back := tempo_sample_to_tick_f64(&m, sample, speed)
            testing.expect(t, math.abs(back - f64(tick)) < 1e-9, "fractional roundtrip")
        }
    }
}

@(test)
clock_matches_exact_rational_arithmetic :: proc(t: ^testing.T) {
    segs: [8]Tempo_Segment
    scr: [16]Tempo_Change
    Case :: struct {
        rate:    u64,
        ppqn:    u64,
        changes: []Tempo_Change,
        refs:    []Ref_Seg,
    }
    c1 := [?]Tempo_Change{{0, 120}}
    r1 := [?]Ref_Seg{{0, 120, 1}}
    c2 := [?]Tempo_Change{{0, 133.5}} // fractional BPM = 267/2
    r2 := [?]Ref_Seg{{0, 267, 2}}
    c3 := [?]Tempo_Change{{0, 128}}
    r3 := [?]Ref_Seg{{0, 128, 1}}
    c4 := [?]Tempo_Change{{960, 60}, {0, 100}, {0, 120}, {1920, 240}}
    r4 := [?]Ref_Seg{{0, 120, 1}, {960, 60, 1}, {1920, 240, 1}}
    c5 := [?]Tempo_Change{{500, 97.5}, {2000, 143.25}} // 195/2 then 573/4
    r5 := [?]Ref_Seg{{0, 195, 2}, {2000, 573, 4}}
    cases := [?]Case {
        {48000, 480, c1[:], r1[:]},
        {44100, 96, c2[:], r2[:]},
        {48000, 480, c3[:], r3[:]},
        {48000, 480, c4[:], r4[:]},
        {44100, 960, c5[:], r5[:]},
    }
    // speed = num/den, all exactly representable in f64.
    speeds := [?][2]u64{{1, 1}, {1, 2}, {3, 4}, {3, 2}, {1, 4}}
    for cs in cases {
        m, err := make_map(segs[:], scr[:], f64(cs.rate), u32(cs.ppqn), cs.changes)
        testing.expect_value(t, err, Clock_Error.None)
        for sp in speeds {
            speed := f64(sp[0]) / f64(sp[1])
            for tick := u64(0); tick <= 6000; tick += 7 {
                n, d := ref_frames(tick, cs.refs, cs.rate, cs.ppqn, sp[0], sp[1])
                got := tempo_tick_to_sample(&m, tick, speed)
                if !near_tie(n, d) {
                    testing.expect_value(t, u128(got), round_half_up_exact(n, d))
                }
                // Fractional error reported separately: |f64 - exact| tiny.
                exact_f := f64(n) / f64(d)
                testing.expect(t, math.abs(tempo_tick_to_sample_f64(&m, tick, speed) - exact_f) <= 1e-6 + exact_f * 1e-12, "fractional frames")
            }
        }
    }
}

// Independent inverse: with F(t) the exact frames at tick t, the rounded tick of
// sample s is #{ j >= 0 : F(j + 1/2) <= s } (half-up; F is strictly increasing).
// F is evaluated at half ticks by doubling ticks, segment starts and PPQN. The
// search is linear and uses only u128 integers; samples within 1e-9 (relative) of
// a half-tick boundary accept either neighbour, because production divides in f64.
ref_tick_bounds :: proc(sample: u64, refs: []Ref_Seg, rate, ppqn, snum, sden: u64) -> (lo, hi: u64) {
    E :: u128(1_000_000_000)
    doubled: [8]Ref_Seg
    for r, i in refs {
        doubled[i] = Ref_Seg{r.start * 2, r.bn, r.bd}
    }
    s := u128(sample)
    for j := u64(0); ; j += 1 {
        n, d := ref_frames(2 * j + 1, doubled[:len(refs)], rate, 2 * ppqn, snum, sden)
        below := n * E <= s * d * (E - 1) // F <= s * (1 - 1e-9): certainly counted
        within := n * E <= s * d * (E + 1) // F <= s * (1 + 1e-9): possibly counted
        if below {
            lo += 1
        }
        if !within {
            return
        }
        hi += 1
    }
}

@(test)
clock_sample_to_tick_matches_linear_inverse_search :: proc(t: ^testing.T) {
    segs: [8]Tempo_Segment
    scr: [16]Tempo_Change
    Case :: struct {
        rate:    u64,
        ppqn:    u64,
        changes: []Tempo_Change,
        refs:    []Ref_Seg,
    }
    c1 := [?]Tempo_Change{{0, 120}}
    r1 := [?]Ref_Seg{{0, 120, 1}}
    c2 := [?]Tempo_Change{{0, 133.5}}
    r2 := [?]Ref_Seg{{0, 267, 2}}
    c3 := [?]Tempo_Change{{960, 60}, {0, 100}, {0, 120}, {1920, 240}}
    r3 := [?]Ref_Seg{{0, 120, 1}, {960, 60, 1}, {1920, 240, 1}}
    c4 := [?]Tempo_Change{{500, 97.5}, {1000, 143.25}}
    r4 := [?]Ref_Seg{{0, 195, 2}, {1000, 573, 4}}
    cases := [?]Case {
        {48000, 480, c1[:], r1[:]},
        {44100, 96, c2[:], r2[:]},
        {48000, 480, c3[:], r3[:]},
        {44100, 960, c4[:], r4[:]},
    }
    speeds := [?][2]u64{{1, 1}, {1, 2}, {3, 4}, {3, 2}}
    checked := 0
    for cs in cases {
        m, err := make_map(segs[:], scr[:], f64(cs.rate), u32(cs.ppqn), cs.changes)
        testing.expect_value(t, err, Clock_Error.None)
        for sp in speeds {
            speed := f64(sp[0]) / f64(sp[1])
            for tick := u64(0); tick <= 1500; tick += 101 {
                base := tempo_tick_to_sample(&m, tick, speed)
                for sample in ([?]u64{base, base + 37}) {
                    lo, hi := ref_tick_bounds(sample, cs.refs, cs.rate, cs.ppqn, sp[0], sp[1])
                    got := tempo_sample_to_tick(&m, sample, speed)
                    testing.expectf(t, lo <= got && got <= hi, "sample %d: got %d outside [%d, %d]", sample, got, lo, hi)
                    if lo == hi {
                        testing.expect_value(t, got, lo)
                    }
                    checked += 1
                }
            }
        }
    }
    testing.expect(t, checked > 400, "inverse search must cover every case")
}

@(test)
clock_half_frames_round_up :: proc(t: ^testing.T) {
    segs: [8]Tempo_Segment
    scr: [16]Tempo_Change
    m: Tempo_Map
    // 48 kHz, 480 PPQN, 128 BPM: 46.875 frames per tick, exactly representable.
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], 48000, 480, 128), Clock_Error.None)
    testing.expect_value(t, tempo_tick_to_sample_f64(&m, 4, 1), 187.5)
    testing.expect_value(t, tempo_tick_to_sample(&m, 4, 1), u64(188)) // half up
    testing.expect_value(t, tempo_tick_to_sample(&m, 12, 1), u64(563)) // 562.5 -> 563
    testing.expect_value(t, tempo_tick_to_sample(&m, 3, 1), u64(141)) // 140.625
    testing.expect_value(t, tempo_tick_to_sample(&m, 5, 1), u64(234)) // 234.375
    // Inverse rounds halves up as well: 187.5 frames is tick 4 exactly.
    testing.expect_value(t, tempo_sample_to_tick(&m, 188, 1), u64(4))
    testing.expect_value(t, tempo_sample_to_tick(&m, 187, 1), u64(4))
    // Neighbours of a half frame in the input domain.
    testing.expect_value(t, tempo_sample_to_tick_f64(&m, 187.5, 1), 4.0)
}

@(test)
round_half_up_cases :: proc(t: ^testing.T) {
    testing.expect_value(t, round_half_up_u64(0), u64(0))
    testing.expect_value(t, round_half_up_u64(0.5), u64(1))
    testing.expect_value(t, round_half_up_u64(1.5), u64(2))
    testing.expect_value(t, round_half_up_u64(2.5), u64(3))
    testing.expect_value(t, round_half_up_u64(0.49999999999999994), u64(0))
    testing.expect_value(t, round_half_up_u64(2.4999999), u64(2))
    testing.expect_value(t, round_half_up_u64(-3.0), u64(0))
    testing.expect_value(t, round_half_up_u64(math.nan_f64()), u64(0))
    testing.expect_value(t, round_half_up_u64(math.inf_f64(1)), max(u64))
    testing.expect_value(t, round_half_up_u64(math.inf_f64(-1)), u64(0))
    testing.expect_value(t, round_half_up_u64(F64_TWO_POW_64), max(u64))
    testing.expect_value(t, round_half_up_u64(1e300), max(u64))
    // Largest f64 below 2^64 keeps its exact integer value.
    testing.expect_value(t, round_half_up_u64(18446744073709549568.0), u64(18446744073709549568))
    testing.expect_value(t, round_half_up_u64(9007199254740992.0), u64(9007199254740992))
}

@(test)
clock_invalid_speed_and_samples :: proc(t: ^testing.T) {
    segs: [8]Tempo_Segment
    scr: [16]Tempo_Change
    m: Tempo_Map
    _ = tempo_map_init_constant(&m, segs[:], scr[:], 48000, 480, 120)
    base := tempo_tick_to_sample(&m, 480, 1)
    testing.expect_value(t, base, u64(24_000))
    bad := [?]f64{0, -1, math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}
    for s in bad {
        testing.expect_value(t, tempo_tick_to_sample(&m, 480, s), base)
        testing.expect_value(t, tempo_sample_to_tick(&m, 24_000, s), u64(480))
    }
    // Non-positive or non-finite sample inputs convert to zero.
    testing.expect_value(t, tempo_sample_to_tick_f64(&m, 0, 1), 0.0)
    testing.expect_value(t, tempo_sample_to_tick_f64(&m, -5, 1), 0.0)
    testing.expect_value(t, tempo_sample_to_tick_f64(&m, math.nan_f64(), 1), 0.0)
    testing.expect_value(t, tempo_sample_to_tick_f64(&m, math.inf_f64(1), 1), 0.0)
    testing.expect_value(t, tempo_tick_f_to_seconds(&m, math.nan_f64()), 0.0)
    testing.expect_value(t, tempo_tick_f_to_seconds(&m, -1), 0.0)
}

@(test)
clock_extreme_inputs_are_finite_and_saturate :: proc(t: ^testing.T) {
    segs: [8]Tempo_Segment
    scr: [16]Tempo_Change
    m: Tempo_Map
    testing.expect_value(t, tempo_map_init_constant(&m, segs[:], scr[:], 48000, 480, 120), Clock_Error.None)
    secs := tempo_tick_to_seconds(&m, max(u64))
    testing.expect(t, is_finite(secs) && secs > 0, "max tick converts to finite seconds")
    // Monotone across the whole range.
    ticks := [?]u64{0, 1, 1 << 20, 1 << 40, 1 << 53, (1 << 53) + 1, 1 << 62, max(u64) - 1, max(u64)}
    prev := u64(0)
    for tk in ticks {
        s := tempo_tick_to_sample(&m, tk, 1)
        testing.expect(t, s >= prev, "monotone")
        prev = s
    }
    // A conversion that exceeds u64 saturates instead of wrapping to a small value.
    testing.expect_value(t, tempo_tick_to_sample(&m, max(u64), 1e-300), max(u64))
    testing.expect_value(t, tempo_sample_to_tick(&m, max(u64), 1e300) >= u64(1) << 62, true)
}

@(test)
clock_queries_do_not_allocate :: proc(t: ^testing.T) {
    segs: [8]Tempo_Segment
    scr: [16]Tempo_Change
    m: Tempo_Map
    changes := [?]Tempo_Change{{0, 100}, {960, 60}, {1920, 240}}
    _ = tempo_map_init(&m, segs[:], scr[:], 48000, 480, changes[:])
    counter: Alloc_Counter
    sum := u64(0)
    {
        context.allocator = counting_allocator(&counter)
        context.temp_allocator = counting_allocator(&counter)
        for i in 0 ..< 1000 {
            sum += tempo_tick_to_sample(&m, u64(i) * 7, 0.75)
            sum += tempo_sample_to_tick(&m, u64(i) * 31, 1.5)
            sum += u64(tempo_bpm_at_tick(&m, u64(i)))
        }
    }
    testing.expect(t, sum > 0, "work was done")
    testing.expect_value(t, alloc_total_calls(&counter), u64(0))
    testing.expect_value(t, counter.bytes, u64(0))
}

// ---------------------------------------------------------------- trainer

// Independent integer model in basis points (1.0 == 10000).
trainer_bp :: proc(start, target, step, pps: u64, pass: u64) -> u64 {
    steps := pass / pps
    delta := steps * step
    if start <= target {
        return min(target, start + delta)
    }
    if delta >= start {
        return target
    }
    return max(target, start - delta)
}

@(test)
trainer_ramps_match_basis_point_model :: proc(t: ^testing.T) {
    Cfg :: struct {
        start, target, step: u64,
        pps:                 u32,
    }
    cfgs := [?]Cfg{{5000, 10000, 2000, 2}, {12000, 8000, 1500, 1}, {5000, 10000, 5000, 1}, {7500, 7500, 100, 1}, {5000, 10000, 0, 4}, {10000, 2500, 250, 3}}
    for cfg in cfgs {
        tr, err := speed_trainer_init(f64(cfg.start) / 10000, f64(cfg.target) / 10000, f64(cfg.step) / 10000, cfg.pps)
        testing.expect_value(t, err, Clock_Error.None)
        prev := f64(cfg.start) / 10000
        for pass in 0 ..< u32(200) {
            want := f64(trainer_bp(cfg.start, cfg.target, cfg.step, u64(cfg.pps), u64(pass))) / 10000
            got := speed_trainer_ratio_for_pass(tr, pass)
            testing.expect(t, math.abs(got - want) < 1e-9, "matches basis-point model")
            lo := min(f64(cfg.start), f64(cfg.target)) / 10000
            hi := max(f64(cfg.start), f64(cfg.target)) / 10000
            testing.expect(t, got >= lo - 1e-12 && got <= hi + 1e-12, "bounded by endpoints")
            // Monotone in the direction of travel.
            if cfg.start <= cfg.target {
                testing.expect(t, got >= prev - 1e-12, "non-decreasing")
            } else {
                testing.expect(t, got <= prev + 1e-12, "non-increasing")
            }
            prev = got
        }
    }
    // Reference spot values.
    up, _ := speed_trainer_init(0.5, 1.0, 0.2, 2)
    testing.expect(t, math.abs(speed_trainer_ratio_for_pass(up, 0) - 0.5) < 1e-12, "up 0")
    testing.expect(t, math.abs(speed_trainer_ratio_for_pass(up, 1) - 0.5) < 1e-12, "up 1 cadence")
    testing.expect(t, math.abs(speed_trainer_ratio_for_pass(up, 2) - 0.7) < 1e-12, "up 2")
    testing.expect(t, math.abs(speed_trainer_ratio_for_pass(up, 4) - 0.9) < 1e-12, "up 4")
    testing.expect(t, math.abs(speed_trainer_ratio_for_pass(up, 6) - 1.0) < 1e-12, "up 6 clamp")
    testing.expect_value(t, speed_trainer_ratio_for_pass(up, max(u32)), 1.0)
    down, _ := speed_trainer_init(1.2, 0.8, 0.15, 1)
    testing.expect(t, math.abs(speed_trainer_ratio_for_pass(down, 1) - 1.05) < 1e-12, "down 1")
    testing.expect(t, math.abs(speed_trainer_ratio_for_pass(down, 2) - 0.9) < 1e-12, "down 2")
    testing.expect_value(t, speed_trainer_ratio_for_pass(down, 3), 0.8)
    testing.expect_value(t, speed_trainer_ratio_for_pass(down, max(u32)), 0.8)
    // Zero step and equal endpoints stay constant.
    flat, _ := speed_trainer_init(0.75, 1.5, 0, 1)
    testing.expect_value(t, speed_trainer_ratio_for_pass(flat, 12345), 0.75)
    same, _ := speed_trainer_init(1.25, 1.25, 0.5, 1)
    testing.expect_value(t, speed_trainer_ratio_for_pass(same, 99), 1.25)
}
