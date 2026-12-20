//! Standalone reference driver. Compile beside the unmodified upstream prim.rs.
#[path = "prim.rs"]
mod prim;
use prim::*;
use std::fmt::Display;

fn row(key: &str, value: impl Display) { println!("{} {}", key, value); }
fn biquad_state(key: &str, b: &Biquad) {
    for (name, value) in [("b0", b.b0), ("b1", b.b1), ("b2", b.b2), ("a1", b.a1), ("a2", b.a2), ("z1", b.z1), ("z2", b.z2)] {
        row(&format!("{}.{}", key, name), value);
    }
}
fn input(kind: usize, frame: usize, rng: &mut Rng) -> f32 {
    match kind { 0 => if frame == 0 { 1.0 } else { 0.0 }, 1 => 1.0, _ => rng.bipolar() }
}
fn main() {
    let shapes = [Shape::Lowpass, Shape::Highpass, Shape::Bandpass, Shape::Notch, Shape::Allpass, Shape::Peak, Shape::LowShelf, Shape::HighShelf];
    for sr in [44100.0_f32, 48000.0] {
        let rate = sr as u32;
        for (shape_id, shape) in shapes.iter().enumerate() {
            for stream in 0..3 {
                let prefix = format!("biquad.{}.{}.{}", rate, shape_id, stream);
                let mut b = Biquad::identity();
                b.set(*shape, 1000.0, 0.707, 6.0, sr);
                biquad_state(&format!("{}.initial", prefix), &b);
                let mut rng = Rng::new(1);
                for i in 0..512 {
                    if i == 256 {
                        b.set(*shape, 3500.0, 1.25, -9.0, sr);
                        biquad_state(&format!("{}.retune", prefix), &b);
                    }
                    if i == 384 {
                        b.z1 = 0.0; b.z2 = 0.0;
                        biquad_state(&format!("{}.reset", prefix), &b);
                    }
                    let x = input(stream, i, &mut rng);
                    row(&format!("{}.sample.{:03}", prefix, i), b.run(x));
                }
                biquad_state(&format!("{}.end", prefix), &b);
            }
        }
        for stream in 0..3 {
            let mut rng = Rng::new(1);
            let mut lp = OnePole::default();
            let mut hp = OnePole::default();
            let mut follower = Follower::default();
            let a = OnePole::coef(1000.0, sr);
            let att = OnePole::time_coef(0.01, sr);
            let rel = OnePole::time_coef(0.1, sr);
            let prefix = format!("stream.{}.{}", rate, stream);
            row(&format!("{}.coef", prefix), a);
            row(&format!("{}.attack", prefix), att);
            row(&format!("{}.release", prefix), rel);
            for i in 0..512 {
                if i == 384 { lp.z = 0.0; hp.z = 0.0; follower.env = 0.0; }
                let x = input(stream, i, &mut rng);
                row(&format!("{}.lp.{:03}", prefix, i), lp.lp(x, a));
                row(&format!("{}.hp.{:03}", prefix, i), hp.hp(x, a));
                row(&format!("{}.follower.{:03}", prefix, i), follower.run(x, att, rel));
                if i == 255 || i == 383 || i == 511 {
                    row(&format!("{}.lp_state.{:03}", prefix, i), lp.z);
                    row(&format!("{}.hp_state.{:03}", prefix, i), hp.z);
                    row(&format!("{}.env_state.{:03}", prefix, i), follower.env);
                }
            }
        }
        let mut lfo = Lfo::default();
        for i in 0..512 {
            row(&format!("lfo.{}.next.{:03}", rate, i), lfo.next(2.0, sr));
            if i == 255 || i == 511 { row(&format!("lfo.{}.phase.{:03}", rate, i), lfo.phase); }
        }
        let mut block = Lfo { phase: 0.95 };
        for (i, frames) in [512_u32, 1024, 0, 2048, 512, 1024].iter().enumerate() {
            if i == 4 { block.phase = 0.0; }
            row(&format!("lfo.{}.block.{:03}", rate, i), block.next(2.0, sr / (*frames).max(1) as f32));
            row(&format!("lfo.{}.block_phase.{:03}", rate, i), block.phase);
        }
        for i in 0..4 {
            let mut l = Lfo { phase: i as f32 / 4.0 };
            row(&format!("lfo.{}.quarter.{}", rate, i), l.uni(0.0, sr));
        }
    }
    for seed in [0_u32, 1, u32::MAX] {
        let mut rng = Rng::new(seed);
        row(&format!("rng.{}.initial", seed), rng.s);
        for i in 0..512 {
            match i % 3 {
                0 => row(&format!("rng.{}.raw.{:03}", seed, i), rng.next_u32()),
                1 => row(&format!("rng.{}.unit.{:03}", seed, i), rng.unit()),
                _ => row(&format!("rng.{}.bipolar.{:03}", seed, i), rng.bipolar()),
            }
            row(&format!("rng.{}.state.{:03}", seed, i), rng.s);
        }
    }
    for (i, x) in [-121.0_f32, -120.0, -4.5, -1.01, -1.0, -0.5, 0.0, 0.5, 1.0, 1.01, 4.5, 48.0, 49.0].iter().copied().enumerate() {
        let p = format!("helper.{:02}", i);
        row(&format!("{}.tanh", p), tanh(x));
        row(&format!("{}.soft_clip", p), soft_clip(x));
        row(&format!("{}.clampf", p), clampf(x, 0.0, 1.0));
        row(&format!("{}.db_to_gain", p), db_to_gain(x));
        row(&format!("{}.gain_to_db", p), gain_to_db(x));
        let (l, r) = pan_gains(x); row(&format!("{}.pan_l", p), l); row(&format!("{}.pan_r", p), r);
        let (l, r) = balance_gains(x); row(&format!("{}.balance_l", p), l); row(&format!("{}.balance_r", p), r);
    }
    let mut mem = [0.0_f32; 8];
    let mut cursor = 0;
    let mut delay = DelayLine::carve(&mut cursor, mem.len(), 8);
    row("delay.capacity", delay.capacity());
    for i in 0..512 {
        let x = if i == 0 { 1.0 } else { 0.0 };
        row(&format!("delay.allpass.{:03}", i), allpass(&mut delay, &mut mem, x, 4, 0.5));
        row(&format!("delay.tap.{:03}", i), delay.tap(&mem, 2));
        row(&format!("delay.read.{:03}", i), delay.read(&mem, 2.5));
        row(&format!("delay.pos.{:03}", i), delay.pos);
    }
}
