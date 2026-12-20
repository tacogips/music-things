mod prim;
mod sample_view;
use prim::{allpass, DelayLine};
use sample_view::{NoSamples, SampleSource, SampleView};

struct Source;
impl SampleSource for Source {
    fn sample(&self, id: u32) -> Option<SampleView<'_>> {
        if id == 7 { Some(SampleView { data: &[1.0, -2.0, 3.0, 4.0, 5.0], channels: 2, rate: 48000 }) } else { None }
    }
}
fn main() {
    println!("kind,sequence,capacity,step,input,delay,gain,cursor,offset,length,position,result,feedback");
    for channels in [1, 2, 3, 8, 255] {
        let v = SampleView { data: &[1.0; 7], channels, rate: 48000 };
        println!("frames,sample,{channels},0,0,0,0,0,0,0,0,{},0", v.frames());
    }
    for id in [7, 8] {
        let result = Source.sample(id).map_or(-1, |v| v.frames() as i32);
        println!("lookup,sample,0,{id},0,0,0,0,0,0,0,{result},0");
    }
    println!("lookup,empty,0,0,0,0,0,0,0,0,0,{},0", i32::from(NoSamples.sample(0).is_some()));
    for n in [1usize, 3, 8] {
        for sequence in ["impulse", "signed"] {
            let mut cursor = 2;
            let mut line = DelayLine::carve(&mut cursor, n + 2, n);
            let mut mem = vec![0.0; n + 2];
            println!("carve,{sequence},{n},0,0,0,0,{cursor},{},{},{},0,0", line.off,line.len,line.pos);
            for step in 0..40 {
                let x = if sequence == "impulse" { if step == 0 { 1.0 } else { 0.0 } } else { ((step % 9) as f32 - 4.0) / 8.0 };
                line.write(&mut mem, x);
                println!("write,{sequence},{n},{step},{x},0,0,{cursor},{},{},{},{},0",line.off,line.len,line.pos,line.tap(&mem,1));
                for d in [0usize, 1, n, n + 5] {
                    println!("tap,{sequence},{n},{step},{x},{d},0,{cursor},{},{},{},{},0",line.off,line.len,line.pos,line.tap(&mem,d));
                }
                for d in [0.0f32, 1.5, n as f32 - 0.25, n as f32 + 5.0] {
                    let result = line.read(&mem,d);
                    assert!(result.is_finite());
                    println!("read,{sequence},{n},{step},{x},{d},0,{cursor},{},{},{},{result},0",line.off,line.len,line.pos);
                }
            }
            let mut cursor = 2;
            let mut line = DelayLine::carve(&mut cursor, n + 2, n);
            let mut mem = vec![0.0; n + 2];
            for step in 0..40 {
                let x = if sequence == "impulse" { if step == 0 { 1.0 } else { 0.0 } } else { ((step % 9) as f32 - 4.0) / 8.0 };
                let d = [0, 1, n, n + 5][step % 4];
                let y = allpass(&mut line, &mut mem, x, d, 0.5);
                let feedback = line.tap(&mem, 1);
                assert!(y.is_finite() && feedback.is_finite());
                println!("allpass,{sequence},{n},{step},{x},{d},0.5,{cursor},{},{},{},{y},{feedback}",line.off,line.len,line.pos);
            }
        }
    }
}
