//! Offline line protocol: each input line is `kind init sr n stride window base cap`
//! followed by n pairs of decimal f32 left/right samples. Kinds are level,
//! spectrum, spectrogram, note-spectrogram, oscilloscope, pitch, stereo.
//! init=1 resets state and table; subsequent calls retain both. stride is the
//! oscilloscope decimation parameter. Output is clamped count followed by the
//! table's f32 bit patterns as eight-digit hexadecimal words, in cell order.
//! Fields are ASCII whitespace separated, with exactly one call per newline.
//! Numeric inputs are decimal values parsed as f32; paired drivers must receive
//! the same input bytes. Output has one newline per call, decimal cumulative
//! clamp count first, then exactly cap lowercase hexadecimal words. A nonzero
//! init creates fresh state and a zero-filled table; otherwise the table is
//! resized, preserving its prefix and zero-filling any new cells. Calls within
//! one initialized sequence must retain the same kind and sample rate.
#![allow(dead_code)]
extern crate self as music_things_dsp;
#[path = "fft.rs"] mod fft;
#[path = "prim.rs"] mod prim;

    use crate::{fft::Fft, prim::{DelayLine, OnePole}};
    #[derive(Clone, Copy)] pub enum AnalyzerKind { Level, Spectrum, Spectrogram, NoteSpectrogram, Oscilloscope, PitchMeter, StereoMeter }
    #[derive(Clone, Copy)] pub enum EffectKind { Analyzer(AnalyzerKind), Other }
    impl From<AnalyzerKind> for EffectKind { fn from(v: AnalyzerKind) -> Self { Self::Analyzer(v) } }
    pub struct ParamDef;
    impl ParamDef {
        pub const fn new(_: &'static str, _: f32, _: f32, _: f32) -> Self { Self }
        pub const fn unit(_: &'static str, _: f32, _: f32, _: f32, _: &'static str) -> Self { Self }
    }
    #[derive(Default)] pub struct FxState { pub dl: [DelayLine; 1], pub op: [OnePole; 5], pub s: [f32; 2] }
    #[derive(Default)] pub struct Stats { pub clamped: usize }
    pub struct FxCtx<'a> { pub sr: f32, pub fft: &'a Fft, pub scratch: &'a mut [f32], pub analysis: &'a mut [f32], pub stats: &'a mut Stats }
    pub trait FxContext { fn fx_ctx(&mut self) -> FxCtx<'_>; }
    impl FxContext for FxCtx<'_> {
        fn fx_ctx(&mut self) -> FxCtx<'_> { FxCtx { sr: self.sr, fft: self.fft, scratch: self.scratch, analysis: self.analysis, stats: self.stats } }
    }
#[path = "analyzer.rs"] mod analyzer;
use std::io::{self, BufRead};

fn main() {
    let fft = fft::Fft::new(fft::FFT_SIZE);
    let mut state = FxState::default();
    let mut mem = Vec::new();
    let mut table = Vec::new();
    let mut stats = Stats::default();
    let mut scratch = vec![0.0; fft::FFT_SIZE * 4];
    for line in io::stdin().lock().lines() {
        let line = line.expect("input");
        if line.trim().is_empty() { continue; }
        let mut t = line.split_whitespace();
        let kind = match t.next().expect("kind") {
            "level" => AnalyzerKind::Level, "spectrum" => AnalyzerKind::Spectrum,
            "spectrogram" => AnalyzerKind::Spectrogram, "note-spectrogram" => AnalyzerKind::NoteSpectrogram,
            "oscilloscope" => AnalyzerKind::Oscilloscope, "pitch" => AnalyzerKind::PitchMeter,
            "stereo" => AnalyzerKind::StereoMeter, _ => panic!("unknown kind"),
        };
        let init: u8 = t.next().unwrap().parse().unwrap();
        let sr: f32 = t.next().unwrap().parse().unwrap();
        let n: usize = t.next().unwrap().parse().unwrap();
        let stride: f32 = t.next().unwrap().parse().unwrap();
        let window: f32 = t.next().unwrap().parse().unwrap();
        let base: f32 = t.next().unwrap().parse().unwrap();
        let cap: usize = t.next().unwrap().parse().unwrap();
        let mut l = Vec::with_capacity(n); let mut r = Vec::with_capacity(n);
        for _ in 0..n { l.push(t.next().expect("left sample").parse().unwrap()); r.push(t.next().expect("right sample").parse().unwrap()); }
        assert!(t.next().is_none(), "extra input");
        if init != 0 {
            state = FxState::default(); stats = Stats::default();
            mem = vec![0.0; analyzer::mem_len(kind, sr)];
            analyzer::init(kind, &mut state, mem.len(), sr);
            table = vec![0.0; cap];
        } else { table.resize(cap, 0.0); }
        let parameter = if matches!(kind, AnalyzerKind::Oscilloscope) { stride } else { window };
        let mut ctx = FxCtx { sr, fft: &fft, scratch: &mut scratch, analysis: &mut table, stats: &mut stats };
        analyzer::process(kind, &[base, parameter], &mut state, &mut mem, &mut l, &mut r, &mut ctx);
        print!("{}", stats.clamped);
        for x in &table { print!(" {:08x}", x.to_bits()); }
        println!();
    }
}
