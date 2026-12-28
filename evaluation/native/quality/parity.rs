// Rust parity kernels for the XSH native code-quality investigation: the same algorithms,
// representations and inputs as kernels.xsh (i64 values in a Vec<Vec> for List[Int], &[u8] for
// Bytes). Built with `rustc -O parity.rs -o parity`.
// Usage: parity <search|adler|wordmix|listsum> [COUNT]

use std::env;

#[inline(never)]
fn locate(starts: &[i64], size: i64, value: i64) -> i64 {
    if value < 0 || value >= size {
        return -1;
    }
    let mut low: usize = 0;
    let mut high: usize = starts.len();
    while high - low > 1 {
        let middle = (low + high) / 2;
        if starts[middle] <= value {
            low = middle;
        } else {
            high = middle;
        }
    }
    low as i64
}

#[inline(never)]
fn search(starts: &[i64], count: i64) -> i64 {
    let mut total: i64 = 0;
    let mut n: i64 = 0;
    while n < count {
        total += locate(starts, 4096, (n * 37) % 4096);
        n += 1;
    }
    total
}

const MODULUS: i64 = 65521;
const NMAX: i64 = 5552;

#[inline(never)]
fn adler(data: &[u8]) -> i64 {
    let mut low: i64 = 1;
    let mut high: i64 = 0;
    let mut since: i64 = 0;
    for byte in data {
        low += *byte as i64;
        high += low;
        since += 1;
        if since == NMAX {
            low %= MODULUS;
            high %= MODULUS;
            since = 0;
        }
    }
    low %= MODULUS;
    high %= MODULUS;
    high * 65536 + low
}

#[inline(never)]
fn adler_loop(data: &[u8], count: i64) -> i64 {
    let mut total: i64 = 0;
    let mut n: i64 = 0;
    while n < count {
        total += adler(data);
        n += 1;
    }
    total
}

#[inline(never)]
fn wordmix(seed: i64, count: i64) -> i64 {
    let mut x = seed as u64;
    let mut n: i64 = 0;
    while n < count {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        n += 1;
    }
    x as i64
}

#[inline(never)]
fn listsum(values: &[i64], count: i64) -> i64 {
    let mut total: i64 = 0;
    let mut n: i64 = 0;
    while n < count {
        let mut i: usize = 0;
        while i < values.len() {
            total += values[i] * 3 - i as i64;
            i += 1;
        }
        n += 1;
    }
    total
}

#[inline(never)]
fn u64_at(data: &[u8], at: usize) -> i64 {
    if at >= data.len() || data.len() - at < 8 {
        -1
    } else {
        let mut buf = [0u8; 8];
        buf.copy_from_slice(&data[at..at + 8]);
        i64::from_le_bytes(buf)
    }
}

#[inline(never)]
fn elfread(data: &[u8], count: i64) -> i64 {
    let mut total: i64 = 0;
    let mut n: i64 = 0;
    let span = (data.len() - 8) as i64;
    while n < count {
        let at = ((n * 37) % span) as usize;
        total += u64_at(data, at) & 0xffff;
        n += 1;
    }
    total
}

#[inline(never)]
fn merge(a: &[i64], b: &[i64], count: i64) -> i64 {
    let mut total: i64 = 0;
    let mut n: i64 = 0;
    while n < count {
        let mut i: usize = 0;
        let mut j: usize = 0;
        let mut last: i64 = -1;
        while i < a.len() || j < b.len() {
            let value: i64;
            if j >= b.len() || (i < a.len() && a[i] <= b[j]) {
                value = a[i];
                i += 1;
            } else {
                value = b[j];
                j += 1;
            }
            if value != last {
                total += value;
                last = value;
            }
        }
        n += 1;
    }
    total
}

fn main() {
    let args: Vec<String> = env::args().collect();
    let kernel = args.get(1).map(|s| s.as_str()).unwrap_or("search");
    let count: i64 = args.get(2).and_then(|s| s.parse().ok()).unwrap_or(1);
    match kernel {
        "search" => {
            let starts: Vec<i64> = (0..256).map(|i| i * 16).collect();
            println!("{}", search(&starts, count));
        }
        "adler" => {
            let data: Vec<u8> = (0..65536).map(|i| ((i * 31 + 7) % 251) as u8).collect();
            println!("{}", adler_loop(&data, count));
        }
        "wordmix" => {
            println!("{}", wordmix(2685821657736338717, count));
        }
        "listsum" => {
            let values: Vec<i64> = (0..256).map(|i| i * 16).collect();
            println!("{}", listsum(&values, count));
        }
        "elfread" => {
            let data: Vec<u8> = (0..65536).map(|i| ((i * 31 + 7) % 251) as u8).collect();
            println!("{}", elfread(&data, count));
        }
        "merge" => {
            let a: Vec<i64> = (0..256).map(|i| i * 16).collect();
            let b: Vec<i64> = (0..256).map(|i| i * 16 + 8).collect();
            println!("{}", merge(&a, &b, count));
        }
        _ => {
            eprintln!("unknown kernel: {}", kernel);
            std::process::exit(2);
        }
    }
}
