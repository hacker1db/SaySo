//! The Windows app: one hidden window on the main thread that receives key presses, tray clicks and events from two worker
//! threads (microphone and speech engine), and owns all state.

mod audio;
mod engine;
mod keys;
mod paste;
mod pill;
mod store;
mod tray;

use std::cell::RefCell;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::Arc;
use std::time::{Duration, Instant};

use sayso_core::shortcut::{GestureOutput, TapGesture};
use windows::core::{w, Result, HSTRING, PCWSTR};
use windows::Win32::Foundation::*;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::CreateMutexW;
use windows::Win32::UI::HiDpi::{SetProcessDpiAwarenessContext, DPI_AWARENESS_CONTEXT_SYSTEM_AWARE};
use windows::Win32::UI::Shell::ShellExecuteW;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::settings::{Settings, Trigger};
use crate::stream::{Cleanup, Job, Stream};

const WM_EVENT: u32 = WM_APP + 1;
const WM_TRAY: u32 = WM_APP + 2;
const WM_PILL_CLICKED: u32 = WM_APP + 3;

const TIMER_HOLD: usize = 1;
const TIMER_PILL: usize = 2;
const TIMER_PASTE: usize = 3;

/// Catches a recording someone left running.
const LONGEST_DICTATION: Duration = Duration::from_secs(2 * 60 * 60);
/// A held key repeats at most this far apart. A second press after a longer gap means Windows never reported the release,
/// which happens when the screen locks.
const KEY_REPEAT_GAP: f64 = 1.1;

const WORDS_TEMPLATE: &str = "# Custom words, one per line: what SaySo hears => what it writes\r\n# say so => SaySo\r\n";

pub enum Event {
    Progress(u64),
    Ready {
        timings: String,
    },
    EngineFailed(String),
    /// The answer to a job. A job from a cancelled dictation is answered too, so the count of running jobs stays right.
    Text {
        session: u64,
        id: usize,
        text: std::result::Result<String, String>,
    },
    Audio {
        session: u64,
        samples: Vec<f32>,
    },
    AudioEnd {
        session: u64,
    },
    AudioFailed {
        session: u64,
        message: String,
        heard_audio: bool,
    },
}

/// Sends events to the main thread and wakes it.
#[derive(Clone)]
pub struct Notify {
    events: Sender<Event>,
    window: isize,
}

