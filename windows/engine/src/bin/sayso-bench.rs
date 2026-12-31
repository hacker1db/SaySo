//! Times the speech engine on real files, and lists the pinned model files for download scripts.
//!
//!   sayso-bench files [int8|exact]
//!   sayso-bench run <onnxruntime.dll> <model folder> <int8|exact> <threads> <runs> <clip.wav>...

use std::path::Path;
use std::time::Instant;

use sayso_engine::{model::Encoder, wav, Error, Phonon, Timings, SAMPLE_RATE};

const USAGE: &str = "usage: sayso-bench files <int8|exact>
       sayso-bench run <onnxruntime.dll> <model folder> <int8|exact> <threads> <runs> <clip.wav>...";

fn main() -> Result<(), Error> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    match args[..] {
        ["files", encoder] => {
            for file in parse_encoder(encoder)?.files() {
                println!("{} {} {} {}", file.sha256, file.bytes, file.name, file.url());
            }
            Ok(())
        }
        ["run", runtime, folder, encoder, threads, runs, ref clips @ ..] if !clips.is_empty() => {
            run(Path::new(runtime), Path::new(folder), parse_encoder(encoder)?, threads.parse()?, runs.parse()?, clips)
        }
        _ => Err(USAGE.into()),
    }
}

fn parse_encoder(name: &str) -> Result<Encoder, Error> {
    Encoder::ALL.into_iter().find(|e| e.name() == name).ok_or_else(|| USAGE.into())
}

fn run(runtime: &Path, folder: &Path, encoder: Encoder, threads: usize, runs: usize, clips: &[&str]) -> Result<(), Error> {
    if runs == 0 {
        return Err(USAGE.into());
    }
    let started = Instant::now();
    let mut phonon = Phonon::load(runtime, folder, encoder, threads)?;
    println!("## {} encoder, {threads} thread(s), {runs} runs\n", encoder.name());
    println!("Model load: {:.0} ms\n", ms(started.elapsed()));
    println!("| Clip | Audio s | First ms | Median ms | p95 ms | Features | Encoder | Decoder | Real-time factor |");
    println!("|---|---:|---:|---:|---:|---:|---:|---:|---:|");
    let mut texts = Vec::new();
    for clip in clips {
        let samples = wav::parse(&std::fs::read(clip)?).map_err(|e| format!("{clip}: {e}"))?;
        let seconds = samples.len() as f64 / SAMPLE_RATE as f64;
        let (text, first) = phonon.transcribe(&samples)?;
        let mut all: Vec<Timings> = Vec::with_capacity(runs);
        for _ in 0..runs {
            let (again, timings) = phonon.transcribe(&samples)?;
            if again != text {
                return Err(format!("{clip}: two runs gave different text").into());
            }
            all.push(timings);
        }
        all.sort_by_key(Timings::total);
        let (median, p95) = (all[runs / 2], all[((runs * 95).div_ceil(100)).max(1) - 1]);
        let name = Path::new(clip).file_stem().unwrap_or_default().to_string_lossy().into_owned();
        println!(
            "| {name} | {seconds:.1} | {:.0} | {:.0} | {:.0} | {:.1} | {:.0} | {:.0} | {:.3} |",
            ms(first.total()),
            ms(median.total()),
            ms(p95.total()),
            ms(median.features),
            ms(median.encoder),
            ms(median.decoder),
            median.total().as_secs_f64() / seconds
        );
        texts.push((name, text));
    }
    println!();
    for (name, text) in texts {
        println!("- {name}: {text}");
    }
    println!();
    Ok(())
}

fn ms(d: std::time::Duration) -> f64 {
    d.as_secs_f64() * 1000.0
}
