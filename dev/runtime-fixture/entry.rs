use xsh_archive::{Codec, Compression, EntryKind, EntryMeta};

fn main() {
    let names: Vec<&str> = Codec::ALL.iter().map(|codec| codec.name()).collect();
    let detected = Codec::detect_magic(&[0x28, 0xb5, 0x2f, 0xfd]).map(|codec| codec.name()).unwrap_or("none");
    let suffix = Compression::Auto
        .resolve_write(b"fixture.tar.zst")
        .map(|codec| codec.name())
        .unwrap_or("none");
    let meta = EntryMeta::new(b"fixture.txt".to_vec(), EntryKind::File);
    let missing = graviola_cpu::missing(&["neon"], |feature| feature == "neon")
        .map(|text| text.len())
        .unwrap_or(0);
    println!(
        "runtime-fixture codecs={} detected={} suffix={} index={} missing={}",
        names.join(","),
        detected,
        suffix,
        meta.index_bytes(),
        missing
    );
}
