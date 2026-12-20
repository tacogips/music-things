//! Compile beside the archived, unchanged fft.rs.
#[path = "fft.rs"] mod fft;
use fft::Fft;
fn sample(kind: usize, i: usize, n: usize) -> (f32,f32) {
    match kind {
        0 => (0.,0.),
        1 => (if i == n/3 {1.} else {0.},0.),
        2 => (((i*37%101) as i32-50) as f32/50.,0.),
        3 => (((i*37%101) as i32-50) as f32/50.,((i*53%97) as i32-48) as f32/48.),
        4..=8 => ((std::f32::consts::TAU * ([1,7,8,128,255][kind-4]*i) as f32 / n as f32 + 0.37).sin(),0.),
        9 => (1.,0.),
        10 => (if i%2==0 {1.} else {-1.},0.),
        _ => (if i==7 || i==n-7 {0.5} else {0.}, if i==7 {0.25} else if i==n-7 {-0.25} else {0.}),
    }
}
fn main() {
 for n in [2,8,512,4096] {
  let fft=Fft::new(n);
  for kind in 0..if n==512 {12} else {4} {
   let (original_re,original_im): (Vec<_>,Vec<_>)=(0..n).map(|i|sample(kind,i,n)).unzip();
   for mode in 0..3 {
    let (mut re,mut im)=(original_re.clone(),original_im.clone());
    if mode==0 || mode==2 {fft.forward(&mut re,&mut im);}
    if mode==1 || mode==2 {fft.inverse(&mut re,&mut im);}
    for i in 0..n {println!("fft.{n}.{kind}.{mode}.{i}.re {}\nfft.{n}.{kind}.{mode}.{i}.im {}",re[i],im[i]);}
   }
   for length_id in 0..3 {
    let length=[n/2,n,n+3][length_id];
    let input: Vec<_>=(0..length).map(|i|sample(kind,i,n).0).collect();
    let (mut re,mut im,mut mags)=(vec![0.;n],vec![0.;n],vec![0.;n/2]);
    fft.magnitudes(&input,&mut re,&mut im,&mut mags);
    let bands=fft.octave_bands(&input,&mut vec![0.;2*n+n/2]);
    for (i,x) in mags.iter().enumerate() {println!("fft.{n}.{kind}.mag.{length_id}.{i} {x}");}
    for (i,x) in bands.iter().enumerate() {println!("fft.{n}.{kind}.band.{length_id}.{i} {x}");}
   }
  }
 }
}
