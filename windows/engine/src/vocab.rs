//! SentencePiece pieces to text.

use crate::tdt::BLANK;

pub struct Vocab {
    pieces: Vec<String>,
}

impl Vocab {
    /// Parses `vocab.txt`: one `piece id` per line. Every id from 0 to blank must appear exactly once.
    pub fn parse(text: &str) -> Option<Vocab> {
        let mut pieces: Vec<Option<String>> = vec![None; BLANK as usize + 1];
        for line in text.lines().filter(|l| !l.is_empty()) {
            let (piece, id) = line.rsplit_once(' ')?;
            let slot = pieces.get_mut(id.parse::<usize>().ok()?)?;
            if slot.replace(piece.to_string()).is_some() {
                return None;
            }
        }
        Some(Vocab { pieces: pieces.into_iter().collect::<Option<_>>()? })
    }

    pub fn text(&self, tokens: &[i32]) -> String {
        let mut out = String::new();
        for piece in tokens.iter().filter_map(|t| self.pieces.get(*t as usize)) {
            let special = piece == "<unk>" || piece == "<pad>" || (piece.starts_with("<|") && piece.ends_with("|>"));
            if !special {
                out.push_str(piece);
            }
        }
        out.replace('\u{2581}', " ").trim().to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> String {
        let mut lines =
            vec!["<unk> 0".to_string(), "\u{2581}Hello 1".into(), "\u{2581}wor 2".into(), "ld 3".into(), "<|en|> 4".into()];
        lines.extend((5..BLANK).map(|i| format!("p{i} {i}")));
        lines.push(format!("<blk> {BLANK}"));
        lines.join("\n")
    }

    #[test]
    fn joins_pieces_and_drops_special_ones() {
        let v = Vocab::parse(&sample()).unwrap();
        assert_eq!(v.text(&[4, 1, 0, 2, 3]), "Hello world");
        assert_eq!(v.text(&[]), "");
    }

    #[test]
    fn rejects_missing_duplicate_and_unknown_ids() {
        assert!(Vocab::parse("").is_none());
        assert!(Vocab::parse(&sample().replace("ld 3", "ld 2")).is_none());
        assert!(Vocab::parse(&(sample() + "\nextra 9000")).is_none());
    }
}
