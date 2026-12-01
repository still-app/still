use serde_json::json;
use wallpaper_plugin_sdk::{Plugin, WidgetBlock, WidgetContentRequest};

use crate::{WidgetQuotePlugin, quotes::parse_custom_quotes};

fn fixture_request() -> WidgetContentRequest {
    serde_json::from_str(include_str!("../tests/fixtures/quote.json")).expect("valid quote fixture")
}

#[test]
fn renders_curated_quote_and_advances_on_manual_nonce() {
    let plugin = WidgetQuotePlugin;
    let desc = plugin.widget().expect("widget description");
    desc.validate().unwrap();

    let mut request = fixture_request();
    let first = plugin.render_widget(&request).unwrap();
    first.validate(desc.max_blocks).unwrap();
    assert_eq!(first.next_refresh_seconds, Some(3600));
    assert!(matches!(first.blocks[0], WidgetBlock::Quote { .. }));
    assert!(matches!(first.blocks[1], WidgetBlock::Caption { .. }));

    // Deterministic for the same timestamp and nonce.
    assert_eq!(first, plugin.render_widget(&request).unwrap());

    request.refresh_nonce += 1;
    let second = plugin.render_widget(&request).unwrap();
    assert_ne!(first.blocks, second.blocks);
}

#[test]
fn parses_custom_quotes_and_respects_attribution_toggle() {
    let parsed = parse_custom_quotes(
        "\nStay curious — Ada | Notebook\nKeep going -- Sam\nPlain line only\n  \n",
    );
    assert_eq!(parsed.len(), 3);
    assert_eq!(parsed[0].text, "Stay curious");
    assert_eq!(parsed[0].author.as_deref(), Some("Ada"));
    assert_eq!(parsed[0].source.as_deref(), Some("Notebook"));
    assert_eq!(parsed[1].author.as_deref(), Some("Sam"));
    assert_eq!(parsed[1].source, None);
    assert_eq!(parsed[2].text, "Plain line only");
    assert_eq!(parsed[2].author, None);

    let plugin = WidgetQuotePlugin;
    let mut request = fixture_request();
    request.config.insert("collection".into(), json!("custom"));
    request.config.insert(
        "custom_quotes".into(),
        json!("Stay curious — Ada | Notebook"),
    );

    let with_attr = plugin.render_widget(&request).unwrap();
    assert_eq!(
        with_attr.blocks,
        vec![
            WidgetBlock::Quote {
                text: "Stay curious".into(),
                attribution: Some("Ada".into()),
            },
            WidgetBlock::Caption {
                text: "Notebook".into(),
            },
        ]
    );

    request
        .config
        .insert("show_attribution".into(), json!(false));
    let without_attr = plugin.render_widget(&request).unwrap();
    assert_eq!(
        without_attr.blocks,
        vec![WidgetBlock::Quote {
            text: "Stay curious".into(),
            attribution: None,
        }]
    );
}

#[test]
fn cadence_controls_next_refresh_seconds() {
    let plugin = WidgetQuotePlugin;
    for (cadence, minutes, expected) in [
        ("manual", 60, None),
        ("hourly", 60, Some(3600)),
        ("daily", 60, Some(86_400)),
        ("custom_minutes", 15, Some(900)),
        ("custom_minutes", 1, Some(60)),
        ("custom_minutes", 1440, Some(86_400)),
    ] {
        let mut request = fixture_request();
        request.config.insert("cadence".into(), json!(cadence));
        request
            .config
            .insert("interval_minutes".into(), json!(minutes));
        let result = plugin.render_widget(&request).unwrap();
        assert_eq!(result.next_refresh_seconds, expected);
    }
}

#[test]
fn omitted_cadence_matches_the_first_generic_select_option_without_changing_saved_values() {
    use wallpaper_plugin_sdk::ConfigFieldKind;
    let plugin = WidgetQuotePlugin;
    let field = plugin
        .config_schema()
        .fields
        .into_iter()
        .find(|field| field.key == "cadence")
        .unwrap();
    let ConfigFieldKind::Select { options } = field.kind else {
        panic!("cadence must be a select");
    };
    assert_eq!(options[0].value, "hourly");
    let mut request = fixture_request();
    request.config.remove("cadence");
    assert_eq!(
        plugin.render_widget(&request).unwrap().next_refresh_seconds,
        Some(3600)
    );
    request.config.insert("cadence".into(), json!("manual"));
    assert_eq!(
        plugin.render_widget(&request).unwrap().next_refresh_seconds,
        None
    );
}

#[test]
fn returns_honest_empty_state_when_custom_collection_is_empty() {
    let plugin = WidgetQuotePlugin;
    let mut request = fixture_request();
    request.config.insert("collection".into(), json!("custom"));
    request
        .config
        .insert("custom_quotes".into(), json!("   \n"));

    let en = plugin.render_widget(&request).unwrap();
    assert!(en.blocks.is_empty());
    assert_eq!(
        en.empty_state.as_ref().unwrap().title,
        "No custom quotes configured"
    );
    assert_eq!(en.next_refresh_seconds, None);

    request.locale = "zh-CN".into();
    let zh = plugin.render_widget(&request).unwrap();
    assert!(zh.blocks.is_empty());
    assert_eq!(zh.empty_state.as_ref().unwrap().title, "尚未添加自定义语录");
}

