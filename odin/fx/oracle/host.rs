//! One command per line: init KIND, set INDEX VALUE, named NAME VALUE,
//! reset, meta, or process RATE N LEFT RIGHT... (N interleaved pairs).
//! Responses are one line: ok STATUS VALUES..., metadata, or samples followed
//! by two pole histories and four pairs of biquad histories. Floats are hex
//! IEEE-754 f32 bits. Reset clears histories and preserves controls.
#![allow(dead_code)]
extern crate self as music_things_dsp;
#[path="prim.rs"] mod prim;
include!("param_def.rs");
#[path="param_set.rs"] mod param_set;
#[derive(Clone, Copy)] enum EffectKind { Gain, Mute, Polarity, DcOffset, DryWet, Section, ChannelDivider, FirCrossover }
#[derive(Default)] struct FxState { op: [prim::OnePole; 8], bq: [prim::Biquad; 16] }
struct FxCtx { sr: f32 }
trait FxContext { fn fx_ctx(&mut self) -> FxCtx; }
impl FxContext for FxCtx { fn fx_ctx(&mut self) -> FxCtx { FxCtx { sr: self.sr } } }
#[path="utility.rs"] mod utility;
use std::io::{self, BufRead};
fn bits(x:f32) -> String { format!("{:08x}", x.to_bits()) }
fn main() {
 let mut kind = EffectKind::Gain;
 let mut params = param_set::ParamSet::new(utility::params(kind));
 let mut state = FxState::default();
 for line in io::stdin().lock().lines() {
  let line = line.unwrap(); let mut t = line.split_whitespace();
  let Some(cmd) = t.next() else { continue };
  match cmd {
   "init" => { kind = match t.next().unwrap() { "gain"=>EffectKind::Gain, "mute"=>EffectKind::Mute, "polarity"=>EffectKind::Polarity, "dc-offset"=>EffectKind::DcOffset, "dry-wet"=>EffectKind::DryWet, "section"=>EffectKind::Section, "channel-divider"=>EffectKind::ChannelDivider, "fir-crossover"=>EffectKind::FirCrossover, _=>panic!("unknown kind") }; params = param_set::ParamSet::new(utility::params(kind)); state=FxState::default(); println!("ok 1"); }
   "reset" => { state=FxState::default(); println!("ok 1"); }
   "set" => { let i:usize=t.next().unwrap().parse().unwrap(); let v:f32=t.next().unwrap().parse().unwrap(); let ok=i<params.values().len(); params.set(i,v); print!("ok {}",ok as u8); for &x in params.values(){print!(" {}",bits(x));} println!(); }
   "named" => { let name=t.next().unwrap(); let v:f32=t.next().unwrap().parse().unwrap(); let ok=params.set_named(name,v); print!("ok {}",ok as u8); for &x in params.values(){print!(" {}",bits(x));} println!(); }
   "meta" => { let defs=utility::params(kind); print!("meta {}",defs.len()); for d in defs { print!(" {} {} {} {} {}",d.name,bits(d.default),bits(d.min),bits(d.max),if d.unit.is_empty(){"-"}else{d.unit}); } println!(); }
   "process" => { let sr:f32=t.next().unwrap().parse().unwrap(); let n:usize=t.next().unwrap().parse().unwrap(); let mut l=Vec::with_capacity(n); let mut r=Vec::with_capacity(n); for _ in 0..n { l.push(t.next().unwrap().parse::<f32>().unwrap()); r.push(t.next().unwrap().parse::<f32>().unwrap()); } let mut ctx=FxCtx{sr}; utility::process(kind,params.values(),&mut state,&mut [],&mut l,&mut r,&mut ctx); print!("block {}",n); for (a,b) in l.iter().zip(&r){print!(" {} {}",bits(*a),bits(*b));} for p in &state.op[..2]{print!(" {}",bits(p.z));} for b in &state.bq[..4]{print!(" {} {}",bits(b.z1),bits(b.z2));} println!(); }
   _ => panic!("unknown command")
  }
  assert!(t.next().is_none(),"extra input");
 }
}
