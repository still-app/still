use super::super::test_support::{Server, definition, entry};
use super::*;

#[test]
fn http_download_decode_cache_hit_and_failed_refresh_keep_truthful_stale_status() {
    let root = tempfile::tempdir().unwrap();
    let paths = PortablePaths::from_root(root.path());
    paths.ensure_layout().unwrap();
    let server = Server::new(br#"<rss><channel><title>Fixture notes</title><item><description>Read carefully.</description><author>Reader</author><link>/article</link></item></channel></rss>"#);
    let url = format!("{}/feed", server.base);
    let definition = definition();
    let first = load(&paths, &url, "rss", 60, &definition, false).unwrap();
    assert_eq!(first.entries[0].text, "Read carefully.");
    assert_eq!(
        first.entries[0].source_url.as_deref(),
        Some(format!("{}/article", server.base).as_str())
    );
    assert!(!first.cache_hit && !first.stale && first.error.is_none());
    assert_eq!(server.count(), 1);
    let hit = load(&paths, &url, "rss", 60, &definition, false).unwrap();
    assert!(hit.cache_hit && !hit.stale);
    assert_eq!(server.count(), 1);
    server.respond(503, b"temporarily unavailable", true, None);
    let stale = load(&paths, &url, "rss", 60, &definition, true).unwrap();
    assert_eq!(stale.entries, first.entries);
    assert!(stale.cache_hit && stale.stale);
    assert!(stale.error.unwrap().contains("503"));
    assert_eq!(server.count(), 2);
    server.respond(200, b"Updated thought.", true, None);
    let changed_format = load(&paths, &url, "text", 60, &definition, false).unwrap();
    assert_eq!(changed_format.entries[0].text, "Updated thought.");
    assert!(!changed_format.cache_hit);
    assert_eq!(server.count(), 3);
}

#[test]
fn invalid_cached_attribution_url_timestamp_and_identity_never_become_stale_content() {
    let root = tempfile::tempdir().unwrap();
    let paths = PortablePaths::from_root(root.path());
    paths.ensure_layout().unwrap();
    let server = Server::new(b"cached text");
    let url = format!("{}/feed", server.base);
    let definition = definition();
    load(&paths, &url, "text", 60, &definition, false).unwrap();
    let fingerprint = cache_identity(&url, "text", &definition);
    let path = paths
        .layout
        .cache
        .join("widget-text")
        .join(format!("{fingerprint}.json"));
    let original: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    server.respond(500, b"offline", true, None);
    for kind in ["author", "url", "time", "identity", "normalised_size"] {
        let mut corrupted = original.clone();
        match kind {
            "author" => corrupted["entries"][0]["author"] = serde_json::json!("x".repeat(1025)),
            "url" => corrupted["entries"][0]["source_url"] = serde_json::json!("file:///secret"),
            "time" => corrupted["fetched_at"] = serde_json::json!(u64::MAX),
            "identity" => corrupted["fingerprint"] = serde_json::json!("another-source"),
            "normalised_size" => {
                corrupted["entries"] = serde_json::json!(vec![entry(&"x".repeat(8192)); 40])
            }
            _ => unreachable!(),
        }
        fs::write(&path, serde_json::to_vec(&corrupted).unwrap()).unwrap();
        assert!(
            load(&paths, &url, "text", 60, &definition, true).is_err(),
            "{kind}"
        );
    }
}

#[test]
fn response_body_limits_wrong_documents_and_unsafe_redirects_are_rejected() {
    let root = tempfile::tempdir().unwrap();
    let paths = PortablePaths::from_root(root.path());
    paths.ensure_layout().unwrap();
    let server = Server::new(&vec![b'x'; 300]);
    let url = format!("{}/feed", server.base);
    let mut definition = definition();
    definition.max_bytes = 256;
    assert!(
        load(&paths, &url, "text", 60, &definition, false)
            .unwrap_err()
            .contains("size limit")
    );
    server.respond(200, &vec![b'x'; 300], false, None);
    let chunked_error = load(&paths, &url, "text", 60, &definition, false).unwrap_err();
    assert!(chunked_error.contains("size limit"), "{chunked_error}");
    server.respond(200, b"<html>not JSON</html>", true, None);
    assert!(
        load(&paths, &url, "json", 60, &definition, false)
            .unwrap_err()
            .contains("JSON")
    );
    server.respond(302, b"", true, Some("file:///private"));
    assert!(
        load(&paths, &url, "text", 60, &definition, false)
            .unwrap_err()
            .contains("HTTP(S)")
    );
    assert_eq!(server.count(), 4);
}

#[test]
fn expanded_normalised_payload_obeys_the_same_size_budget_as_downloaded_bytes() {
    let root = tempfile::tempdir().unwrap();
    let paths = PortablePaths::from_root(root.path());
    paths.ensure_layout().unwrap();
    let server = Server::new(br#"[{"text":"x","url":"/a"}]"#);
    let mut definition = definition();
    definition.max_bytes = 40;
    let error = load(
        &paths,
        &format!("{}/feed", server.base),
        "json",
        60,
        &definition,
        false,
    )
    .unwrap_err();
    assert!(error.contains("Normalised"), "{error}");
}
