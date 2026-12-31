//! Pure helpers for the Azure AI Foundry engine: resource/deployment validation,
//! URL allowlist, PCM16/WAV/multipart/base64 encoding, and a minimal RFC 8259 JSON
//! parser/encoder (stdlib-only, zero external crates).

use std::collections::BTreeMap;

use crate::unicode::is_foundation_trim_ws;

#[repr(u8)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum FoundryProto {
    MaiRealtime = 0,
    SpeechFast = 1,
    OpenAIAudio = 2,
}

impl FoundryProto {
    pub fn from_u8(v: u8) -> Option<Self> {
        match v {
            0 => Some(Self::MaiRealtime),
            1 => Some(Self::SpeechFast),
            2 => Some(Self::OpenAIAudio),
            _ => None,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Deployment {
    pub name: String,
    pub model_name: String,
    pub model_version: String,
    pub format: String,
    pub proto: FoundryProto,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RealtimeEvent {
    SessionCreated,
    SessionUpdated,
    BufferCommitted,
    Delta(String),
    Intermediate(String),
    Completed(String),
    Failed(String),
    Ignored(String),
}

pub fn is_streaming_model(model: &str) -> bool {
    model.to_lowercase().contains("streaming")
}

pub fn protocol_for_deployment(model_name: &str) -> FoundryProto {
    let m = model_name.to_lowercase();
    if m.contains("mai-transcribe") || m.starts_with("mai-") {
        if is_streaming_model(&m) {
            FoundryProto::MaiRealtime
        } else {
            FoundryProto::SpeechFast
        }
    } else {
        FoundryProto::OpenAIAudio
    }
}

/// Validates an Azure deployment name (`[A-Za-z0-9._-]`, 1–64 chars, no path traversal).
pub fn deployment_name(input: &str) -> Option<String> {
    let s = input.trim();
    if s.is_empty()
        || s.len() > 64
        || s == "."
        || s == ".."
        || s.contains("..")
        || !s
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
    {
        return None;
    }
    Some(s.to_string())
}

/// Whether `host` has a single non-empty DNS label before `suffix`.
pub fn has_non_empty_subdomain(host: &str, suffix: &str) -> bool {
    let Some(label) = host.strip_suffix(suffix) else {
        return false;
    };
    !label.is_empty() && !label.contains('.')
}

/// Pure URL allowlist used by `AzureGate.allows(_:)`.
pub fn is_allowed_azure_url(scheme: &str, host: &str, path: &str) -> bool {
    let scheme_l = scheme.to_ascii_lowercase();
    let host_l = host.to_ascii_lowercase();
    match scheme_l.as_str() {
        "https" => {
            host_l == "management.azure.com"
                || has_non_empty_subdomain(&host_l, ".cognitiveservices.azure.com")
                || has_non_empty_subdomain(&host_l, ".openai.azure.com")
        }
        "wss" => {
            has_non_empty_subdomain(&host_l, ".services.ai.azure.com")
                && path == "/mai/v1/realtime"
        }
        _ => false,
    }
}

pub fn is_stt_deployment(model_name: &str, capabilities: &[(String, String)]) -> bool {
    const STT_KEYS: &[&str] = &[
        "audiotranscription",
        "audio_transcription",
        "speechtotext",
        "speech_to_text",
        "transcription",
    ];
    for (k, v) in capabilities {
        let kl = k.to_lowercase();
        if STT_KEYS.contains(&kl.as_str()) && v.eq_ignore_ascii_case("true") {
            return true;
        }
    }
    let m = model_name.to_lowercase();
    m.contains("whisper")
        || m.contains("transcribe")
        || m.contains("speech-to-text")
        || m.contains("speech2text")
}

/// Accepts a resource name or any of its endpoint URLs and returns the validated resource name (lowercased).
pub fn resource_name(input: &str) -> Option<String> {
    let mut s = input.trim().to_lowercase();
    if let Some(pos) = s.find("://") {
        s = s[pos + 3..].to_string();
    }
    if let Some(slash) = s.find('/') {
        s.truncate(slash);
    }
    if let Some(colon) = s.find(':') {
        s.truncate(colon);
    }
    const SUFFIXES: &[&str] = &[
        ".cognitiveservices.azure.com",
        ".services.ai.azure.com",
        ".openai.azure.com",
        ".api.cognitive.microsoft.com",
    ];
    for suffix in SUFFIXES {
        if let Some(stripped) = s.strip_suffix(suffix) {
            s = stripped.to_string();
            break;
        }
    }
    if s.len() < 2
        || s.len() > 64
        || s.starts_with('-')
        || s.ends_with('-')
        || !s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
    {
        return None;
    }
    Some(s)
}

/// 16 kHz mono float samples as raw 16-bit little-endian PCM bytes.
pub fn pcm16(samples: &[f32]) -> Vec<u8> {
    let mut out = Vec::with_capacity(samples.len() * 2);
    for &s in samples {
        let v = (s.clamp(-1.0, 1.0) * (i16::MAX as f32)) as i16;
        out.extend_from_slice(&v.to_le_bytes());
    }
    out
}

/// 16 kHz mono float samples as a 16-bit PCM WAV file.
pub fn wav(samples: &[f32], sample_rate: u32) -> Vec<u8> {
    let pcm = pcm16(samples);
    let mut d = Vec::with_capacity(44 + pcm.len());
    d.extend_from_slice(b"RIFF");
    d.extend_from_slice(&((36 + pcm.len()) as u32).to_le_bytes());
    d.extend_from_slice(b"WAVE");
    d.extend_from_slice(b"fmt ");
    d.extend_from_slice(&16u32.to_le_bytes());
    d.extend_from_slice(&1u16.to_le_bytes());
    d.extend_from_slice(&1u16.to_le_bytes());
    d.extend_from_slice(&sample_rate.to_le_bytes());
    d.extend_from_slice(&(sample_rate * 2).to_le_bytes());
    d.extend_from_slice(&2u16.to_le_bytes());
    d.extend_from_slice(&16u16.to_le_bytes());
    d.extend_from_slice(b"data");
    d.extend_from_slice(&(pcm.len() as u32).to_le_bytes());
    d.extend_from_slice(&pcm);
    d
}

pub fn multipart(wav_bytes: &[u8], def_bytes: &[u8], boundary: &str) -> Vec<u8> {
    let mut d = Vec::with_capacity(wav_bytes.len() + def_bytes.len() + 256);
    let push_line = |buf: &mut Vec<u8>, s: &str| {
        buf.extend_from_slice(s.as_bytes());
        buf.extend_from_slice(b"\r\n");
    };
    push_line(&mut d, &format!("--{boundary}"));
    push_line(
        &mut d,
        "Content-Disposition: form-data; name=\"audio\"; filename=\"audio.wav\"",
    );
    push_line(&mut d, "Content-Type: audio/wav");
    push_line(&mut d, "");
    d.extend_from_slice(wav_bytes);
    push_line(&mut d, "");
    push_line(&mut d, &format!("--{boundary}"));
    push_line(&mut d, "Content-Disposition: form-data; name=\"definition\"");
    push_line(&mut d, "Content-Type: application/json");
    push_line(&mut d, "");
    d.extend_from_slice(def_bytes);
    push_line(&mut d, "");
    push_line(&mut d, &format!("--{boundary}--"));
    d
}

pub fn openai_multipart(wav_bytes: &[u8], language: Option<&str>, boundary: &str) -> Vec<u8> {
    let mut d = Vec::with_capacity(wav_bytes.len() + 256);
    let push_line = |buf: &mut Vec<u8>, s: &str| {
        buf.extend_from_slice(s.as_bytes());
        buf.extend_from_slice(b"\r\n");
    };
    push_line(&mut d, &format!("--{boundary}"));
    push_line(
        &mut d,
        "Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"",
    );
    push_line(&mut d, "Content-Type: audio/wav");
    push_line(&mut d, "");
    d.extend_from_slice(wav_bytes);
    push_line(&mut d, "");
    push_line(&mut d, &format!("--{boundary}"));
    push_line(
        &mut d,
        "Content-Disposition: form-data; name=\"response_format\"",
    );
    push_line(&mut d, "");
    push_line(&mut d, "json");
    if let Some(lang) = language {
        if !lang.is_empty() {
            push_line(&mut d, &format!("--{boundary}"));
            push_line(&mut d, "Content-Disposition: form-data; name=\"language\"");
            push_line(&mut d, "");
            push_line(&mut d, lang);
        }
    }
    push_line(&mut d, &format!("--{boundary}--"));
    d
}

fn base64_encode(input: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(input.len().div_ceil(3) * 4);
    let (chunks, rem) = input.as_chunks::<3>();
    for c in chunks {
        let n = ((c[0] as u32) << 16) | ((c[1] as u32) << 8) | (c[2] as u32);
        out.push(TABLE[((n >> 18) & 0x3f) as usize] as char);
        out.push(TABLE[((n >> 12) & 0x3f) as usize] as char);
        out.push(TABLE[((n >> 6) & 0x3f) as usize] as char);
        out.push(TABLE[(n & 0x3f) as usize] as char);
    }
    match rem {
        [a] => {
            let n = (*a as u32) << 16;
            out.push(TABLE[((n >> 18) & 0x3f) as usize] as char);
            out.push(TABLE[((n >> 12) & 0x3f) as usize] as char);
            out.push('=');
            out.push('=');
        }
        [a, b] => {
            let n = ((*a as u32) << 16) | ((*b as u32) << 8);
            out.push(TABLE[((n >> 18) & 0x3f) as usize] as char);
            out.push(TABLE[((n >> 12) & 0x3f) as usize] as char);
            out.push(TABLE[((n >> 6) & 0x3f) as usize] as char);
            out.push('=');
        }
        _ => {}
    }
    out
}

fn json_escape(s: &str, out: &mut String) {
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\u{08}' => out.push_str("\\b"),
            '\u{0C}' => out.push_str("\\f"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                out.push_str(&format!("\\u{:04x}", c as u32));
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

/// Fast-transcription `definition` JSON (sorted keys).
pub fn definition_json(model: &str) -> Vec<u8> {
    let mut s = String::with_capacity(128 + model.len());
    s.push_str("{\"enhancedMode\":{\"enabled\":true,\"model\":");
    json_escape(model, &mut s);
    s.push_str(",\"modelOptions\":{\"timestamps\":\"none\",\"transcribeStyle\":\"verbatim\"}},\"locales\":[\"en\"]}");
    s.into_bytes()
}

/// Initial `session.update` JSON for MAI-Transcribe-2-Streaming (sorted keys).
pub fn realtime_session_update_json(model: &str, language: Option<&str>) -> Vec<u8> {
    let mut s = String::with_capacity(200 + model.len());
    s.push_str("{\"session\":{\"audio\":{\"input\":{\"format\":{\"rate\":16000,\"type\":\"audio/pcm\"},\"transcription\":{");
    if let Some(lang) = language {
        if !lang.is_empty() {
            s.push_str("\"language\":");
            json_escape(lang, &mut s);
            s.push(',');
        }
    }
    s.push_str("\"model\":");
    json_escape(&model.to_lowercase(), &mut s);
    s.push_str("},\"turn_detection\":null}},\"type\":\"transcription\"},\"type\":\"session.update\"}");
    s.into_bytes()
}

/// `input_audio_buffer.append` JSON with base64-encoded PCM16 audio (sorted keys).
pub fn realtime_audio_append_json(samples: &[f32]) -> Vec<u8> {
    let b64 = base64_encode(&pcm16(samples));
    let mut s = String::with_capacity(48 + b64.len());
    s.push_str("{\"audio\":\"");
    s.push_str(&b64);
    s.push_str("\",\"type\":\"input_audio_buffer.append\"}");
    s.into_bytes()
}

// MARK: Minimal RFC 8259 JSON parser (stdlib-only)

#[derive(Debug, Clone)]
enum JsonVal {
    Null,
    Bool(bool),
    Num(f64),
    Str(String),
    Arr(Vec<JsonVal>),
    Obj(BTreeMap<String, JsonVal>),
}

impl JsonVal {
    fn as_obj(&self) -> Option<&BTreeMap<String, JsonVal>> {
        match self {
            JsonVal::Obj(m) => Some(m),
            _ => None,
        }
    }
    fn as_arr(&self) -> Option<&[JsonVal]> {
        match self {
            JsonVal::Arr(v) => Some(v),
            _ => None,
        }
    }
    fn as_str(&self) -> Option<&str> {
        match self {
            JsonVal::Str(s) => Some(s),
            _ => None,
        }
    }
    fn as_bool(&self) -> Option<bool> {
        match self {
            JsonVal::Bool(b) => Some(*b),
            JsonVal::Num(n) if *n == 1.0 => Some(true),
            JsonVal::Num(n) if *n == 0.0 => Some(false),
            _ => None,
        }
    }
}

struct JsonParser<'a> {
    text: &'a str,
    bytes: &'a [u8],
    pos: usize,
}

impl<'a> JsonParser<'a> {
    fn parse(input: &'a [u8]) -> Option<JsonVal> {
        let stripped = input.strip_prefix(b"\xEF\xBB\xBF").unwrap_or(input);
        // Validate UTF-8 once up front so string parsing copies plain runs in O(n).
        let text = std::str::from_utf8(stripped).ok()?;
        let mut p = Self {
            text,
            bytes: text.as_bytes(),
            pos: 0,
        };
        let v = p.parse_value(0)?;
        p.skip_ws();
        if p.pos == p.bytes.len() {
            Some(v)
        } else {
            None
        }
    }

    fn skip_ws(&mut self) {
        while self.pos < self.bytes.len()
            && matches!(self.bytes[self.pos], b' ' | b'\t' | b'\r' | b'\n')
        {
            self.pos += 1;
        }
    }

    fn parse_value(&mut self, depth: usize) -> Option<JsonVal> {
        if depth > 512 {
            return None;
        }
        self.skip_ws();
        let b = *self.bytes.get(self.pos)?;
        match b {
            b'"' => self.parse_string().map(JsonVal::Str),
            b'{' => self.parse_object(depth + 1),
            b'[' => self.parse_array(depth + 1),
            b't' => self.consume(b"true").then_some(JsonVal::Bool(true)),
            b'f' => self.consume(b"false").then_some(JsonVal::Bool(false)),
            b'n' => self.consume(b"null").then_some(JsonVal::Null),
            b'-' | b'0'..=b'9' => self.parse_number().map(JsonVal::Num),
            _ => None,
        }
    }

    fn consume(&mut self, lit: &[u8]) -> bool {
        if self.bytes[self.pos..].starts_with(lit) {
            self.pos += lit.len();
            true
        } else {
            false
        }
    }

    fn parse_number(&mut self) -> Option<f64> {
        let start = self.pos;
        if self.bytes.get(self.pos) == Some(&b'-') {
            self.pos += 1;
        }
        match self.bytes.get(self.pos) {
            Some(b'0') => self.pos += 1,
            Some(b'1'..=b'9') => {
                self.pos += 1;
                while matches!(self.bytes.get(self.pos), Some(b'0'..=b'9')) {
                    self.pos += 1;
                }
            }
            _ => return None,
        }
        if self.bytes.get(self.pos) == Some(&b'.') {
            self.pos += 1;
            let frac_start = self.pos;
            while matches!(self.bytes.get(self.pos), Some(b'0'..=b'9')) {
                self.pos += 1;
            }
            if self.pos == frac_start {
                return None;
            }
        }
        if matches!(self.bytes.get(self.pos), Some(b'e' | b'E')) {
            self.pos += 1;
            if matches!(self.bytes.get(self.pos), Some(b'+' | b'-')) {
                self.pos += 1;
            }
            let exp_start = self.pos;
            while matches!(self.bytes.get(self.pos), Some(b'0'..=b'9')) {
                self.pos += 1;
            }
            if self.pos == exp_start {
                return None;
            }
        }
        let val = self.text[start..self.pos].parse::<f64>().ok()?;
        val.is_finite().then_some(val)
    }

    fn parse_hex4(&mut self) -> Option<u16> {
        if self.pos + 4 > self.bytes.len() {
            return None;
        }
        let slice = &self.bytes[self.pos..self.pos + 4];
        // Reject signs (`+`/`-`) that `u16::from_str_radix` would otherwise accept.
        if !slice.iter().all(u8::is_ascii_hexdigit) {
            return None;
        }
        let s = &self.text[self.pos..self.pos + 4];
        let val = u16::from_str_radix(s, 16).ok()?;
        self.pos += 4;
        Some(val)
    }

    fn parse_string(&mut self) -> Option<String> {
        if self.bytes.get(self.pos) != Some(&b'"') {
            return None;
        }
        self.pos += 1;
        let mut out = String::new();
        while self.pos < self.bytes.len() {
            // Fast O(n) scan over plain UTF-8 bytes (UTF-8 multibyte bytes are >= 0x80 and never
            // collide with `"`, `\`, or control chars < 0x20).
            let chunk_start = self.pos;
            while self.pos < self.bytes.len() {
                let b = self.bytes[self.pos];
                if b == b'"' || b == b'\\' || b < 0x20 {
                    break;
                }
                self.pos += 1;
            }
            if self.pos > chunk_start {
                out.push_str(&self.text[chunk_start..self.pos]);
            }
            if self.pos >= self.bytes.len() {
                return None;
            }
            let b = self.bytes[self.pos];
            if b == b'"' {
                self.pos += 1;
                return Some(out);
            }
            if b < 0x20 {
                return None;
            }
            // Escape sequence (`\`).
            self.pos += 1;
            let esc = *self.bytes.get(self.pos)?;
            self.pos += 1;
            match esc {
                b'"' => out.push('"'),
                b'\\' => out.push('\\'),
                b'/' => out.push('/'),
                b'b' => out.push('\u{08}'),
                b'f' => out.push('\u{0C}'),
                b'n' => out.push('\n'),
                b'r' => out.push('\r'),
                b't' => out.push('\t'),
                b'u' => {
                    let code = self.parse_hex4()?;
                    if (0xD800..=0xDBFF).contains(&code) {
                        if !self.consume(b"\\u") {
                            return None;
                        }
                        let low = self.parse_hex4()?;
                        if !(0xDC00..=0xDFFF).contains(&low) {
                            return None;
                        }
                        let combined =
                            0x10000 + (((code as u32 - 0xD800) << 10) | (low as u32 - 0xDC00));
                        out.push(char::from_u32(combined)?);
                    } else {
                        out.push(char::from_u32(code as u32)?);
                    }
                }
                _ => return None,
            }
        }
        None
    }

    fn parse_array(&mut self, depth: usize) -> Option<JsonVal> {
        self.pos += 1; // '['
        let mut items = Vec::new();
        self.skip_ws();
        if self.bytes.get(self.pos) == Some(&b']') {
            self.pos += 1;
            return Some(JsonVal::Arr(items));
        }
        loop {
            items.push(self.parse_value(depth)?);
            self.skip_ws();
            match self.bytes.get(self.pos)? {
                b',' => {
                    self.pos += 1;
                    self.skip_ws();
                    if self.bytes.get(self.pos) == Some(&b']') {
                        self.pos += 1;
                        return Some(JsonVal::Arr(items));
                    }
                }
                b']' => {
                    self.pos += 1;
                    return Some(JsonVal::Arr(items));
                }
                _ => return None,
            }
        }
    }

    fn parse_object(&mut self, depth: usize) -> Option<JsonVal> {
        self.pos += 1; // '{'
        let mut map = BTreeMap::new();
        self.skip_ws();
        if self.bytes.get(self.pos) == Some(&b'}') {
            self.pos += 1;
            return Some(JsonVal::Obj(map));
        }
        loop {
            self.skip_ws();
            let key = self.parse_string()?;
            self.skip_ws();
            if self.bytes.get(self.pos) != Some(&b':') {
                return None;
            }
            self.pos += 1;
            let val = self.parse_value(depth)?;
            // Match Foundation JSONSerialization: first occurrence wins on duplicate keys.
            map.entry(key).or_insert(val);
            self.skip_ws();
            match self.bytes.get(self.pos)? {
                b',' => {
                    self.pos += 1;
                    self.skip_ws();
                    if self.bytes.get(self.pos) == Some(&b'}') {
                        self.pos += 1;
                        return Some(JsonVal::Obj(map));
                    }
                }
                b'}' => {
                    self.pos += 1;
                    return Some(JsonVal::Obj(map));
                }
                _ => return None,
            }
        }
    }
}

pub fn parse_deployments(data: &[u8]) -> (Vec<Deployment>, Option<String>) {
    let Some(root) = JsonParser::parse(data) else {
        return (Vec::new(), None);
    };
    let Some(obj) = root.as_obj() else {
        return (Vec::new(), None);
    };
    let next_link = obj
        .get("nextLink")
        .and_then(JsonVal::as_str)
        .map(str::to_string);
    let Some(items) = obj.get("value").and_then(JsonVal::as_arr) else {
        return (Vec::new(), next_link);
    };
    // Match Swift `json["value"] as? [[String: Any]]`: reject the array if any element is not an object.
    if !items.iter().all(|v| v.as_obj().is_some()) {
        return (Vec::new(), next_link);
    }
    let mut result = Vec::new();
    for item in items {
        let Some(item_obj) = item.as_obj() else {
            continue;
        };
        let Some(raw_name) = item_obj.get("name").and_then(JsonVal::as_str) else {
            continue;
        };
        let Some(name) = deployment_name(raw_name) else {
            continue;
        };
        let props = item_obj.get("properties").and_then(JsonVal::as_obj);
        if let Some(state) = props
            .and_then(|p| p.get("provisioningState"))
            .and_then(JsonVal::as_str)
        {
            if !state.eq_ignore_ascii_case("succeeded") {
                continue;
            }
        }
        let model = props
            .and_then(|p| p.get("model"))
            .and_then(JsonVal::as_obj);
        let model_name = model
            .and_then(|m| m.get("name"))
            .and_then(JsonVal::as_str)
            .unwrap_or("")
            .to_string();
        let model_version = model
            .and_then(|m| m.get("version"))
            .and_then(JsonVal::as_str)
            .unwrap_or("")
            .to_string();
        let format = model
            .and_then(|m| m.get("format"))
            .and_then(JsonVal::as_str)
            .unwrap_or("")
            .to_string();
        let mut caps = Vec::new();
        if let Some(raw_caps) = props
            .and_then(|p| p.get("capabilities"))
            .and_then(JsonVal::as_obj)
        {
            for (k, v) in raw_caps {
                if let Some(s) = v.as_str() {
                    caps.push((k.clone(), s.to_string()));
                } else if let Some(b) = v.as_bool() {
                    caps.push((k.clone(), if b { "true" } else { "false" }.to_string()));
                }
            }
        }
        if !is_stt_deployment(&model_name, &caps) {
            continue;
        }
        let proto = protocol_for_deployment(&model_name);
        result.push(Deployment {
            name,
            model_name,
            model_version,
            format,
            proto,
        });
    }
    (result, next_link)
}

pub fn parse_realtime_event(data: &[u8]) -> Option<RealtimeEvent> {
    let root = JsonParser::parse(data)?;
    let obj = root.as_obj()?;
    let ev_type = obj.get("type").and_then(JsonVal::as_str)?;
    Some(match ev_type {
        "session.created" => RealtimeEvent::SessionCreated,
        "session.updated" => RealtimeEvent::SessionUpdated,
        "input_audio_buffer.committed" => RealtimeEvent::BufferCommitted,
        "conversation.item.input_audio_transcription.delta" => RealtimeEvent::Delta(
            obj.get("delta")
                .and_then(JsonVal::as_str)
                .unwrap_or("")
                .to_string(),
        ),
        "conversation.item.input_audio_transcription.intermediate" => RealtimeEvent::Intermediate(
            obj.get("intermediate")
                .and_then(JsonVal::as_str)
                .unwrap_or("")
                .to_string(),
        ),
        "conversation.item.input_audio_transcription.completed" => RealtimeEvent::Completed(
            obj.get("transcript")
                .and_then(JsonVal::as_str)
                .unwrap_or("")
                .trim_matches(is_foundation_trim_ws)
                .to_string(),
        ),
        "conversation.item.input_audio_transcription.failed" | "error" => {
            let err = obj
                .get("error")
                .and_then(JsonVal::as_obj)
                .unwrap_or(obj);
            let reason = format_azure_error_fields(err);
            RealtimeEvent::Failed(if reason.is_empty() {
                "Azure Realtime transcription failed.".to_string()
            } else {
                reason
            })
        }
        other => RealtimeEvent::Ignored(other.to_string()),
    })
}

fn format_azure_error_fields(err: &BTreeMap<String, JsonVal>) -> String {
    let code = err.get("code").and_then(JsonVal::as_str);
    let msg = err.get("message").and_then(JsonVal::as_str);
    match (code, msg) {
        (Some(c), Some(m)) => format!("{c}: {m}"),
        (Some(c), None) => c.to_string(),
        (None, Some(m)) => m.to_string(),
        (None, None) => String::new(),
    }
}

pub fn transcript_from_response(data: &[u8]) -> Option<String> {
    let root = JsonParser::parse(data)?;
    let combined = root.as_obj()?.get("combinedPhrases")?.as_arr()?;
    if !combined.iter().all(|v| v.as_obj().is_some()) {
        return None;
    }
    let mut parts = Vec::new();
    for item in combined {
        if let Some(t) = item.as_obj().and_then(|o| o.get("text")).and_then(JsonVal::as_str) {
            parts.push(t);
        }
    }
    Some(parts.join(" ").trim_matches(is_foundation_trim_ws).to_string())
}

pub fn openai_transcript_from_response(data: &[u8]) -> Option<String> {
    let root = JsonParser::parse(data)?;
    let text = root.as_obj()?.get("text")?.as_str()?;
    Some(text.trim_matches(is_foundation_trim_ws).to_string())
}

pub fn error_reason(status: i32, body: &[u8], proto: FoundryProto) -> String {
    let message = JsonParser::parse(body)
        .and_then(|v| {
            let obj = v.as_obj()?;
            let err = obj.get("error").and_then(JsonVal::as_obj).unwrap_or(obj);
            Some(format_azure_error_fields(err))
        })
        .unwrap_or_default();
    let suffix = if message.is_empty() {
        String::new()
    } else {
        format!(" {message}")
    };
    match status {
        401 => format!("Not signed in or token rejected (401). Run `az login`.{suffix}"),
        403 => {
            let role = match proto {
                FoundryProto::MaiRealtime => "Azure AI User (or Cognitive Services User)",
                FoundryProto::SpeechFast => "Cognitive Services Speech User",
                FoundryProto::OpenAIAudio => "Cognitive Services OpenAI User",
            };
            format!("Access denied (403). Give your account the {role} role on this resource.{suffix}")
        }
        404 => {
            let hint = match proto {
                FoundryProto::MaiRealtime => {
                    "Check that MAI-Transcribe-2-Streaming is deployed on this Foundry resource."
                }
                FoundryProto::SpeechFast => {
                    "Check the resource name and that it has a custom subdomain."
                }
                FoundryProto::OpenAIAudio => {
                    "Check the deployment name and that it is deployed on this resource."
                }
            };
            format!("Endpoint not found (404). {hint}{suffix}")
        }
        429 => format!("Throttled (429).{suffix}"),
        _ => {
            if message.is_empty() {
                format!("HTTP {status}")
            } else {
                format!("HTTP {status}: {message}")
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resource_and_deployment_validation() {
        assert_eq!(
            resource_name("https://Acme-AI.cognitiveservices.azure.com/").as_deref(),
            Some("acme-ai")
        );
        assert_eq!(resource_name("-bad"), None);
        assert_eq!(deployment_name(" gpt-4o_transcribe.v1 ").as_deref(), Some("gpt-4o_transcribe.v1"));
        assert_eq!(deployment_name("../evil"), None);
        assert!(is_allowed_azure_url("wss", "acme-ai.services.ai.azure.com", "/mai/v1/realtime"));
        assert!(!is_allowed_azure_url("wss", "acme-ai.services.ai.azure.com", "/other"));
    }

    #[test]
    fn json_roundtrips_and_audio_framing() {
        let def = String::from_utf8(definition_json("MAI-Transcribe-2")).unwrap();
        assert!(def.contains("\"model\":\"MAI-Transcribe-2\""));
        let wav_bytes = wav(&[0.0, 0.5, -0.5, 1.0], 16_000);
        assert_eq!(wav_bytes.len(), 52);
        assert_eq!(&wav_bytes[..4], b"RIFF");
        assert_eq!(
            parse_realtime_event(br#"{"type":"error","error":{"code":"bad","message":"msg"}}"#),
            Some(RealtimeEvent::Failed("bad: msg".to_string()))
        );
    }

    #[test]
    fn json_edge_cases_and_linear_scaling() {
        // Invalid \u+041 escape rejected, leading BOM & trailing comma accepted, first duplicate key wins.
        assert_eq!(
            parse_realtime_event(
                br#"{"type":"conversation.item.input_audio_transcription.completed","transcript":"\u+041"}"#
            ),
            None
        );
        assert_eq!(
            parse_realtime_event(
                "\u{feff}{\"type\":\"conversation.item.input_audio_transcription.completed\",\"transcript\":\"ok\",}".as_bytes()
            ),
            Some(RealtimeEvent::Completed("ok".to_string()))
        );
        assert_eq!(
            parse_realtime_event(
                br#"{"type":"conversation.item.input_audio_transcription.completed","transcript":"first","transcript":"second"}"#
            ),
            Some(RealtimeEvent::Completed("first".to_string()))
        );
        // Numeric capability 1 counts as true.
        let (deps, _) = parse_deployments(
            br#"{"value":[{"name":"a","properties":{"model":{"name":"x"},"capabilities":{"audioTranscription":1}}}]}"#,
        );
        assert_eq!(deps.len(), 1);

        // Linear-time scaling check: 256 KB transcript JSON must parse rapidly (even in debug builds).
        let payload = format!(
            "{{\"type\":\"conversation.item.input_audio_transcription.completed\",\"transcript\":\"{}\"}}",
            "hello wor ".repeat(26_000)
        );
        let t0 = std::time::Instant::now();
        let ev = parse_realtime_event(payload.as_bytes());
        let elapsed = t0.elapsed();
        assert!(matches!(ev, Some(RealtimeEvent::Completed(ref s)) if s.len() > 250_000));
        assert!(
            elapsed.as_millis() < 200,
            "256 KB JSON took {:?} (expected O(n) linear parse)",
            elapsed
        );
    }
}
