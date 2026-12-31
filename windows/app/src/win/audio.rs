//! Records the default microphone with WASAPI on its own thread.
//!
//! The device is opened ahead of time but not started, so Windows shows the microphone as in use only while SaySo records, and
//! a recording starts without the cost of opening the device.

use std::sync::mpsc::{Receiver, TryRecvError};
use std::time::{Duration, Instant};

use windows::core::{Result, HSTRING, PCWSTR};
use windows::Win32::Foundation::{CloseHandle, HANDLE};
use windows::Win32::Media::Audio::*;
use windows::Win32::System::Com::{CoCreateInstance, CoInitializeEx, CoTaskMemFree, CLSCTX_ALL, COINIT_MULTITHREADED};
use windows::Win32::System::Threading::{CreateEventW, WaitForSingleObject};

use super::{Event, Notify};

pub enum Command {
    /// Record until `Stop`. Every event carries this session number, so events from a cancelled recording can be ignored.
    Start(u64),
    Stop,
}

/// A microphone that sends nothing for this long has failed.
const SILENT_DEVICE: Duration = Duration::from_secs(3);
const WAVE_FORMAT_IEEE_FLOAT: u16 = 3;

pub fn run(commands: Receiver<Command>, notify: Notify) {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
    }
    // No microphone yet is fine: opening is tried again when a recording starts.
    let mut device = unsafe { Device::open().ok() };
    while let Ok(command) = commands.recv() {
        let Command::Start(session) = command else { continue };
        // The first try can fail on a device that was unplugged or changed since it was opened. A fresh one gets a second try.
        let mut outcome = unsafe { record(&mut device, session, &commands, &notify) };
        if let Err(Failure { heard_audio: false, stopped: false, .. }) = outcome {
            device = None;
            outcome = unsafe { record(&mut device, session, &commands, &notify) };
        }
        match outcome {
            Ok(()) => notify.send(Event::AudioEnd { session }),
            Err(failure) => {
                device = None;
                notify.send(Event::AudioFailed { session, message: failure.message, heard_audio: failure.heard_audio });
                // The Stop for this recording may still come; `recv` above skips it.
            }
        }
    }
}

struct Failure {
    message: String,
    heard_audio: bool,
    stopped: bool,
}

unsafe fn record(
    slot: &mut Option<Device>,
    session: u64,
    commands: &Receiver<Command>,
    notify: &Notify,
) -> std::result::Result<(), Failure> {
    let (mut heard_audio, mut stopped) = (false, false);
    let mut attempt = || -> Result<bool> {
        if !slot.as_ref().is_some_and(Device::is_current) {
            *slot = None;
            *slot = Some(Device::open()?);
        }
        let Some(device) = slot.as_ref() else { return Ok(false) };
        device.client.Start()?;
        let mut last_audio = Instant::now();
        let outcome = loop {
            WaitForSingleObject(device.ready, 100);
            match device.read() {
                Ok(samples) if samples.is_empty() => {}
                Ok(samples) => {
                    heard_audio = true;
                    last_audio = Instant::now();
                    notify.send(Event::Audio { session, samples });
                }
                Err(e) => break Err(e),
            }
            match commands.try_recv() {
                Err(TryRecvError::Empty) => {}
                Ok(Command::Start(_)) => {} // cannot happen: a new recording always follows a Stop
                Ok(Command::Stop) | Err(TryRecvError::Disconnected) => {
                    stopped = true;
                    break Ok(true);
                }
            }
            if last_audio.elapsed() > SILENT_DEVICE {
                break Ok(false);
            }
        };
        let _ = device.client.Stop();
        if outcome.is_ok() {
            let samples = device.read()?; // what was recorded since the last packet
            if !samples.is_empty() {
                notify.send(Event::Audio { session, samples });
            }
            device.client.Reset()?;
        }
        outcome
    };
    let outcome = attempt();
    match outcome {
        // The recording is complete, even if the device failed while it was being closed.
        _ if stopped => Ok(()),
        Ok(_) => Err(Failure { message: "The microphone sends no audio.".into(), heard_audio, stopped }),
        Err(e) => Err(Failure { message: format!("The microphone could not be used: {}", e.message()), heard_audio, stopped }),
    }
}

struct Device {
    id: HSTRING,
    client: IAudioClient,
    capture: IAudioCaptureClient,
    ready: HANDLE,
}

impl Device {
    unsafe fn open() -> Result<Device> {
        let endpoint = default_endpoint()?;
        let client: IAudioClient = endpoint.Activate(CLSCTX_ALL, None)?;
        let format = WAVEFORMATEX {
            wFormatTag: WAVE_FORMAT_IEEE_FLOAT,
            nChannels: 1,
            nSamplesPerSec: 16_000,
            nAvgBytesPerSec: 64_000,
            nBlockAlign: 4,
            wBitsPerSample: 32,
            cbSize: 0,
        };
        // Windows converts whatever the microphone delivers to the model's format: 16 kHz, one channel.
        let flags =
            AUDCLNT_STREAMFLAGS_EVENTCALLBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
        let buffer = 2_000_000; // 200 ms in 100 ns units, so a busy moment loses no audio
        client.Initialize(AUDCLNT_SHAREMODE_SHARED, flags, buffer, 0, &format, None)?;
        let capture = client.GetService()?;
        let ready = CreateEventW(None, false, false, PCWSTR::null())?;
        let device = Device { id: endpoint_id(&endpoint)?, client, capture, ready };
        device.client.SetEventHandle(device.ready)?;
        Ok(device)
    }

    /// Whether this is still the default microphone.
    fn is_current(&self) -> bool {
        unsafe { default_endpoint().and_then(|e| endpoint_id(&e)).is_ok_and(|id| id == self.id) }
    }

    /// Everything recorded and not read yet.
    unsafe fn read(&self) -> Result<Vec<f32>> {
        let mut out = Vec::new();
        while self.capture.GetNextPacketSize()? > 0 {
            let (mut data, mut frames, mut flags) = (std::ptr::null_mut(), 0u32, 0u32);
            self.capture.GetBuffer(&mut data, &mut frames, &mut flags, None, None)?;
            if flags & AUDCLNT_BUFFERFLAGS_SILENT.0 as u32 != 0 || data.is_null() {
                out.resize(out.len() + frames as usize, 0.0);
            } else {
                // SAFETY: WASAPI returned `frames` frames of the format above: one 4-byte aligned f32 each.
                out.extend_from_slice(std::slice::from_raw_parts(data.cast::<f32>(), frames as usize));
            }
            self.capture.ReleaseBuffer(frames)?;
        }
        Ok(out)
    }
}

impl Drop for Device {
    fn drop(&mut self) {
        unsafe {
            let _ = CloseHandle(self.ready);
        }
    }
}

unsafe fn default_endpoint() -> Result<IMMDevice> {
    let devices: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
    devices.GetDefaultAudioEndpoint(eCapture, eConsole)
}

unsafe fn endpoint_id(endpoint: &IMMDevice) -> Result<HSTRING> {
    let raw = endpoint.GetId()?;
    let id = raw.to_hstring();
    CoTaskMemFree(Some(raw.0 as *const _));
    Ok(id)
}
