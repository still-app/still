use serde_json::json;
use wallpaper_plugin_sdk::{
    Plugin, WidgetBindingKind, WidgetBlock, WidgetContentRequest, WidgetWallpaperContext,
};

use crate::WidgetStoryPlugin;

fn fixture_request() -> WidgetContentRequest {
    serde_json::from_str(include_str!("../tests/fixtures/story.json")).expect("valid story fixture")
}

#[test]
fn renders_current_translated_story_and_deduplicated_credit() {
    let plugin = WidgetStoryPlugin;
    let desc = plugin.widget().expect("widget description");
    desc.validate().unwrap();

    let request = fixture_request();
    let result = plugin.render_widget(&request).unwrap();
    result.validate(desc.max_blocks).unwrap();

    assert!(result.empty_state.is_none());
    assert_eq!(result.blocks.len(), 3);
    assert_eq!(
        result.blocks[0],
        WidgetBlock::Heading {
            text: "Aurora Over Kirkjufell".into()
        }
    );
    assert_eq!(
        result.blocks[1],
        WidgetBlock::Body {
            text: "绿色的太阳风极光在冰岛斯奈山半岛教会山的火山轮廓上空缓缓舞动。".into(),
            max_lines: Some(6),
        }
    );
    assert_eq!(
        result.blocks[2],
        WidgetBlock::Caption {
            text: "Photo by A. Lindqvist · NASA APOD".into()
        }
    );
}

#[test]
fn shows_original_alongside_translation_when_enabled() {
    let plugin = WidgetStoryPlugin;
    let mut request = fixture_request();
    request.locale = "zh-CN".into();
    request
        .config
        .insert("show_original_with_translation".into(), json!(true));

    let result = plugin.render_widget(&request).unwrap();
    result
        .validate(plugin.widget().unwrap().max_blocks)
        .unwrap();
    assert_eq!(result.blocks.len(), 6);
    assert_eq!(result.blocks[2], WidgetBlock::Divider);
    assert_eq!(
        result.blocks[3],
        WidgetBlock::Caption {
            text: "原文".into()
        }
    );
    assert!(matches!(result.blocks[4], WidgetBlock::Body { .. }));
}

#[test]
fn falls_back_to_original_for_selected_wallpaper_when_translation_disabled_or_inactive() {
    let plugin = WidgetStoryPlugin;
    let mut request = fixture_request();
    request.binding = WidgetBindingKind::SelectedWallpaper;
    request
        .config
        .insert("prefer_translation".into(), json!(false));

    let result = plugin.render_widget(&request).unwrap();
    assert!(matches!(
        &result.blocks[1],
        WidgetBlock::Body { text, .. } if text.starts_with("Green ribbons")
    ));

    request
        .config
        .insert("prefer_translation".into(), json!(true));
    request.wallpaper.as_mut().unwrap().translation_active = false;
    let inactive = plugin.render_widget(&request).unwrap();
    assert!(matches!(
        &inactive.blocks[1],
        WidgetBlock::Body { text, .. } if text.starts_with("Green ribbons")
    ));
}

#[test]
fn returns_honest_empty_state_when_wallpaper_or_metadata_missing() {
    let plugin = WidgetStoryPlugin;
    let mut request = fixture_request();
    request.wallpaper = None;
    request.binding = WidgetBindingKind::SelectedWallpaper;
    request.locale = "zh".into();
    let no_selection = plugin.render_widget(&request).unwrap();
    assert!(no_selection.blocks.is_empty());
    assert_eq!(
        no_selection.empty_state.as_ref().unwrap().title,
        "尚未选中壁纸"
    );

    request.locale = "en".into();
    request.binding = WidgetBindingKind::CurrentWallpaper;
    let no_active = plugin.render_widget(&request).unwrap();
    assert!(no_active.blocks.is_empty());
    assert_eq!(
        no_active.empty_state.as_ref().unwrap().title,
        "No active wallpaper"
    );

    request.wallpaper = Some(WidgetWallpaperContext {
        asset_id: "blank-1".into(),
        ..Default::default()
    });
    let blank = plugin.render_widget(&request).unwrap();
    assert!(blank.blocks.is_empty());
    assert_eq!(
        blank.empty_state.as_ref().unwrap().title,
        "No story available"
    );
}

#[test]
fn validates_config_bounds() {
    let plugin = WidgetStoryPlugin;
    let mut request = fixture_request();
    request.config.insert("max_story_lines".into(), json!(0));
    assert!(plugin.validate_config(&request.config).is_err());

    request.config.insert("max_story_lines".into(), json!(25));
    assert!(plugin.validate_config(&request.config).is_err());

    request.config.insert("max_story_lines".into(), json!(8));
    assert!(plugin.validate_config(&request.config).is_ok());
}
