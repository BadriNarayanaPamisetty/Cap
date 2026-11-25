fn main() {
    let v: Vec<f32> = std::env::args().map(|a| a.len() as f32).collect();
    println!("{}", v.iter().sum::<f32>());
}
