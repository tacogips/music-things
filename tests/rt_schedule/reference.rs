extern crate reference;
use reference::{EventSink, SampleScheduler, TimedEvent};
use std::io::{self, BufRead};
#[derive(Default)]
struct Journal(Vec<String>);
impl EventSink<usize> for Journal {
    fn on_event(&mut self, e: &usize) {
        self.0.push(format!("e{}", e));
    }
    fn render(&mut self, p: usize, n: usize) {
        self.0.push(format!("r{},{}", p, n));
    }
}
fn main() {
    for line in io::stdin().lock().lines() {
        let line = line.unwrap();
        let mut it = line.split_whitespace().map(|n| n.parse::<u64>().unwrap());
        let start = it.next().unwrap();
        let frames = it.next().unwrap();
        let ev: Vec<_> = it
            .enumerate()
            .map(|(i, v)| TimedEvent {
                sample: start.saturating_add(v / 2),
                order: (v % 2) as u32,
                payload: i,
            })
            .collect();
        let mut s = SampleScheduler::new(ev);
        s.seek(start);
        let mut j = Journal::default();
        s.process_block(frames as usize, &mut j);
        println!(
            "{} {} {}",
            s.playhead(),
            s.remaining_events(),
            j.0.join(";")
        );
    }
}
