//! Binary little-endian protocol. Commands: 0 init(kind, rate bits), 1 metadata,
//! 2 set(index, value bits), 3 process(count, interleaved f32 bits), 4 reset.
//! Kind indices are delay, ping-pong, multitap, time-align. Each response starts
//! with a u32 status. Metadata contains memory length, count, and definitions;
//! strings are u32 byte length followed by UTF-8. Process returns count and wet
//! interleaved samples. State and memory persist across process and set calls.
#![allow(dead_code)]
extern crate self as music_things_dsp;
#[path="prim.rs"] mod prim;
include!("param_def.rs");
#[path="param_set.rs"] mod param_set;
#[derive(Clone, Copy, PartialEq)] enum EffectKind { Delay, PingPong, Multitap, TimeAlign }
#[derive(Default)] struct FxState { dl: [prim::DelayLine; 2], op: [prim::OnePole; 2] }
struct FxCtx { sr: f32 }
trait FxContext { fn fx_ctx(&mut self) -> FxCtx; }
impl FxContext for FxCtx { fn fx_ctx(&mut self) -> FxCtx { FxCtx { sr: self.sr } } }
#[path="delay.rs"] mod delay;
use std::io::{self, Read, Write};
fn read_u32(r: &mut impl Read) -> u32 { let mut b=[0;4]; r.read_exact(&mut b).unwrap(); u32::from_le_bytes(b) }
fn put(w: &mut impl Write, x:u32) { w.write_all(&x.to_le_bytes()).unwrap(); }
fn string(w: &mut impl Write, s:&str) { put(w,s.len() as u32); w.write_all(s.as_bytes()).unwrap(); }
fn main() {
 let stdin=io::stdin(); let mut input=stdin.lock(); let stdout=io::stdout(); let mut out=stdout.lock();
 let mut kind=EffectKind::Delay; let mut rate=48000.0; let mut state=FxState::default();
 let mut params=param_set::ParamSet::new(delay::params(kind)); let mut mem=Vec::new();
 loop {
  let mut command=[0;4]; match input.read_exact(&mut command) { Ok(())=>{}, Err(e) if e.kind()==io::ErrorKind::UnexpectedEof=>break, Err(e)=>panic!("{e}") }
  match u32::from_le_bytes(command) {
   0 => { kind=match read_u32(&mut input) { 0=>EffectKind::Delay,1=>EffectKind::PingPong,2=>EffectKind::Multitap,3=>EffectKind::TimeAlign,_=>panic!("kind") }; rate=f32::from_bits(read_u32(&mut input)); params=param_set::ParamSet::new(delay::params(kind)); state=FxState::default(); mem=vec![0.0;delay::mem_len(kind,rate)]; delay::init(kind,&mut state,mem.len(),rate); put(&mut out,1); }
   1 => { put(&mut out,1); put(&mut out,delay::mem_len(kind,rate) as u32); let defs=delay::params(kind); put(&mut out,defs.len() as u32); for d in defs { string(&mut out,d.name); put(&mut out,d.default.to_bits()); put(&mut out,d.min.to_bits()); put(&mut out,d.max.to_bits()); string(&mut out,d.unit); } }
   2 => { let i=read_u32(&mut input) as usize; let v=f32::from_bits(read_u32(&mut input)); let ok=i<params.values().len(); params.set(i,v); put(&mut out,ok as u32); for &v in params.values(){put(&mut out,v.to_bits());} }
   3 => { let n=read_u32(&mut input) as usize; let mut l=Vec::with_capacity(n); let mut r=Vec::with_capacity(n); for _ in 0..n {l.push(f32::from_bits(read_u32(&mut input))); r.push(f32::from_bits(read_u32(&mut input)));} delay::process(kind,params.values(),&mut state,&mut mem,&mut l,&mut r,&mut FxCtx{sr:rate}); put(&mut out,1); put(&mut out,n as u32); for (a,b) in l.iter().zip(&r){put(&mut out,a.to_bits());put(&mut out,b.to_bits());} }
   4 => { state=FxState::default(); mem.fill(0.0); delay::init(kind,&mut state,mem.len(),rate); put(&mut out,1); }
   _ => panic!("command"),
  } out.flush().unwrap();
 }
}
