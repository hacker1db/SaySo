//! The speech thread: downloads the model if needed, loads it once, then answers jobs until SaySo quits.

use std::cell::Cell;
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::Receiver;
use std::time::Instant;

use sayso_engine::Phonon;

use super::{store, Event, Notify};
use crate::stream::Job;

/// Half the logical processors, which is the number of real cores on most PCs, and at most 4. On a 2-core server with 4 logical
/// processors, 4 threads were no faster than 2.
fn threads() -> usize {
    std::thread::available_parallelism().map_or(2, |n| (n.get() / 2).clamp(1, 4))
}

pub fn run(runtime: &Path, folder: &Path, jobs: Receiver<(u64, Job)>, live_session: &AtomicU64, notify: &Notify) {
    let (mut phonon, _locks, timings) = match load(runtime, folder, notify) {
        Ok(loaded) => loaded,
        Err(reason) => return notify.send(Event::EngineFailed(reason)),
    };
    notify.send(Event::Ready { timings });
    while let Ok((session, job)) = jobs.recv() {
        let text = if session < live_session.load(Ordering::Relaxed) {
            Err("cancelled".into())
        } else {
            phonon.transcribe(&job.audio).map(|(text, _)| text).map_err(|e| e.to_string())
        };
        notify.send(Event::Text { session, id: job.id, text });
    }
}

fn load(runtime: &Path, folder: &Path, notify: &Notify) -> Result<(Phonon, store::Locks, String), String> {
    if !store::installed(folder) {
        let shown = Cell::new(u64::MAX);
        store::download(folder, &|done| {
            let percent = done * 100 / store::total_bytes();
            if shown.replace(percent) != percent {
                notify.send(Event::Progress(done));
            }
        })?;
    }
    let started = Instant::now();
    let locks = store::lock_and_verify(runtime, folder)?;
    let checked = started.elapsed().as_millis();
    let mut phonon = Phonon::load(runtime, folder, threads()).map_err(|e| format!("The speech model did not load: {e}"))?;
    let loaded = started.elapsed().as_millis();
    // The first run sets up buffers. Doing it now keeps that out of the first dictation.
    phonon.transcribe(&[0.0; sayso_engine::SAMPLE_RATE]).map_err(|e| format!("The speech model does not work: {e}"))?;
    let timings = format!(
        "VNNI {}, check {checked} ms, load {} ms, first run {} ms",
        sayso_engine::has_vnni(),
        loaded - checked,
        started.elapsed().as_millis() - loaded
    );
    Ok((phonon, locks, timings))
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;
    use std::sync::mpsc::channel;
    use std::sync::Arc;
    use std::time::Duration;

    use sayso_engine::{wav, SAMPLE_RATE};

    use super::*;
    use crate::stream::{Cleanup, Stream};

    /// Plays a clip at the speed of speech through the real engine thread and measures the wait after the user stops.
    /// SAYSO_TEST_DIR holds `onnxruntime.dll`, `model` and the clips.
    #[test]
    #[ignore = "needs the 690 MB model"]
    fn dictation_end_to_end() {
        let dir = PathBuf::from(std::env::var_os("SAYSO_TEST_DIR").expect("SAYSO_TEST_DIR"));
        let (events_in, events) = channel();
        let (jobs, queue) = channel();
        let live = Arc::new(AtomicU64::new(1));
        let notify = Notify { events: events_in, window: 0 };
        let started = Instant::now();
        {
            let (dir, live) = (dir.clone(), live.clone());
            std::thread::spawn(move || run(&dir.join("onnxruntime.dll"), &dir.join("model"), queue, &live, &notify));
        }
        match events.recv().unwrap() {
            Event::Ready { timings } => println!("Ready after {} ms: {timings}", started.elapsed().as_millis()),
            Event::EngineFailed(e) => panic!("{e}"),
            _ => panic!("unexpected event"),
        }
        assert!(std::fs::OpenOptions::new().write(true).open(dir.join("model/vocab.txt")).is_err(), "model files must be locked");

        // The medium clip is long enough to be cut into two pieces.
        for (name, quiet_ms) in [("typical", 0), ("typical", 1200), ("medium", 0)] {
            let clip = wav::parse(&std::fs::read(dir.join(format!("{name}.wav"))).unwrap()).unwrap();
            let last_word = clip.iter().rposition(|s| s.abs() > 0.01).unwrap();
            let mut audio = vec![0.0; SAMPLE_RATE / 5];
            audio.extend(&clip[..last_word]);
            audio.extend(vec![0.0; SAMPLE_RATE * quiet_ms / 1000]);
            // A quiet room, not digital silence.
            let mut noise = 1u32;
            for sample in &mut audio {
                noise = noise.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                *sample += (noise as f32 / u32::MAX as f32 - 0.5) * 0.002;
            }

            let mut stream = Stream::new(Cleanup { tidy: true, custom_words: "budget => Budget".into() });
            let mut running = 0;
            let clock = Instant::now();
            for (i, packet) in audio.chunks(SAMPLE_RATE / 100).enumerate() {
                std::thread::sleep(Duration::from_millis(10 * i as u64).saturating_sub(clock.elapsed()));
                while let Ok(Event::Text { id, text, .. }) = events.try_recv() {
                    running -= 1;
                    stream.result(id, text);
                }
                if let Some(job) = stream.push(packet, running == 0) {
                    running += 1;
                    jobs.send((1, job)).unwrap();
                }
            }
            let stopped = Instant::now();
            let last_job = stream.finish();
            assert_eq!(last_job.is_none(), quiet_ms > 0, "after a pause the guess must be used, and only then");
            if let Some(job) = last_job {
                jobs.send((1, job)).unwrap();
            }
            let (text, error) = loop {
                if let Some(done) = stream.transcript() {
                    break done;
                }
                let Event::Text { id, text, .. } = events.recv().unwrap() else { panic!("unexpected event") };
                stream.result(id, text);
            };
            println!("{name}, {quiet_ms} ms of quiet: text {:.1} ms after stop", stopped.elapsed().as_secs_f64() * 1000.0);
            assert_eq!(error, None);
            let expected = std::fs::read_to_string(dir.join(format!("{name}.txt"))).unwrap().replace("budget", "Budget");
            assert_eq!(text.trim_end_matches('.'), expected.trim_end_matches('.'));
        }
    }
}
