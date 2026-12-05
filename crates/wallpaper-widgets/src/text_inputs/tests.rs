use super::test_support::{Server, definition, entry};
use super::*;
use wallpaper_plugin_sdk::WidgetTextInputCondition;

fn imported(id: &str, texts: &[&str]) -> WidgetTextSource {
    WidgetTextSource::Imported {
        id: id.into(),
        label: id.into(),
        entries: texts.iter().map(|s| entry(s)).collect(),
    }
}

#[test]
fn source_queues_interleave_before_entry_limit_and_keep_distinct_original_urls() {
    let root = tempfile::tempdir().unwrap();
    let paths = PortablePaths::from_root(root.path());
    let mut definition = definition();
    definition.max_entries = 4;
    let sources = BTreeMap::from([(
        "texts".into(),
        vec![
            imported("a", &["a1", "a2", "a3", "a4"]),
            imported("b", &["b1", "b2"]),
            imported("c", &["c1"]),
        ],
    )]);
    let result = resolve(
        &paths,
        &[definition.clone()],
        &BTreeMap::new(),
        &sources,
        false,
    )
    .unwrap();
    assert_eq!(
        result.inputs["texts"]
            .iter()
            .map(|e| e.text.as_str())
            .collect::<Vec<_>>(),
        ["a1", "b1", "c1", "a2"]
    );
    let mut first = entry("Shared quote");
    first.source_url = Some("https://example.org/one#part".into());
    let mut second = first.clone();
    second.source_url = Some("https://example.org/two".into());
    let sources = BTreeMap::from([(
        "texts".into(),
        vec![
            WidgetTextSource::Imported {
                id: "one".into(),
                label: "One".into(),
                entries: vec![first.clone(), first],
            },
            WidgetTextSource::Imported {
                id: "two".into(),
                label: "Two".into(),
                entries: vec![second],
            },
        ],
    )]);
    let result = resolve(&paths, &[definition], &BTreeMap::new(), &sources, false).unwrap();
    assert_eq!(result.inputs["texts"].len(), 2);
    assert_ne!(
        result.inputs["texts"][0].source_url,
        result.inputs["texts"][1].source_url
    );
}

#[test]
fn byte_budget_applies_after_fair_merge_and_invalid_imports_are_rejected() {
    let queues = vec![
        VecDeque::from([entry("first"), entry(&"x".repeat(100))]),
        VecDeque::from([entry("second")]),
    ];
    let budget = serde_json::to_vec(&vec![entry("first"), entry("second")])
        .unwrap()
        .len();
    let result = interleave(queues, 4, budget).unwrap();
    assert_eq!(result, [entry("first"), entry("second")]);
    assert!(serde_json::to_vec(&result).unwrap().len() <= budget);
    let mut definition = definition();
    definition.max_bytes = 64;
    let source = imported("too-large", &[&"x".repeat(100)]);
    assert!(
        source
            .validate(Some(&definition))
            .unwrap_err()
            .contains("size limit")
    );
}

#[test]
fn inactive_input_declarations_make_no_requests_and_failure_status_is_source_specific() {
    let root = tempfile::tempdir().unwrap();
    let paths = PortablePaths::from_root(root.path());
    paths.ensure_layout().unwrap();
    let server = Server::new(b"A thought.");
    let mut definition = definition();
    definition.active_when = Some(WidgetTextInputCondition {
        config_key: "collection".into(),
        values: vec!["feed".into()],
    });
    let sources = BTreeMap::from([(
        "texts".into(),
        vec![WidgetTextSource::Remote {
            id: "remote".into(),
            label: "My subscription".into(),
            url: format!("{}/feed", server.base),
            format: "text".into(),
            refresh_seconds: 60,
        }],
    )]);
    let off = BTreeMap::from([("collection".into(), json!("curated"))]);
    assert!(
        resolve(&paths, &[definition.clone()], &off, &sources, true)
            .unwrap()
            .inputs
            .is_empty()
    );
    assert_eq!(server.count(), 0);
    let on = BTreeMap::from([("collection".into(), json!("feed"))]);
    resolve(&paths, &[definition.clone()], &on, &sources, false).unwrap();
    server.respond(503, b"offline", true, None);
    let failed = resolve(&paths, &[definition], &on, &sources, true).unwrap();
    assert_eq!(failed.inputs["texts"][0].text, "A thought.");
    assert_eq!(failed.statuses[0]["id"], "remote");
    assert_eq!(failed.statuses[0]["stale"], true);
    assert!(
        failed.statuses[0]["error"]
            .as_str()
            .unwrap()
            .contains("503"),
        "{:?}",
        failed.statuses
    );
}

