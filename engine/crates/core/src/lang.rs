//! The language of what is written for people to read, and masking what looks like a secret in text
//! that is shown.

/// The language of what is written for people to read: an export's labels, what stands in for a
/// secret, the note on a carried session. A run writes in one language, so it is set once.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Lang {
    #[default]
    Tr,
    En,
}

thread_local! {
    static LANG: std::cell::Cell<Lang> = const { std::cell::Cell::new(Lang::Tr) };
}

pub fn set_lang(lang: Lang) {
    LANG.with(|current| current.set(lang));
}

/// The words for this run.
pub fn say(tr: &'static str, en: &'static str) -> &'static str {
    match LANG.with(std::cell::Cell::get) {
        Lang::Tr => tr,
        Lang::En => en,
    }
}

/// What stands in for a secret.
fn mask() -> &'static str {
    say("[maskelendi]", "[masked]")
}

/// Start of well-known key formats, and how long the key must be to count.
const KEY_PREFIXES: &[(&str, usize)] = &[
    ("sk-ant-", 20),
    ("sk-proj-", 20),
    ("sk-", 24),
    ("ghp_", 20),
    ("gho_", 20),
    ("ghu_", 20),
    ("ghs_", 20),
    ("ghr_", 20),
    ("github_pat_", 20),
    ("glpat-", 20),
    ("xoxb-", 20),
    ("xoxp-", 20),
    ("xapp-", 20),
    ("AKIA", 20),
    ("ASIA", 20),
    ("AIza", 30),
    ("npm_", 30),
    ("pypi-", 30),
    ("hf_", 30),
];
/// Names of settings whose value is a secret.
const SECRET_NAMES: &[&str] = &[
    "api_key",
    "api-key",
    "apikey",
    "secret",
    "access_key",
    "access-key",
    "private_key",
    "password",
    "passwd",
    "pwd",
    "token",
];

fn is_token_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'+' | b'/' | b'=')
}

fn is_word_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_')
}

/// Where the secret starting at `i` ends, if one starts there.
fn secret_at(bytes: &[u8], text: &str, i: usize) -> Option<(usize, usize)> {
    let rest = &text[i..];
    if i == 0 || !is_word_byte(bytes[i - 1]) {
        let token_len = |from: &str| from.bytes().take_while(|b| is_token_byte(*b)).count();
        for (prefix, min) in KEY_PREFIXES {
            if rest.starts_with(prefix) && token_len(rest) >= *min {
                return Some((i, i + token_len(rest)));
            }
        }
        // A JSON Web Token: three parts, the first of them a JSON header.
        if rest.starts_with("eyJ") {
            let len = token_len(rest);
            if len >= 30 && rest[..len].bytes().filter(|b| *b == b'.').count() == 2 {
                return Some((i, i + len));
            }
        }
        if let Some(value) = rest.strip_prefix("Bearer ") {
            let len = token_len(value);
            if len >= 16 {
                return Some((i + 7, i + 7 + len));
            }
        }
        // `Authorization: Basic dXNlcjpwYXNz`: short, and the word alone is an ordinary word.
        if let Some(value) = rest.strip_prefix("Basic ") {
            let len = token_len(value);
            let near = bytes[i.saturating_sub(24)..i].to_ascii_lowercase();
            if len >= 4 && near.windows(13).any(|w| w == b"authorization") {
                return Some((i + 6, i + 6 + len));
            }
        }
        // `curl -u user:password`: the password, on a line that runs curl.
        let user_flag = ["-u ", "--user "].iter().find(|flag| rest.starts_with(**flag));
        if let Some(flag) = user_flag {
            let value = &rest[flag.len()..];
            let len = value.bytes().take_while(|b| !b" \n\t\"'\\".contains(b)).count();
            let line = bytes[..i].iter().rposition(|b| *b == b'\n').map_or(0, |n| n + 1);
            if let Some(colon) = value[..len].find(':').filter(|_| text[line..i].contains("curl")) {
                let from = i + flag.len();
                if colon + 1 < len {
                    return Some((from + colon + 1, from + len));
                }
            }
        }
    }
    // The name of a setting, possibly the end of a longer one: MY_API_TOKEN.
    let name = SECRET_NAMES.iter().find(|name| rest.get(..name.len()).is_some_and(|h| h.eq_ignore_ascii_case(name)))?;
    let mut at = i + name.len();
    // `tokenizer` and `secretary` are other words; `secret_key` is still one.
    if bytes.get(at).is_some_and(u8::is_ascii_alphabetic) {
        return None;
    }
    while at < bytes.len() && is_word_byte(bytes[at]) {
        at += 1;
    }
    let name_end = at;
    // Quotes inside a JSON string come with a backslash: a tool's input is written that way.
    let skip = |at: &mut usize| {
        while *at < bytes.len() && b"\"' \\".contains(&bytes[*at]) {
            *at += 1;
        }
    };
    skip(&mut at);
    if at < bytes.len() && matches!(bytes[at], b'=' | b':') {
        at += 1;
    } else {
        // Only a command-line option has its value after a space: `--password hunter2`.
        let word = bytes[..i].iter().rposition(|b| !is_word_byte(*b)).map_or(0, |n| n + 1);
        if at == name_end || at >= bytes.len() || !bytes[word..].starts_with(b"--") {
            return None;
        }
    }
    skip(&mut at);
    let value = text.get(at..)?;
    // A password in quotes can be a sentence; what else is called a token rarely has spaces in it.
    if matches!(*name, "password" | "passwd" | "pwd") && matches!(bytes[at - 1], b'"' | b'\'') {
        let end = value.bytes().take(200).position(|b| matches!(b, b'"' | b'\'' | b'\\' | b'\n'));
        if let Some(end) = end.filter(|end| *end >= 8) {
            let quoted = &value[..end];
            if quoted.contains(' ') && !quoted.starts_with(['$', '{', '<']) {
                return Some((at, at + end));
            }
        }
    }
    let len = value
        .bytes()
        .take_while(|b| {
            is_token_byte(*b) || matches!(b, b'!' | b'@' | b'#' | b'%' | b'^' | b'&' | b'*' | b'$' | b'{' | b'<')
        })
        .count();
    let shown = &value[..len];
    // Too short to be a secret, a reference to one, a number, a path, or plainly a name in code.
    let reference = shown.starts_with(['$', '{', '<']);
    let path = shown.starts_with('/') || shown.starts_with("./") || shown.starts_with("~/");
    let number = shown.bytes().all(|b| b.is_ascii_digit() || b == b'.');
    let random = shown.bytes().any(|b| {
        b.is_ascii_digit() || matches!(b, b'!' | b'@' | b'#' | b'%' | b'^' | b'&' | b'*' | b'+' | b'/' | b'=')
    });
    (len >= 8 && !reference && !path && !number && (random || len >= 24)).then_some((at, at + len))
}

