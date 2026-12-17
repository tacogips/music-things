package main

// Typed ITF replay of odin/rt/spec/clock.qnt against production rt.Tempo_Map
// and rt.Speed_Trainer.  Decoders are the generated adapters
// (clock_types.gen.odin / clock_adapter.gen.odin, from
// odin/rt/replay/raven.model.json via `raven quint codegen`); this driver
// only applies decoded inputs to production code and compares outputs.
//
// Correspondence (Quint -> Odin):
//   changes (120@0, 60@960, 240@1920) -> tempo_map_init fixture (48kHz/480PPQN)
//   tick_to_sample(tick, bps)         -> tempo_tick_to_sample(tick, bps/100)
//   sample_to_tick(sample, bps)       -> tempo_sample_to_tick(sample, bps/100)
//   trainer(pass, pps)                -> speed_trainer_ratio_for_pass on
//                                        (0.5 -> 1.5 by 0.25), steps via rt_core
//   wrap_query(tick)                  -> rt_core.loop_wrap_tick(960, 1920, tick)
//   faulted                           -> false: the extracted checked calls
//                                        cannot fault on these in-range inputs
//                                        (production Odin returns plain values)

import q "../../../quint-odin"
import rtc "../core"
import rt "../"

Clock_State :: struct {
    tmap:         rt.Tempo_Map,
    segs:        [4]rt.Tempo_Segment,
    scratch:     [8]rt.Tempo_Change,
    op:          string,
    sample_out:  i64,
    tick_out:    i64,
    ratio_bps:   i64,
    steps_out:   i64,
    wrap_out:    i64,
    faulted:     bool,
    steps:       i64,
}

clock_apply_init :: proc(st: ^Clock_State, a: Action) -> bool {
    if a.op != "init" { return false }
    st^ = {}
    changes := [3]rt.Tempo_Change{{0, 120}, {960, 60}, {1920, 240}}
    if rt.tempo_map_init(&st.tmap, st.segs[:], st.scratch[:], 48000, 480, changes[:]) != .None {
        return false
    }
    st.op = "init"
    return true
}

clock_apply_step :: proc(st: ^Clock_State, a: Action) -> bool {
    st.steps += 1
    st.op = a.op
    switch a.op {
    case "tick_to_sample":
        speed := f64(a.speed_in) / 100.0
        st.sample_out = i64(rt.tempo_tick_to_sample(&st.tmap, u64(a.tick_in), speed))
    case "sample_to_tick":
        speed := f64(a.speed_in) / 100.0
        st.tick_out = i64(rt.tempo_sample_to_tick(&st.tmap, u64(a.sample_in), speed))
    case "trainer":
        trainer, err := rt.speed_trainer_init(0.5, 1.5, 0.25, u32(a.pps_in))
        if err != .None { return false }
        ratio := rt.speed_trainer_ratio_for_pass(trainer, u32(a.pass_in))
        st.ratio_bps = i64(ratio * 100.0 + 0.5)
        st.steps_out = i64(rtc.trainer_steps(u32(a.pass_in), u32(a.pps_in)))
    case "wrap":
        st.wrap_out = i64(rtc.loop_wrap_tick(960, 1920, u64(a.wrap_in)))
    case:
        return false
    }
    return true
}

clock_compare :: proc(st: ^Clock_State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
    // `op` is an action-only variable in the generated Expected; an unknown
    // op is rejected in apply_step, and every output field is compared here.
    ok := q.check_field(diffs, "sample_out", e.sample_out, st.sample_out)
    ok = q.check_field(diffs, "tick_out", e.tick_out, st.tick_out) && ok
    ok = q.check_field(diffs, "ratio_bps", e.ratio_bps, st.ratio_bps) && ok
    ok = q.check_field(diffs, "steps_out", e.steps_out, st.steps_out) && ok
    ok = q.check_field(diffs, "wrap_out", e.wrap_out, st.wrap_out) && ok
    ok = q.check_field(diffs, "faulted", e.faulted, st.faulted) && ok
    ok = q.check_field(diffs, "steps", e.steps, st.steps) && ok
    return ok
}

clock_action_name :: proc(a: Action) -> string {
    return a.op
}

clock_driver :: proc() -> q.Driver(Clock_State, Expected, Action) {
    return {
        name            = "rt.clock",
        decode_action   = decode_action,
        decode_expected = decode_expected,
        apply_init      = clock_apply_init,
        apply_step      = clock_apply_step,
        compare         = clock_compare,
        action_name     = clock_action_name,
    }
}
