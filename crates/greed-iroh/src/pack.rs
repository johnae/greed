//! What goes to a device, compressed: one message is JSON that says much
//! the same as the one before, and a phone's connection may be slow.

use flate2::{Compress, Compression, FlushCompress};

/// One deflate stream, a flushed piece of it at a time.
pub struct Packer(Compress);

impl Default for Packer {
    fn default() -> Self {
        Self(Compress::new(Compression::default(), false))
    }
}

impl Packer {
    /// `bytes` compressed, all of it readable by who has the pieces before.
    pub fn pack(&mut self, mut bytes: &[u8]) -> std::io::Result<Vec<u8>> {
        let mut packed = Vec::with_capacity(bytes.len() / 4 + 64);
        loop {
            let before = self.0.total_in();
            self.0
                .compress_vec(bytes, &mut packed, FlushCompress::Sync)?;
            let taken = usize::try_from(self.0.total_in() - before).unwrap_or(bytes.len());
            bytes = &bytes[taken..];
            // Room left over means everything came out.
            if bytes.is_empty() && packed.len() < packed.capacity() {
                return Ok(packed);
            }
            packed.reserve(packed.capacity().max(1024));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::Packer;
    use flate2::{Decompress, FlushDecompress};

    #[test]
    fn what_is_packed_can_be_read_piece_by_piece() {
        let mut packer = Packer::default();
        let mut unpack = Decompress::new(false);
        let long: String = (0..20_000u32)
            .map(|n| n.wrapping_mul(2_654_435_761).to_string())
            .collect();
        for said in ["one\n", &long, "one\n"] {
            let piece = packer.pack(said.as_bytes()).unwrap();
            let mut read = Vec::with_capacity(said.len() + 64);
            unpack
                .decompress_vec(&piece, &mut read, FlushDecompress::Sync)
                .unwrap();
            assert!(read == said.as_bytes(), "{} bytes", said.len());
        }
    }
}
