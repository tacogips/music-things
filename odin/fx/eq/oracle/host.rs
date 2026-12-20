//! One command per line: init KIND, set INDEX VALUE, named NAME VALUE,
//! reset, meta, or process RATE N LEFT RIGHT... (N interleaved pairs of hexadecimal IEEE-754 f32 bits).
//! Responses are one line: ok STATUS VALUES..., metadata, or samples followed
//! by sixteen pairs of biquad histories. Floats are hex
//! IEEE-754 f32 bits. Reset clears histories and preserves controls.
#![allow(dead_code)]
extern crate self as music_things_dsp;
#[path="prim.rs"] mod prim;
include!("param_def.rs");
#[path="param_set.rs"] mod param_set;
#[derive(Clone, Copy, PartialEq)] enum EffectKind { Peq, Geq, DynamicEq, Tilt, Tone, LoudnessEq, Lpf, Hpf, Bpf, Notch, Comb, Narrow, LinearPhaseEq, GroupDelayEq, Crossover }
#[derive(Default)] struct FxState { bq: [prim::Biquad; 16], dl: [prim::DelayLine; 2], env: [prim::Follower; 2], s: [f32; 2] }
struct FxCtx { sr: f32 }
trait FxContext { fn fx_ctx(&mut self) -> FxCtx; }
impl FxContext for FxCtx { fn fx_ctx(&mut self) -> FxCtx { FxCtx { sr: self.sr } } }
#[path="eq.rs"] mod eq;
use std::io::{self, BufRead};
fn bits(x:f32) -> String { format!("{:08x}", x.to_bits()) }
fn main() {
 let mut kind = EffectKind::Lpf;
 let mut params = param_set::ParamSet::new(eq::params(kind));
 let mut state = FxState::default();
 for line in io::stdin().lock().lines() {
  let line = line.unwrap(); let mut t = line.split_whitespace();
  let Some(cmd) = t.next() else { continue };
  match cmd {
   "init" => { kind = match t.next().unwrap() { "peq"=>EffectKind::Peq, "geq"=>EffectKind::Geq, "tilt"=>EffectKind::Tilt, "tone"=>EffectKind::Tone, "loudness-eq"=>EffectKind::LoudnessEq, "lpf"=>EffectKind::Lpf, "hpf"=>EffectKind::Hpf, "bpf"=>EffectKind::Bpf, "notch"=>EffectKind::Notch, "narrow"=>EffectKind::Narrow, _=>panic!("unknown kind") }; params = param_set::ParamSet::new(eq::params(kind)); state=FxState::default(); println!("ok 1"); }
   "reset" => { state=FxState::default(); println!("ok 1"); }
   "set" => { let i:usize=t.next().unwrap().parse().unwrap(); let v:f32=t.next().unwrap().parse().unwrap(); let ok=i<params.values().len(); params.set(i,v); print!("ok {}",ok as u8); for &x in params.values(){print!(" {}",bits(x));} println!(); }
   "named" => { let name=t.next().unwrap(); let v:f32=t.next().unwrap().parse().unwrap(); let ok=params.set_named(name,v); print!("ok {}",ok as u8); for &x in params.values(){print!(" {}",bits(x));} println!(); }
   "meta" => { let defs=eq::params(kind); print!("meta {}",defs.len()); for d in defs { print!(" {} {} {} {} {}",d.name,bits(d.default),bits(d.min),bits(d.max),if d.unit.is_empty(){"-"}else{d.unit}); } println!(); }
   "process" => { let sr:f32=t.next().unwrap().parse().unwrap(); let n:usize=t.next().unwrap().parse().unwrap(); let mut l=Vec::with_capacity(n); let mut r=Vec::with_capacity(n); for _ in 0..n { l.push(f32::from_bits(u32::from_str_radix(t.next().unwrap(),16).unwrap())); r.push(f32::from_bits(u32::from_str_radix(t.next().unwrap(),16).unwrap())); } let mut ctx=FxCtx{sr}; eq::process(kind,params.values(),&mut state,&mut [],&mut l,&mut r,&mut ctx); print!("block {}",n); for (a,b) in l.iter().zip(&r){print!(" {} {}",bits(*a),bits(*b));} for b in &state.bq[..16]{print!(" {} {}",bits(b.z1),bits(b.z2));} println!(); }
   _ => panic!("unknown command")
  }
  assert!(t.next().is_none(),"extra input");
 }
}
