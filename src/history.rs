//! A bounded, in-memory clipboard. A row is identified by its ID, never its
//! position, since a new copy can arrive during a mouse press.
use std::{path::PathBuf, sync::Arc, time::Instant};

pub const LIMIT: usize = 50;
pub const BUDGET: usize = 96 * 1024 * 1024;
pub const MAX_TEXT: usize = 256 * 1024;
pub const MAX_PIXELS: u64 = 12 * 1024 * 1024;

pub fn shortcut_letter(saved: Option<&str>) -> char {
    saved
        .and_then(|s| s.chars().next())
        .filter(char::is_ascii_uppercase)
        .unwrap_or('V')
}

#[derive(Clone, PartialEq, Eq)]
pub enum Payload {
    Text(String),
    File(PathBuf),
    Image {
        width: u32,
        height: u32,
        bgra: Arc<[u8]>,
    },
}

impl Payload {
    fn size(&self) -> usize {
        match self {
            Self::Text(s) => s.len(),
            Self::File(path) => path.as_os_str().len(),
            Self::Image { bgra, .. } => bgra.len(),
        }
    }
    pub fn label(&self) -> String {
        match self {
            Self::Text(s) => s
                .chars()
                .take(160)
                .map(|c| if c.is_control() { ' ' } else { c })
                .collect(),
            Self::File(path) => path
                .file_name()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned(),
            Self::Image { width, height, .. } => format!("图片  {width} × {height}"),
        }
    }
    pub fn kind(&self) -> &'static str {
        match self {
            Self::File(_) => "文件",
            Self::Image { .. } => "图片",
            Self::Text(s) if s.starts_with("https://") || s.starts_with("http://") => "链接",
            Self::Text(_) => "文本",
        }
    }
    pub fn matches(&self, needle: &str) -> bool {
        if needle.is_empty() || self.kind().contains(needle) {
            return true;
        }
        match self {
            Self::Text(text) => text.to_lowercase().contains(needle),
            Self::File(path) => path.to_string_lossy().to_lowercase().contains(needle),
            Self::Image { .. } => "截图".contains(needle) || self.label().contains(needle),
        }
    }
}

pub struct Row {
    pub id: u64,
    pub value: Payload,
    pub favorite: bool,
    pub when: Instant,
}

#[derive(Default)]
pub struct History {
    next: u64,
    pub rows: Vec<Row>,
}

impl History {
    pub fn insert(&mut self, value: Payload) {
        match &value {
            Payload::Text(s) if s.len() > MAX_TEXT || s.trim().is_empty() => return,
            Payload::Image {
                width,
                height,
                bgra,
            } => {
                let pixels = u64::from(*width) * u64::from(*height);
                if pixels == 0 || pixels > MAX_PIXELS || bgra.len() as u64 != pixels * 4 {
                    return;
                }
            }
            _ => {}
        }
        let row = if let Some(pos) = self.rows.iter().position(|r| r.value == value) {
            let mut existing = self.rows.remove(pos);
            existing.when = Instant::now();
            existing
        } else {
            self.next += 1;
            Row {
                id: self.next,
                value,
                favorite: false,
                when: Instant::now(),
            }
        };
        self.rows.insert(0, row);
        let mut bytes: usize = self.rows.iter().map(|r| r.value.size()).sum();
        while self.rows.len() > LIMIT || bytes > BUDGET {
            let Some(pos) = self.rows.iter().rposition(|r| !r.favorite) else {
                break;
            };
            bytes -= self.rows.remove(pos).value.size();
        }
    }
    pub fn get(&self, id: u64) -> Option<&Row> {
        self.rows.iter().find(|r| r.id == id)
    }
    pub fn delete(&mut self, id: u64) {
        self.rows.retain(|r| r.id != id);
    }
    pub fn toggle(&mut self, id: u64) {
        if let Some(r) = self.rows.iter_mut().find(|r| r.id == id) {
            r.favorite = !r.favorite;
        }
    }
}

pub fn excluded(name: &str, blocked: &[String]) -> bool {
    let name = name.to_lowercase();
    name.is_empty()
        || [
            "1password",
            "onepassword",
            "bitwarden",
            "keepass",
            "dashlane",
            "lastpass",
        ]
        .iter()
        .any(|n| name.contains(n))
        || blocked.iter().any(|n| n.eq_ignore_ascii_case(&name))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn default_and_saved_shortcuts() {
        assert_eq!(shortcut_letter(None), 'V');
        assert_eq!(shortcut_letter(Some("")), 'V');
        assert_eq!(shortcut_letter(Some("3")), 'V');
        assert_eq!(shortcut_letter(Some("K")), 'K');
    }

    #[test]
    fn retention_search_and_identity() {
        let mut h = History::default();
        let a = Payload::Text("https://example.org/文档".into());
        assert!(a.matches("example") && a.matches("链接"));
        h.insert(a.clone());
        let id = h.rows[0].id;
        h.toggle(id);
        h.insert(a);
        assert_eq!(h.rows.len(), 1);
        for n in 0..65 {
            h.insert(Payload::Text(format!("item-{n}")));
        }
        assert_eq!(h.rows.len(), 50);
        assert!(h.get(id).unwrap().favorite);
        h.delete(id);
        assert!(h.get(id).is_none());
        h.insert(Payload::Text(" ".into()));
        h.insert(Payload::Text("x".repeat(MAX_TEXT + 1)));
        h.insert(Payload::Image {
            width: 10000,
            height: 5000,
            bgra: Arc::from([]),
        });
        assert_eq!(h.rows.len(), 49);
        let image = Payload::Image {
            width: 1,
            height: 1,
            bgra: Arc::from([1, 2, 3, 4]),
        };
        assert!(image.matches("截图"));
        h.insert(image.clone());
        h.insert(image);
        assert_eq!(
            h.rows.iter().filter(|e| e.value.kind() == "图片").count(),
            1
        );
        let file = Payload::File("Demo.pdf".into());
        assert!(file.matches("demo") && file.label() == "Demo.pdf");
        assert!(excluded("KeePassXC.exe", &[]) && excluded("myapp.exe", &["MYAPP.exe".into()]));
        assert!(!excluded("editor.exe", &[]));
    }
}
