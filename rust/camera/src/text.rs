//! The value of PipeWire's metadata default.video.source: {"name": "NODE"}, JSON as PipeWire takes it (words without quotes, = for :).

/// The name in it.
pub fn name(value: &str) -> Option<String> {
    let mut left = value.trim_start().strip_prefix('{')?;
    loop {
        let key = word(&mut left)?;
        // (one that is nested is not read: the words in it are none of these)
        let value = word(&mut left)?;
        if key == "name" {
            return Some(value).filter(|v| !v.is_empty());
        }
    }
}

/// The next word or text; none: something else, or the end.
fn word(left: &mut &str) -> Option<String> {
    let separates = |c: char| c.is_whitespace() || matches!(c, ':' | '=' | ',');
    *left = left.trim_start_matches(separates);
    let Some(text) = left.strip_prefix('"') else {
        let end = left.find(|c| separates(c) || matches!(c, '"' | '{' | '}' | '[' | ']')).unwrap_or(left.len());
        let (word, rest) = left.split_at(end);
        *left = rest;
        return (!word.is_empty()).then(|| word.into());
    };
    let (mut out, mut chars) = (String::new(), text.char_indices());
    while let Some((i, c)) = chars.next() {
        match c {
            '"' => {
                *left = &text[i + 1..];
                return Some(out);
            }
            '\\' => match chars.next()?.1 {
                'u' => {
                    let hex: String = (0..4).filter_map(|_| chars.next()).map(|c| c.1).collect();
                    out.push(u32::from_str_radix(&hex, 16).ok().and_then(char::from_u32).unwrap_or(char::REPLACEMENT_CHARACTER));
                }
                'n' => out.push('\n'),
                't' => out.push('\t'),
                c => out.push(c),
            },
            c => out.push(c),
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::name;

    #[test]
    fn names() {
        assert_eq!(name(r#"{"name":"ahl-two"}"#).as_deref(), Some("ahl-two"));
        assert_eq!(name(r#" { "other": 1, "name": "a \"b\" ü" }"#).as_deref(), Some("a \"b\" ü"));
        assert_eq!(name("{ name = v4l2_input.x }").as_deref(), Some("v4l2_input.x"));
        for none in ["", "{}", "null", r#"{"name":""}"#, r#"{"name":"x"#, r#"{"name"}"#, r#"{"a":{"name":"x"}}"#, r#""name""#, "{\"name\":\"\\"] {
            assert_eq!(name(none), None, "{none}");
        }
    }
}
