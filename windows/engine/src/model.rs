//! The exact files SaySo runs: Phonon-2 converted to ONNX, and Microsoft's ONNX Runtime.
//!
//! Fermion Research publishes Phonon-2 only in Apple formats, so the ONNX files come from a third party. The commit and every
//! hash are pinned: a changed file is rejected, whoever changed it.

/// Commit of huggingface.co/Avifenesh/Phonon-2-ONNX.
pub const REVISION: &str = "17ac254c838e29d59e92df13c1be3c0221f8f4ed";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ModelFile {
    pub name: &'static str,
    pub bytes: u64,
    pub sha256: &'static str,
}

impl ModelFile {
    pub fn url(&self) -> String {
        format!("https://huggingface.co/Avifenesh/Phonon-2-ONNX/resolve/{REVISION}/{}", self.name)
    }
}

/// The two encoders small enough for a laptop.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Encoder {
    /// 8-bit weights. Its author measured the same tokens as the original on 72 of 82 clips.
    Int8,
    /// The original weights, bit for bit, in a layout ONNX Runtime can run.
    Exact,
}

impl Encoder {
    pub const ALL: [Encoder; 2] = [Encoder::Int8, Encoder::Exact];

    pub fn name(self) -> &'static str {
        match self {
            Encoder::Int8 => "int8",
            Encoder::Exact => "exact",
        }
    }

    pub fn file(self) -> &'static str {
        match self {
            Encoder::Int8 => "encoder-model.int8.onnx",
            Encoder::Exact => "encoder-model.exact4x2.onnx",
        }
    }

    /// Everything to download for this encoder. NOTICE carries the attribution the CC-BY-4.0 licence asks for.
    pub fn files(self) -> [ModelFile; 5] {
        let encoder = match self {
            Encoder::Int8 => ModelFile {
                name: self.file(),
                bytes: 614_486_780,
                sha256: "3c100e38ca2e70623c928ab5c5414c62848603ea3d943a7f2e1c3ce1d92fc04b",
            },
            Encoder::Exact => ModelFile {
                name: self.file(),
                bytes: 662_190_977,
                sha256: "abfdefaa1c74d6d3ca367a7ed358732a6140fb26a312b650ee57e46f1a9849ec",
            },
        };
        [
            encoder,
            ModelFile {
                name: "decoder_joint-model.onnx",
                bytes: 72_518_934,
                sha256: "420125e0e13596692320c35ef648eee9bf4583718c7896c8732ebf6f50b9ca0d",
            },
            ModelFile {
                name: "preprocessor-model.onnx",
                bytes: 1_193_996,
                sha256: "8184d564f7d34d1daf04e4b35a0222fb72c54668b38dcd2b8ddda3517676614b",
            },
            ModelFile {
                name: "vocab.txt",
                bytes: 93_939,
                sha256: "d58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d",
            },
            ModelFile {
                name: "NOTICE",
                bytes: 3_306,
                sha256: "8d9d079319a53da70cda7589f597f0c5b2fce8ad61b6ef7ec67d59a0bbbffdad",
            },
        ]
    }
}
