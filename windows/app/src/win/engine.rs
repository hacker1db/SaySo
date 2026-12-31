//! The speech thread: downloads the model if needed, loads it once, then answers jobs until SaySo quits.

use std::cell::Cell;
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::Receiver;

use sayso_engine::Phonon;

use super::{store, Event, Notify};
use crate::stream::Job;

/// Half the logical processors, which is the number of real cores on most PCs, and at most 4. On a 2-core server with 4 logical
/// processors, 4 threads were no faster than 2.
fn threads() -> usize {
    std::thread::available_parallelism().map_or(2, |n| (n.get() / 2).clamp(1, 4))
}

pub fn run(runtime: &Path, folder: &Path, jobs: Receiver<(u64, Job)>, live_session: &AtomicU64, notify: &Notify) {
    let (mut phonon, _locks) = match load(runtime, folder, notify) {
        Ok(loaded) => loaded,
        Err(reason) => return notify.send(Event::EngineFailed(reason)),
    };
    notify.send(Event::Ready);
    while let Ok((session, job)) = jobs.recv() {
        let text = if session < live_session.load(Ordering::Relaxed) {
            Err("cancelled".into())
        } else {
            phonon.transcribe(&job.audio).map(|(text, _)| text).map_err(|e| e.to_string())
        };
        notify.send(Event::Text { session, id: job.id, text });
    }
}

fn load(runtime: &Path, folder: &Path, notify: &Notify) -> Result<(Phonon, store::Locks), String> {
    if !store::installed(folder) {
        let shown = Cell::new(u64::MAX);
        store::download(folder, &|done| {
            let percent = done * 100 / store::total_bytes();
            if shown.replace(percent) != percent {
                notify.send(Event::Progress(done));
            }
        })?;
    }
    let locks = store::lock_and_verify(folder)?;
    let mut phonon = Phonon::load(runtime, folder, threads()).map_err(|e| format!("The speech model did not load: {e}"))?;
    // The first run sets up buffers. Doing it now keeps that out of the first dictation.
    phonon.transcribe(&[0.0; sayso_engine::SAMPLE_RATE]).map_err(|e| format!("The speech model does not work: {e}"))?;
    Ok((phonon, locks))
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;
    use std::sync::mpsc::channel;
    use std::sync::Arc;
    use std::time::{Duration, Instant};

    use sayso_engine::{wav, SAMPLE_RATE};

    use super::*;
    use crate::stream::{Cleanup, Stream};

    /// Plays a clip at the speed of speech through the real engine thread and measures the wait after the user stops.
    /// SAYSO_TEST_DIR holds `onnxruntime.dll`, `model` and `typical.wav`.
    #[test]
    #[ignore = "needs the 690 MB model"]
    fn dictation_end_to_end() {
        let dir = PathBuf::from(std::env::var_os("SAYSO_TEST_DIR").expect("SAYSO_TEST_DIR"));
        let clip = wav::parse(&std::fs::read(dir.join("typical.wav")).unwrap()).unwrap();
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
            Event::Ready => println!("Ready after {} ms", started.elapsed().as_millis()),
            Event::EngineFailed(e) => panic!("{e}"),
            _ => panic!("unexpected event"),
        }
        assert!(std::fs::OpenOptions::new().write(true).open(dir.join("model/vocab.txt")).is_err(), "model files must be locked");

        for (name, quiet_ms) in [("stop at once", 0), ("stop after 1.2 s of quiet", 1200)] {
            // The room is quiet for a moment before the first word and, in the second case, after the last one.
            let mut audio = vec![0.0; SAMPLE_RATE / 5];
            let last_word = clip.iter().rposition(|s| s.abs() > 0.01).unwrap();
            audio.extend(&clip[..last_word]);
            audio.extend(vec![0.0; SAMPLE_RATE * quiet_ms / 1000]);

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
            if let Some(job) = stream.finish() {
                jobs.send((1, job)).unwrap();
            }
            let (text, error) = loop {
                if let Some(done) = stream.transcript() {
                    break done;
                }
                let Event::Text { id, text, .. } = events.recv().unwrap() else { panic!("unexpected event") };
                stream.result(id, text);
            };
            println!("{name}: text {:.1} ms after stop", stopped.elapsed().as_secs_f64() * 1000.0);
            assert_eq!(error, None);
            let expected = "Can you send the project update to the design team today? I also want to review the Budget before the meeting on Thursday";
            assert_eq!(text.trim_end_matches('.'), expected);
        }
    }
}
