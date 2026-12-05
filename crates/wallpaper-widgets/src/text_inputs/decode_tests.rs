use super::*;

#[test]
fn rss_preserves_real_text_creator_feed_name_and_resolved_original_link() {
    let feed = br#"<?xml version="1.0"?><rss version="2.0" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel><title>Reader's notes</title><item><title>Fallback title</title><description>Short summary</description><content:encoded><![CDATA[<p>Stay <em>curious</em> &amp; kind.</p><script>do not show this</script><style>.bad{}</style>]]></content:encoded><dc:creator>Ada</dc:creator><link>/notes/42?x=1&amp;y=2</link></item></channel></rss>"#;
    let entries = decode(feed, "rss", Some("https://example.org/feed.xml"), 128).unwrap();
    assert_eq!(entries.len(), 1);
    assert_eq!(entries[0].text, "Stay curious & kind.");
    assert_eq!(entries[0].author.as_deref(), Some("Ada"));
    assert_eq!(entries[0].source.as_deref(), Some("Reader's notes"));
    assert_eq!(
        entries[0].source_url.as_deref(),
        Some("https://example.org/notes/42?x=1&y=2")
    );
}

#[test]
fn atom_selects_article_link_not_self_link_and_preserves_inline_content() {
    let feed = br#"<feed xmlns="http://www.w3.org/2005/Atom"><title>Daily reading</title><entry><title>Entry title</title><link rel="self" href="entry.xml"/><link rel="alternate" href="/entry/1"/><author><name>Sam</name></author><content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml">Observe <strong>carefully</strong>.</div></content></entry></feed>"#;
    let entries = decode(feed, "auto", Some("https://example.org/atom.xml"), 128).unwrap();
    assert_eq!(entries[0].text, "Observe carefully.");
    assert_eq!(entries[0].author.as_deref(), Some("Sam"));
    assert_eq!(
        entries[0].source_url.as_deref(),
        Some("https://example.org/entry/1")
    );
}

#[test]
fn canonical_json_and_common_quote_responses_keep_attribution_without_fabrication() {
    let entries = decode(br#"{"quotes":[{"text":"A & B","author":"Sam","source":"Notebook","source_url":"https://example.org/1"},"Unattributed line"]}"#, "json", None, 128).unwrap();
    assert_eq!(entries[0].text, "A & B");
    assert_eq!(entries[0].source.as_deref(), Some("Notebook"));
    assert_eq!(entries[1].author, None);
    assert_eq!(entries[1].source_url, None);
    let hitokoto = decode(
        "{\"hitokoto\":\"知之为知之。\",\"from_who\":null,\"from\":\"论语\"}".as_bytes(),
        "auto",
        None,
        128,
    )
    .unwrap();
    assert_eq!(hitokoto[0].text, "知之为知之。");
    assert_eq!(hitokoto[0].source.as_deref(), Some("论语"));
    assert_eq!(hitokoto[0].author, None);
    let zen = decode(br#"[{"q":"Keep going.","a":"Sam"}]"#, "auto", None, 128).unwrap();
    assert_eq!(zen[0].author.as_deref(), Some("Sam"));
}

#[test]
fn utf8_text_import_keeps_legacy_lines_and_optional_original_url() {
    let entries = decode(
        "\u{feff}Stay curious — Ada | Notebook | https://example.org/note\n\nPlain line\n"
            .as_bytes(),
        "text",
        None,
        128,
    )
    .unwrap();
    assert_eq!(entries[0].text, "Stay curious");
    assert_eq!(entries[0].author.as_deref(), Some("Ada"));
    assert_eq!(
        entries[0].source_url.as_deref(),
        Some("https://example.org/note")
    );
    assert_eq!(entries[1].text, "Plain line");
    let literal = decode(b"Keep <tag> visible & unchanged", "text", None, 128).unwrap();
    assert_eq!(literal[0].text, "Keep <tag> visible & unchanged");
}

#[test]
fn atom_plain_content_preserves_literal_brackets_and_xhtml_ignores_active_markup() {
    let feed = br#"<feed xmlns="http://www.w3.org/2005/Atom"><title>Notes</title><entry><content type="text">Keep &lt;tag&gt; visible.</content></entry><entry><content type="xhtml"><div><p>First.</p><script>hidden()</script><style>hidden</style><p>Second.</p></div></content></entry></feed>"#;
    let entries = decode(feed, "atom", None, 128).unwrap();
    assert_eq!(entries[0].text, "Keep <tag> visible.");
    assert_eq!(entries[1].text, "First. Second.");
}

#[test]
fn document_and_entry_bounds_and_malformed_data_fail_explicitly() {
    for bytes in [vec![b'x'; MAX_BYTES + 1], vec![0xff, 0xfe]] {
        assert!(decode(&bytes, "auto", None, 128).is_err());
    }
    let oversized = serde_json::json!([{"text":"x".repeat(8*1024+1)}]).to_string();
    assert!(decode(oversized.as_bytes(), "json", None, 128).is_err());
    assert!(decode(b"first\nsecond", "text", None, 1).is_err());
    for raw in [
        "[]",
        "{\"text\":3}",
        "{\"text\":\"\"}",
        "<rss><channel>",
        "<html><title>Not a feed</title></html>",
        "<!DOCTYPE rss [<!ENTITY secret SYSTEM 'file:///etc/passwd'>]><rss/>",
    ] {
        assert!(decode(raw.as_bytes(), "auto", None, 128).is_err(), "{raw}");
    }
}

#[test]
fn original_links_cannot_embed_credentials_or_execute_scripts() {
    for url in [
        "javascript:alert(1)",
        "file:///private/quotes",
        "https://name:secret@example.org",
        "relative-without-base",
    ] {
        let raw = serde_json::json!([{"text":"Line", "source_url":url}]).to_string();
        assert!(decode(raw.as_bytes(), "json", None, 128).is_err(), "{url}");
    }
}

#[test]
fn deduplication_preserves_attribution_distinct_entries_and_stable_order() {
    let entries = decode(br#"[{"text":"One","author":"A"},{"text":"One","author":"A"},{"text":"One","author":"B"},{"text":"Two"}]"#, "json", None, 128).unwrap();
    assert_eq!(entries.len(), 3);
    assert_eq!(entries[0].author.as_deref(), Some("A"));
    assert_eq!(entries[1].author.as_deref(), Some("B"));
    assert_eq!(entries[2].text, "Two");
}