#[test]
fn individually_valid_remote_collections_cannot_exceed_combined_wasm_input_budget() {
    let root = tempfile::tempdir().unwrap();
    let paths = PortablePaths::from_root(root.path());
    paths.ensure_layout().unwrap();
    let payload = serde_json::to_vec(
        &(0..128)
            .map(|i| entry(&format!("{i}:{}", "x".repeat(2000))))
            .collect::<Vec<_>>(),
    )
    .unwrap();
    assert!(payload.len() < 262_144);
    let server = Server::new(&payload);
    let mut definitions = Vec::new();
    let mut sources = BTreeMap::new();
    for n in 0..3 {
        let mut definition = definition();
        definition.key = format!("slot{n}");
        sources.insert(
            definition.key.clone(),
            vec![WidgetTextSource::Remote {
                id: format!("remote{n}"),
                label: format!("Remote {n}"),
                url: format!("{}/{n}", server.base),
                format: "json".into(),
                refresh_seconds: 60,
            }],
        );
        definitions.push(definition);
    }
    let error = match resolve(&paths, &definitions, &BTreeMap::new(), &sources, false) {
        Err(error) => error,
        Ok(_) => panic!("oversized combined input unexpectedly passed"),
    };
    assert!(error.contains("combined size limit"), "{error}");
    assert_eq!(server.count(), 3);
}

#[test]
#[ignore = "requires the explicitly built private widget-quote package, no external network"]
fn private_quote_wasm_uses_http_inputs_imports_cache_and_rejects_disabled_execution() {
    use super::super::{Command, execute};
    let package = std::path::PathBuf::from(
        std::env::var("STILL_WIDGET_QUOTE_PACKAGE").expect("private package path required"),
    );
    let root = tempfile::tempdir().unwrap();
    let paths = PortablePaths::from_root(root.path());
    paths.ensure_layout().unwrap();
    wallpaper_plugin_registry::install_package(&package, &paths.plugins, &paths.temporary).unwrap();
    let server = Server::new(br#"[{"text":"A real fixture download","author":"Fixture author","source":"Fixture notes","source_url":"https://example.org/entry"}]"#);
    let plugin = "org.wallpaper.widget.widget-quote";
    let request = |value: Value| {
        execute(
            root.path().into(),
            serde_json::from_value::<Command>(value).unwrap(),
        )
    };
    let mut instance = json!({"id":"fixture","plugin_id":plugin,"name":"Test widget","enabled":true,"binding":"none","surface":"in_app","config":{"collection":"feed"},"text_sources":{"feeds":[{"type":"remote","id":"feed1","label":"Fixture feed","url":format!("{}/feed", server.base),"format":"json","refresh_seconds":60}]}});
    request(json!({"command":"upsert_instance","instance":instance})).unwrap();
    let render = || json!({"command":"render_instance","instance_id":"fixture","locale":"en","now_unix_seconds":1234,"refresh_sources":false});
    assert!(request(render()).unwrap_err().contains("disabled"));
    assert_eq!(server.count(), 0);
    request(json!({"command":"set_plugin_enabled","plugin_id":plugin,"enabled":true})).unwrap();
    let first = request(render()).unwrap();
    assert_eq!(
        first["result"]["blocks"][0]["text"],
        "A real fixture download"
    );
    assert_eq!(server.count(), 1);
    let cached = request(render()).unwrap();
    assert_eq!(server.count(), 1);
    assert_eq!(cached["input_statuses"][0]["cache_hit"], true);
    server.respond(503, b"offline", true, None);
    let mut force = render();
    force["refresh_sources"] = json!(true);
    let stale = request(force).unwrap();
    assert_eq!(stale["result"]["blocks"], first["result"]["blocks"]);
    assert_eq!(stale["input_statuses"][0]["stale"], true);
    assert!(
        stale["input_statuses"][0]["error"]
            .as_str()
            .unwrap()
            .contains("503")
    );
    let file = root.path().join("quotes.xml");
    std::fs::write(&file, br#"<feed xmlns="http://www.w3.org/2005/Atom"><title>Imported notes</title><entry><content type="text">An imported story.</content><author><name>Reader</name></author></entry></feed>"#).unwrap();
    let imported = request(json!({"command":"import_text","plugin_id":plugin,"input_key":"imports","path":file,"format":"rss"})).unwrap();
    instance["config"]["collection"] = json!("imported");
    instance["text_sources"]["imports"] = json!([{"type":"imported","id":"import1","label":"Imported notes","entries":imported["entries"]}]);
    request(json!({"command":"upsert_instance","instance":instance})).unwrap();
    let imported_render = request(render()).unwrap();
    assert_eq!(
        imported_render["result"]["blocks"][0]["text"],
        "An imported story."
    );
    assert_eq!(server.count(), 2); // the inactive subscription was not refreshed.
    instance["enabled"] = json!(false);
    request(json!({"command":"upsert_instance","instance":instance})).unwrap();
    assert!(request(render()).unwrap_err().contains("disabled"));
    assert_eq!(server.count(), 2);
    if let Ok(path) = std::env::var("STILL_WIDGET_TEXT_REPORT") {
        std::fs::write(path, serde_json::to_vec_pretty(&json!({"network_requests":server.count(),"first":first,"cached":cached,"stale":stale,"imported":imported_render,"disabled_plugin_and_instance_rejected":true})).unwrap()).unwrap();
    }
}
