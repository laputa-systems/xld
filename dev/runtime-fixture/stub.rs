fn main() {
    let bytes = vec![1u8, 2, 3];
    let text = format!("{}{}", bytes.len(), "x");
    std::hint::black_box(text);
}