#[test]
fn declares_separate_subscription_and_import_inputs_without_network_access() {
    let plugin = WidgetQuotePlugin;
    let description = plugin.widget().unwrap();
    assert_eq!(description.text_inputs.len(), 2);
    let feeds = &description.text_inputs[0];
    assert_eq!(feeds.key, "feeds");
    assert!(feeds.allow_remote && !feeds.allow_import);
    assert_eq!(feeds.active_when.as_ref().unwrap().values, ["feed", "all"]);
    let imports = &description.text_inputs[1];
    assert_eq!(imports.key, "imports");
    assert!(!imports.allow_remote && imports.allow_import);
    assert_eq!(
        imports.active_when.as_ref().unwrap().values,
        ["imported", "all"]
    );
    assert!(plugin.manifest().allowed_hosts.is_empty());
}

#[test]
fn subscribed_and_imported_entries_use_only_the_chosen_collection() {
    use wallpaper_plugin_sdk::WidgetTextEntry;
    let plugin = WidgetQuotePlugin;
    let mut request = fixture_request();
    request.inputs.insert(
        "feeds".into(),
        vec![WidgetTextEntry {
            text: "A subscribed thought".into(),
            author: Some("Reader".into()),
            source: Some("Daily notes".into()),
            source_url: Some("https://example.org/notes/1".into()),
        }],
    );
    request.inputs.insert(
        "imports".into(),
        vec![WidgetTextEntry {
            text: "An imported line".into(),
            author: None,
            source: Some("My collection".into()),
            source_url: None,
        }],
    );
    for (collection, expected, source) in [
        ("feed", "A subscribed thought", "Daily notes"),
        ("imported", "An imported line", "My collection"),
    ] {
        request
            .config
            .insert("collection".into(), json!(collection));
        let result = plugin.render_widget(&request).unwrap();
        assert!(matches!(&result.blocks[0], WidgetBlock::Quote {text,..} if text == expected));
        assert!(matches!(&result.blocks[1], WidgetBlock::Caption {text} if text == source));
    }
    request.config.insert("collection".into(), json!("feed"));
    request.inputs.clear();
    let result = plugin.render_widget(&request).unwrap();
    assert!(result.blocks.is_empty());
    assert_eq!(result.next_refresh_seconds, Some(3600));
    assert_eq!(result.empty_state.unwrap().title, "No content loaded");
}

#[test]
fn picture_story_reuses_actual_wallpaper_context_and_translation_state() {
    use wallpaper_plugin_sdk::{WidgetBindingKind, WidgetWallpaperContext};
    let plugin = WidgetQuotePlugin;
    let mut request = fixture_request();
    request.config.insert("collection".into(), json!("story"));
    request.binding = WidgetBindingKind::CurrentWallpaper;
    request.wallpaper = Some(WidgetWallpaperContext {
        story_body: "Original description from the picture source.".into(),
        story_translated: Some("来源说明的译文。".into()),
        translation_active: false,
        author: "Photographer".into(),
        source_name: "Picture source".into(),
        source_page_url: Some("https://example.org/photo/1".into()),
        ..Default::default()
    });
    let original = plugin.render_widget(&request).unwrap();
    assert!(
        matches!(&original.blocks[0], WidgetBlock::Quote{text,..} if text == "Original description from the picture source.")
    );
    request.wallpaper.as_mut().unwrap().translation_active = true;
    let translated = plugin.render_widget(&request).unwrap();
    assert!(
        matches!(&translated.blocks[0], WidgetBlock::Quote{text,..} if text == "来源说明的译文。")
    );
    request.wallpaper.as_mut().unwrap().story_body.clear();
    request.wallpaper.as_mut().unwrap().story_translated = None;
    assert!(plugin.render_widget(&request).unwrap().blocks.is_empty());
}

#[test]
fn all_content_retains_original_urls_and_rejects_unbounded_host_input() {
    use crate::{QuoteConfig, content_pool};
    use wallpaper_plugin_sdk::WidgetTextEntry;
    let mut request = fixture_request();
    request.config.insert("collection".into(), json!("all"));
    request
        .config
        .insert("custom_quotes".into(), json!("My line — Me | Notebook"));
    let entry = WidgetTextEntry {
        text: "A source line".into(),
        author: None,
        source: Some("Subscription".into()),
        source_url: Some("https://example.org/entry".into()),
    };
    request
        .inputs
        .insert("feeds".into(), vec![entry.clone(), entry.clone()]);
    request.inputs.insert("imports".into(), vec![entry.clone()]);
    let cfg = QuoteConfig::parse(&request.config).unwrap();
    let pool = content_pool(&cfg, &request).unwrap();
    assert_eq!(pool.iter().filter(|v| v.text == "A source line").count(), 1);
    assert!(pool.iter().any(|v| v.text == "My line"));
    assert_eq!(
        pool.iter()
            .find(|v| v.text == "A source line")
            .unwrap()
            .source_url
            .as_deref(),
        Some("https://example.org/entry")
    );
    request.inputs.insert("feeds".into(), vec![entry; 129]);
    assert!(WidgetQuotePlugin.render_widget(&request).is_err());
}