/// Where the private key starting at `i` ends: at its own END line, or after its BEGIN line when it
/// has none (`head -1 id_rsa`), so that an unfinished key does not take the text after it along.
fn private_key_at(text: &str, i: usize) -> Option<usize> {
    let rest = text[i..].strip_prefix("-----BEGIN ")?;
    // A header is short, and looking no further keeps many headers in a row from being slow.
    let mut head = rest.len().min(64);
    while !rest.is_char_boundary(head) {
        head -= 1;
    }
    let label = &rest[..rest[..head].find("-----")?];
    if !label.ends_with("PRIVATE KEY") {
        return None;
    }
    let after = i + "-----BEGIN ".len() + label.len() + "-----".len();
    let mut limit = (after + 32 * 1024).min(text.len());
    while !text.is_char_boundary(limit) {
        limit -= 1;
    }
    let close = format!("-----END {label}-----");
    Some(text[after..limit].find(&close).map_or(after, |at| after + at + close.len()))
}

/// Replace what looks like a key, a token, a password or a private key. Returns how many were
/// replaced. It catches the common shapes, not every secret.
pub fn mask_secrets(text: &str) -> (String, usize) {
    let bytes = text.as_bytes();
    let mut out = String::with_capacity(text.len());
    let (mut copied, mut count, mut i) = (0, 0, 0);
    while i < bytes.len() {
        if !text.is_char_boundary(i) {
            i += 1;
            continue;
        }
        if let Some(end) = private_key_at(text, i) {
            out.push_str(&text[copied..i]);
            out.push_str(mask());
            copied = end;
            i = end;
            count += 1;
            continue;
        }
        // The password in `https://user:password@host`.
        if text[i..].starts_with("://") {
            let start = i + 3;
            let len = bytes[start..].iter().take_while(|b| !matches!(b, b'/' | b' ' | b'\n' | b'"' | b'\'')).count();
            let host = &text[start..start + len];
            if let (Some(colon), Some(at)) = (host.find(':'), host.rfind('@')) {
                if colon < at {
                    out.push_str(&text[copied..start + colon + 1]);
                    out.push_str(mask());
                    copied = start + at;
                    i = copied;
                    count += 1;
                    continue;
                }
            }
        }
        if let Some((from, to)) = secret_at(bytes, text, i) {
            out.push_str(&text[copied..from]);
            out.push_str(mask());
            copied = to;
            i = to;
            count += 1;
            continue;
        }
        i += 1;
    }
    out.push_str(&text[copied..]);
    (out, count)
}