impl Notify {
    pub fn send(&self, event: Event) {
        if self.events.send(event).is_ok() {
            unsafe {
                let _ = PostMessageW(Some(HWND(self.window as *mut _)), WM_EVENT, WPARAM(0), LPARAM(0));
            }
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Phase {
    Idle,
    /// The key went down and the microphone is on, but it is not clear yet whether this is a dictation. If it is not, the audio
    /// is thrown away.
    Provisional,
    Listening,
    /// The user stopped. The last audio or text is still on its way.
    Finishing,
}

enum EngineState {
    Loading,
    Ready,
    Failed(String),
}

struct App {
    window: HWND,
    pill: pill::Pill,
    folder: PathBuf,
    settings: Settings,
    events: Receiver<Event>,
    microphone: Sender<audio::Command>,
    jobs: Sender<(u64, Job)>,
    /// The session whose jobs are still wanted; the engine skips older ones.
    live_session: Arc<AtomicU64>,
    engine: EngineState,
    running_jobs: usize,

    clock: Instant,
    gesture: TapGesture,
    /// When the dictation key last reported "down", while it has not reported "up".
    key_down: Option<f64>,

    phase: Phase,
    session: u64,
    stream: Stream,
    started: Instant,
    stopped: Instant,
    /// The window to paste into: the one in front when the user stopped.
    target: HWND,
    /// Waiting since then for the user to let go of Shift, Ctrl, Alt or the Windows key.
    paste_waiting: Option<Instant>,
    problem: Option<String>,
    /// The pill shows a message until then.
    notice_until: Option<Instant>,
    last_transcript: String,
}

thread_local! {
    static APP: RefCell<Option<App>> = const { RefCell::new(None) };
}

/// Runs `f` on the app. Windows can call back into the window procedure while the app is already in use; that inner call does
/// nothing, and queued events are picked up by the next one.
fn with_app<T>(f: impl FnOnce(&mut App) -> T) -> Option<T> {
    APP.with(|app| app.try_borrow_mut().ok().and_then(|mut app| app.as_mut().map(f)))
}

pub fn run() {
    if let Err(e) = start() {
        message(&format!("SaySo could not start: {e}"), MB_ICONERROR);
    }
}

fn message(text: &str, style: MESSAGEBOX_STYLE) -> MESSAGEBOX_RESULT {
    unsafe { MessageBoxW(None, &HSTRING::from(text), w!("SaySo"), style | MB_SETFOREGROUND) }
}

fn start() -> std::result::Result<(), Box<dyn std::error::Error>> {
    let _single = unsafe { CreateMutexW(None, false, w!("Local\\dev.hacker1db.sayso"))? };
    if unsafe { GetLastError() } == ERROR_ALREADY_EXISTS {
        message("SaySo is already running. Look for its icon near the clock.", MB_ICONINFORMATION);
        return Ok(());
    }
    unsafe {
        let _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_SYSTEM_AWARE);
    }
    let folder = PathBuf::from(std::env::var_os("LOCALAPPDATA").ok_or("LOCALAPPDATA is not set")?).join("SaySo");
    std::fs::create_dir_all(&folder)?;
    let runtime = std::env::current_exe()?.with_file_name("onnxruntime.dll");
    if !runtime.exists() {
        return Err("onnxruntime.dll is missing. Unzip the whole SaySo folder before you start it.".into());
    }
    let model = folder.join("model");
    if !store::installed(&model) {
        let question = format!(
            "SaySo needs its speech model once: {} MB from huggingface.co.\n\nAfter that it works offline, and your voice never leaves this PC.\n\nDownload it now?",
            store::total_bytes() / 1_000_000
        );
        if message(&question, MB_YESNO | MB_ICONQUESTION) != IDYES {
            return Ok(());
        }
    }
    let settings = Settings::parse(&std::fs::read_to_string(folder.join("settings.txt")).unwrap_or_default());

    let (window, pill) = create_windows()?;
    let (events_in, events) = channel();
    let notify = Notify { events: events_in, window: window.0 as isize };
    let (microphone, commands) = channel();
    let (jobs, job_queue) = channel();
    let live_session = Arc::new(AtomicU64::new(0));
    {
        let notify = notify.clone();
        std::thread::Builder::new().name("microphone".into()).spawn(move || audio::run(commands, notify))?;
    }
    {
        let live_session = live_session.clone();
        std::thread::Builder::new()
            .name("speech".into())
            .spawn(move || engine::run(&runtime, &model, job_queue, &live_session, &notify))?;
    }

    let now = Instant::now();
    let app = App {
        window,
        pill,
        folder,
        settings,
        events,
        microphone,
        jobs,
        live_session,
        engine: EngineState::Loading,
        running_jobs: 0,
        clock: now,
        gesture: TapGesture::new(),
        key_down: None,
        phase: Phase::Idle,
        session: 0,
        stream: Stream::new(Cleanup::default()),
        started: now,
        stopped: now,
        target: HWND::default(),
        paste_waiting: None,
        problem: None,
        notice_until: None,
        last_transcript: String::new(),
    };
    app.log(&format!("SaySo {} started", env!("CARGO_PKG_VERSION")));
    APP.with(|slot| *slot.borrow_mut() = Some(app));
    tray::add(window, "SaySo: loading");
    keys::listen(window)?;
    unsafe {
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).0 > 0 {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
    tray::remove(window);
    Ok(())
}

fn create_windows() -> Result<(HWND, pill::Pill)> {
    unsafe {
        let instance: HINSTANCE = GetModuleHandleW(None)?.into();
        let class = WNDCLASSEXW {
            cbSize: size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(window_proc),
            hInstance: instance,
            lpszClassName: w!("SaySoMain"),
            ..Default::default()
        };
        RegisterClassExW(&class);
        // An ordinary window that is never shown. A message-only window would miss Explorer's "taskbar was restarted" broadcast.
        let window = CreateWindowExW(
            WS_EX_TOOLWINDOW,
            w!("SaySoMain"),
            w!("SaySo"),
            WS_POPUP,
            0,
            0,
            0,
            0,
            None,
            None,
            Some(instance),
            None,
        )?;
        Ok((window, pill::Pill::new(instance, window)?))
    }
}

unsafe extern "system" fn window_proc(window: HWND, message: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    match message {
        WM_INPUT => {
            with_app(|app| {
                if let Some(key) = keys::decode(lparam, app.settings.trigger) {
                    app.on_key(key);
                }
            });
            // Windows frees the input data here.
            DefWindowProcW(window, message, wparam, lparam)
        }
        WM_TIMER => {
            with_app(|app| app.on_timer(wparam.0));
            LRESULT(0)
        }
        WM_EVENT => {
            with_app(App::drain_events);
            LRESULT(0)
        }
        WM_PILL_CLICKED => {
            with_app(App::cancel);
            LRESULT(0)
        }
        WM_TRAY => {
            if matches!(lparam.0 as u32, WM_RBUTTONUP | WM_LBUTTONUP) {
                tray_menu(window);
            }
            LRESULT(0)
        }
        WM_DESTROY => {
            PostQuitMessage(0);
            LRESULT(0)
        }
        _ if message == tray::taskbar_created() => {
            if let Some(tip) = with_app(|app| app.status()) {
                tray::add(window, &tip);
            }
            LRESULT(0)
        }
        _ => DefWindowProcW(window, message, wparam, lparam),
    }
}

/// Shows the menu and does what was picked. The app is not borrowed while the menu is open, so dictation keeps working.
fn tray_menu(window: HWND) {
    let Some(state) = with_app(|app| tray::State {
        status: app.status(),
        settings: app.settings.clone(),
        has_transcript: !app.last_transcript.is_empty(),
    }) else {
        return;
    };
    match tray::menu(window, &state) {
        Some(tray::Pick::CopyLast) => {
            with_app(|app| {
                if let Err(e) = paste::copy(app.window, &app.last_transcript) {
                    app.notice(&format!("Could not copy: {}", e.message()));
                }
            });
        }
        Some(tray::Pick::Change(settings)) => {
            with_app(|app| app.change_settings(settings));
        }
        Some(tray::Pick::EditWords) => {
            if let Some(path) = with_app(|app| app.words_path()) {
                if !path.exists() {
                    let _ = std::fs::write(&path, WORDS_TEMPLATE);
                }
                // The full path, so that a notepad.exe in SaySo's own folder is never the one that starts.
                let windows = std::env::var("SystemRoot").unwrap_or_else(|_| "C:\\Windows".into());
                let notepad = HSTRING::from(format!("{windows}\\System32\\notepad.exe"));
                unsafe { ShellExecuteW(None, w!("open"), &notepad, &quoted(&path), PCWSTR::null(), SW_SHOWNORMAL) };
            }
        }
        Some(tray::Pick::ToggleAutostart) => {
            if let Err(e) = tray::set_autostart(!tray::autostart()) {
                with_app(|app| app.notice(&format!("Could not change startup: {}", e.message())));
            }
        }
        Some(tray::Pick::Quit) => unsafe {
            let _ = DestroyWindow(window);
        },
        None => {}
    }
}

fn quoted(path: &Path) -> HSTRING {
    HSTRING::from(format!("\"{}\"", path.display()))
}

impl App {
    fn now(&self) -> f64 {
        self.clock.elapsed().as_secs_f64()
    }

    fn words_path(&self) -> PathBuf {
        self.folder.join("words.txt")
    }

    fn status(&self) -> String {
        match &self.engine {
            EngineState::Loading => "SaySo: loading".into(),
            EngineState::Ready => format!("SaySo: hold or double-tap {}", self.settings.trigger.title()),
            EngineState::Failed(_) => "SaySo: speech model not available".into(),
        }
    }

    /// Notes timings and errors for troubleshooting. Transcripts and keys are never written.
    fn log(&self, line: &str) {
        let path = self.folder.join("SaySo.log");
        if std::fs::metadata(&path).is_ok_and(|m| m.len() > 1_000_000) {
            let _ = std::fs::remove_file(&path);
        }
        if let Ok(mut file) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
            let _ = writeln!(file, "{:.3} {line}", self.now());
        }
    }

    fn notice(&mut self, text: &str) {
        self.log(text);
        self.pill.show(text);
        self.notice_until = Some(Instant::now() + Duration::from_secs(4));
        self.set_timer(TIMER_PILL, 250);
    }

    fn set_timer(&self, id: usize, ms: u32) {
        unsafe { SetTimer(Some(self.window), id, ms, None) };
    }

    fn stop_timer(&self, id: usize) {
        unsafe {
            let _ = KillTimer(Some(self.window), id);
        }
    }

    // Keys

    fn on_key(&mut self, key: keys::Key) {
        self.try_waiting_paste();
        let (now, active) = (self.now(), self.phase == Phase::Listening);
        if !key.trigger {
            if key.down {
                let output = self.gesture.other_input();
                self.drop_provisional();
                self.on_gesture(output);
            }
            return;
        }
        if !key.down {
            self.key_down = None;
            self.stop_timer(TIMER_HOLD);
            let output = self.gesture.trigger_up(now, active);
            self.on_gesture(output);
            self.drop_provisional(); // a tap, not a hold
            return;
        }
        // While a hold is recording, `refresh_pill` notices a missed release, so every further press is a repeat.
        let repeat = self.key_down.is_some_and(|last| self.gesture.hold_active || now - last < KEY_REPEAT_GAP);
        self.key_down = Some(now);
        // The text of the last dictation is still on its way. A new one could only throw it away.
        if repeat || self.phase == Phase::Finishing {
            return;
        }
        // One fixed code: the gesture only needs to know it is the same key each time.
        let output = self.gesture.trigger_down(now, Some(0), active);
        // Right Shift is pressed for every capital letter, so it turns the microphone on only once it is a dictation.
        let early = self.settings.trigger == Trigger::RightCtrl;
        if early && self.phase == Phase::Idle && matches!(self.engine, EngineState::Ready) {
            self.begin(Phase::Provisional);
        }
        self.on_gesture(output);
        if output == GestureOutput::None && !active {
            self.set_timer(TIMER_HOLD, (self.gesture.hold_delay * 1000.0) as u32);
        }
    }

    fn on_gesture(&mut self, output: GestureOutput) {
        match output {
            GestureOutput::Start => self.listen(),
            GestureOutput::Stop => self.finish(false),
            GestureOutput::Cancel => self.cancel(),
            GestureOutput::None => {}
        }
    }

    fn on_timer(&mut self, id: usize) {
        match id {
            TIMER_HOLD => {
                self.stop_timer(TIMER_HOLD);
                if keys::mouse_button_held() || !keys::trigger_held(self.settings.trigger) {
                    self.gesture.other_input();
                    self.drop_provisional();
                }
                let output = self.gesture.hold_check(self.now(), self.phase == Phase::Listening);
                self.on_gesture(output);
            }
            TIMER_PILL => self.refresh_pill(),
            TIMER_PASTE => self.try_waiting_paste(),
            _ => {}
        }
    }

    fn refresh_pill(&mut self) {
        if self.phase == Phase::Listening {
            let released = self.gesture.hold_active && !keys::trigger_held(self.settings.trigger);
            if released || self.started.elapsed() > LONGEST_DICTATION {
                self.gesture.reset();
                self.key_down = None;
                return self.finish(true);
            }
            let seconds = self.started.elapsed().as_secs();
            let stop = if self.gesture.hold_active { "release" } else { "tap" };
            let key = self.settings.trigger.title();
            return self.pill.show(&format!(
                "\u{25cf} {}:{:02}   {stop} {key} to finish, click to cancel",
                seconds / 60,
                seconds % 60
            ));
        }
        if self.notice_until.is_some_and(|until| Instant::now() < until) {
            return;
        }
        if self.phase != Phase::Finishing {
            self.notice_until = None;
            self.stop_timer(TIMER_PILL);
            self.pill.hide();
        }
    }

    // Dictation

    fn begin(&mut self, phase: Phase) {
        self.session += 1;
        self.live_session.store(self.session, Ordering::Relaxed);
        self.phase = phase;
        self.problem = None;
        self.started = Instant::now();
        let custom_words = std::fs::read_to_string(self.words_path()).unwrap_or_default();
        self.stream = Stream::new(Cleanup { tidy: self.settings.tidy, custom_words });
        let _ = self.microphone.send(audio::Command::Start(self.session));
    }

    /// The key press turned out to be a dictation.
    fn listen(&mut self) {
        if matches!(self.phase, Phase::Listening | Phase::Finishing) {
            return;
        }
        let not_ready = match &self.engine {
            EngineState::Ready => None,
            EngineState::Loading => Some("SaySo is still loading".to_string()),
            EngineState::Failed(reason) => Some(reason.clone()),
        };
        if let Some(reason) = not_ready {
            self.gesture.reset();
            return self.notice(&reason);
        }
        // Idle here means the microphone was not started early, or that it failed at once, which deserves another try.
        if self.phase == Phase::Idle {
            self.begin(Phase::Listening);
        }
        self.phase = Phase::Listening;
        self.paste_waiting = None;
        self.stop_timer(TIMER_PASTE);
        self.notice_until = None;
        self.refresh_pill();
        self.set_timer(TIMER_PILL, 250);
    }

    /// `automatic` means the user did not ask for the stop. The window in front may then have nothing to do with the dictation,
    /// so the text is only copied.
    fn finish(&mut self, automatic: bool) {
        if self.phase != Phase::Listening {
            return;
        }
        self.phase = Phase::Finishing;
        self.stopped = Instant::now();
        self.target = if automatic { HWND::default() } else { unsafe { GetForegroundWindow() } };
        self.pill.show("Transcribing");
        let _ = self.microphone.send(audio::Command::Stop);
    }

    fn cancel(&mut self) {
        if self.phase != Phase::Idle {
            self.abandon();
            self.gesture.reset();
        }
        self.notice_until = None;
        self.refresh_pill();
    }

    fn drop_provisional(&mut self) {
        if self.phase == Phase::Provisional {
            self.abandon();
        }
    }

    /// Throws the recording away. Events that still arrive for it carry an old session number.
    fn abandon(&mut self) {
        let _ = self.microphone.send(audio::Command::Stop);
        self.session += 1;
        self.live_session.store(self.session, Ordering::Relaxed);
        self.phase = Phase::Idle;
        self.stream = Stream::new(Cleanup::default());
    }

    fn submit(&mut self, job: Option<Job>) {
        let Some(job) = job else { return };
        if self.jobs.send((self.session, job)).is_ok() {
            self.running_jobs += 1;
        } else {
            // The speech thread is gone, so no text will ever come back.
            let reason = "The speech engine stopped. Quit SaySo and start it again.";
            self.engine = EngineState::Failed(reason.into());
            self.abandon();
            self.notice(reason);
        }
    }

    fn drain_events(&mut self) {
        while let Ok(event) = self.events.try_recv() {
            self.on_event(event);
        }
    }

    fn on_event(&mut self, event: Event) {
        match event {
            Event::Progress(done) => {
                let percent = done * 100 / store::total_bytes();
                tray::set_tip(self.window, &format!("SaySo: downloading the speech model, {percent}%"));
                if self.phase == Phase::Idle {
                    self.pill.show(&format!("Downloading the speech model: {percent}%"));
                    // On a slow line 1% takes minutes. "Ready" or an error replaces this.
                    self.notice_until = Some(Instant::now() + Duration::from_secs(600));
                    self.set_timer(TIMER_PILL, 250);
                }
            }
            Event::Ready { timings } => {
                self.log(&timings);
                self.engine = EngineState::Ready;
                tray::set_tip(self.window, &self.status());
                let key = self.settings.trigger.title();
                self.notice(&format!("SaySo is ready: hold or double-tap {key}"));
            }
            Event::EngineFailed(reason) => {
                self.notice(&reason);
                self.engine = EngineState::Failed(reason);
                tray::set_tip(self.window, &self.status());
            }
            Event::Text { session, id, text } => {
                self.running_jobs = self.running_jobs.saturating_sub(1);
                if session == self.session {
                    self.stream.result(id, text);
                    self.deliver_if_done();
                }
            }
            Event::Audio { session, samples } if session == self.session => {
                let job = self.stream.push(&samples, self.running_jobs == 0);
                self.submit(job);
            }
            Event::AudioEnd { session } if session == self.session => self.end_of_audio(),
            Event::AudioFailed { session, message, heard_audio } if session == self.session => {
                self.log(&message);
                match self.phase {
                    // Nothing was asked for yet. If this becomes a dictation, `listen` tries the microphone again.
                    Phase::Provisional => self.abandon(),
                    Phase::Listening | Phase::Finishing if heard_audio => {
                        if self.phase == Phase::Listening {
                            self.finish(true);
                        }
                        self.problem = Some(message);
                        self.end_of_audio();
                    }
                    _ => {
                        self.abandon();
                        self.notice(&message);
                    }
                }
            }
            Event::Audio { .. } | Event::AudioEnd { .. } | Event::AudioFailed { .. } => {}
        }
    }

    fn end_of_audio(&mut self) {
        let job = self.stream.finish();
        self.submit(job);
        self.deliver_if_done();
    }

    fn deliver_if_done(&mut self) {
        if self.phase != Phase::Finishing {
            return;
        }
        let Some((text, error)) = self.stream.transcript() else { return };
        self.phase = Phase::Idle;
        self.log(&format!(
            "dictation {:.1} s, text {} ms after stop",
            (self.stopped - self.started).as_secs_f64(),
            self.stopped.elapsed().as_millis()
        ));
        let problem = error.or(self.problem.take());
        if text.is_empty() {
            let reason = problem.unwrap_or_else(|| "SaySo heard no words".into());
            return self.notice(&reason);
        }
        self.last_transcript = text;
        if let Err(e) = paste::copy(self.window, &self.last_transcript) {
            return self.notice(&format!("Could not copy the text: {}. Use Copy last transcript in the menu.", e.message()));
        }
        match problem {
            Some(problem) => self.notice(&format!("Part of the text is missing: {problem}")),
            None => self.refresh_pill(),
        }
        self.paste_waiting = Some(Instant::now());
        self.try_waiting_paste();
    }

    /// Pastes once no modifier key is held, which would turn Ctrl+V into something else. The text is already on the clipboard,
    /// so when pasting is not safe the user can still do it.
    fn try_waiting_paste(&mut self) {
        let Some(since) = self.paste_waiting else { return };
        let in_front = unsafe { GetForegroundWindow() };
        let obstacle = if in_front != self.target || in_front.is_invalid() || in_front == self.window {
            Some("The text is copied. Press Ctrl+V to paste it.")
        } else if paste::blocked_by_elevation(in_front) {
            Some("That app runs as administrator. Press Ctrl+V to paste.")
        } else if since.elapsed() > Duration::from_secs(5) {
            Some("Press Ctrl+V to paste.")
        } else if keys::modifier_held() {
            return self.set_timer(TIMER_PASTE, 50); // a key release usually gets here first
        } else {
            None
        };
        self.paste_waiting = None;
        self.stop_timer(TIMER_PASTE);
        match obstacle {
            Some(text) => self.notice(text),
            None if !paste::press_ctrl_v() => self.notice("Press Ctrl+V to paste."),
            None => {}
        }
    }

    fn change_settings(&mut self, settings: Settings) {
        self.settings = settings;
        self.gesture.reset();
        self.key_down = None;
        if let Err(e) = std::fs::write(self.folder.join("settings.txt"), self.settings.to_text()) {
            self.notice(&format!("Could not save the settings: {e}"));
        }
        tray::set_tip(self.window, &self.status());
    }
}
