//! Settings, kept in a small `name=value` text file.

/// The key that starts and stops dictation.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Trigger {
    #[default]
    RightCtrl,
    /// For laptops without a right Ctrl key.
    RightShift,
}

impl Trigger {
    pub fn title(self) -> &'static str {
        match self {
            Trigger::RightCtrl => "Right Ctrl",
            Trigger::RightShift => "Right Shift",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Settings {
    pub trigger: Trigger,
    pub tidy: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Settings { trigger: Trigger::default(), tidy: true }
    }
}

impl Settings {
    /// Reads the file's text. Anything missing or unknown keeps its default.
    pub fn parse(text: &str) -> Settings {
        let mut out = Settings::default();
        for (name, value) in text.lines().filter_map(|l| l.split_once('=')) {
            match (name.trim(), value.trim()) {
                ("key", "right-shift") => out.trigger = Trigger::RightShift,
                ("cleanup", "off") => out.tidy = false,
                _ => {}
            }
        }
        out
    }

    pub fn to_text(&self) -> String {
        let key = match self.trigger {
            Trigger::RightCtrl => "right-ctrl",
            Trigger::RightShift => "right-shift",
        };
        format!("key={key}\ncleanup={}\n", if self.tidy { "tidy" } else { "off" })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trips() {
        for trigger in [Trigger::RightCtrl, Trigger::RightShift] {
            for tidy in [true, false] {
                let s = Settings { trigger, tidy };
                assert_eq!(Settings::parse(&s.to_text()), s);
            }
        }
    }

    #[test]
    fn junk_keeps_the_defaults() {
        assert_eq!(Settings::parse("key=banana\r\n\0\ncleanup\n"), Settings::default());
    }
}
