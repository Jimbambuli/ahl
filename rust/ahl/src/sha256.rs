//! SHA-256, for the short name of a build that `ahl --version` prints.

pub fn sha256(data: &[u8]) -> [u8; 32] {
    // the first 32 bits of the fractional parts of the primes' cube roots and square roots
    let primes: Vec<u32> = (2..312).filter(|n| (2..*n).all(|d| n % d != 0)).collect();
    let root = |n: u32, power: u32| {
        // the largest r with r^power <= n * 2^(32 * power)
        let (mut low, mut high) = (0u128, 1u128 << 37);
        while high - low > 1 {
            let r = (low + high) / 2;
            let fits = match power {
                2 => r * r <= u128::from(n) << 64,
                _ => r * r <= (u128::from(n) << 96) / r,
            };
            if fits {
                low = r
            } else {
                high = r
            }
        }
        low as u32
    };
    let k: Vec<u32> = primes.iter().take(64).map(|p| root(*p, 3)).collect();
    let mut h: Vec<u32> = primes.iter().take(8).map(|p| root(*p, 2)).collect();
    let mut all = data.to_vec();
    all.push(0x80);
    all.resize((data.len() + 9).next_multiple_of(64), 0);
    let length = all.len();
    all[length - 8..].copy_from_slice(&(data.len() as u64 * 8).to_be_bytes());
    for block in all.chunks_exact(64) {
        let mut w: Vec<u32> = block.chunks_exact(4).map(|b| u32::from_be_bytes([b[0], b[1], b[2], b[3]])).collect();
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w.push(w[i - 16].wrapping_add(s0).wrapping_add(w[i - 7]).wrapping_add(s1));
        }
        let mut v = h.clone();
        for i in 0..64 {
            let s1 = v[4].rotate_right(6) ^ v[4].rotate_right(11) ^ v[4].rotate_right(25);
            let one = v[7].wrapping_add(s1).wrapping_add(v[4] & v[5] ^ !v[4] & v[6]).wrapping_add(k[i]).wrapping_add(w[i]);
            let s0 = v[0].rotate_right(2) ^ v[0].rotate_right(13) ^ v[0].rotate_right(22);
            let two = s0.wrapping_add(v[0] & v[1] ^ v[0] & v[2] ^ v[1] & v[2]);
            v.rotate_right(1);
            v[4] = v[4].wrapping_add(one);
            v[0] = one.wrapping_add(two);
        }
        h.iter_mut().zip(v).for_each(|(h, v)| *h = h.wrapping_add(v));
    }
    let mut out = [0; 32];
    out.chunks_exact_mut(4).zip(h).for_each(|(o, h)| o.copy_from_slice(&h.to_be_bytes()));
    out
}

#[cfg(test)]
mod tests {
    #[test]
    fn known_ones() {
        let hex = |d: &[u8]| super::sha256(d).iter().map(|b| format!("{b:02x}")).collect::<String>();
        assert_eq!(hex(b""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
        assert_eq!(hex(b"abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
        assert_eq!(hex(&[b'a'; 1000]), "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3");
        for n in 50..70 {
            assert_eq!(super::sha256(&vec![0; n]).len(), 32);
        }
    }
}
