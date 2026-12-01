use std::collections::BTreeMap;

use serde_json::Value;
use wallpaper_plugin_sdk::{
    CardConfigItem, CardFieldWidth, ConfigField, ConfigFieldKind, ConfigSchema, ConfigUiSchema,
    Plugin, PluginError, PluginManifest, SourceCapabilities, WIDGET_API_VERSION, WidgetBindingKind,
    WidgetBlock, WidgetContentRequest, WidgetContentResult, WidgetDescription, WidgetEmptyState,
    WidgetSize, WidgetSurface, WidgetUpdatePolicy, WidgetWallpaperContext,
};

const DEFAULT_MAX_STORY_LINES: u8 = 6;
const MIN_STORY_LINES: u8 = 1;
const MAX_STORY_LINES: u8 = 24;

pub struct WidgetStoryPlugin;

#[derive(Debug, Clone, Copy)]
struct StoryConfig {
    show_title: bool,
    show_story: bool,
    prefer_translation: bool,
    show_original_with_translation: bool,
    show_credit: bool,
    max_story_lines: u8,
}

impl StoryConfig {
    fn parse(config: &BTreeMap<String, Value>) -> Result<Self, PluginError> {
        Ok(Self {
            show_title: parse_bool(config, "show_title", true)?,
            show_story: parse_bool(config, "show_story", true)?,
            prefer_translation: parse_bool(config, "prefer_translation", true)?,
            show_original_with_translation: parse_bool(
                config,
                "show_original_with_translation",
                false,
            )?,
            show_credit: parse_bool(config, "show_credit", true)?,
            max_story_lines: parse_max_story_lines(config)?,
        })
    }
}

fn invalid(msg: impl Into<String>) -> PluginError {
    PluginError::InvalidConfig(msg.into())
}

fn parse_bool(
    config: &BTreeMap<String, Value>,
    key: &str,
    default: bool,
) -> Result<bool, PluginError> {
    match config.get(key) {
        None | Some(Value::Null) => Ok(default),
        Some(Value::Bool(value)) => Ok(*value),
        Some(_) => Err(invalid(format!("{key} must be a boolean"))),
    }
}

fn parse_max_story_lines(config: &BTreeMap<String, Value>) -> Result<u8, PluginError> {
    let Some(value) = config.get("max_story_lines").filter(|v| !v.is_null()) else {
        return Ok(DEFAULT_MAX_STORY_LINES);
    };
    let n = value
        .as_f64()
        .ok_or_else(|| invalid("max_story_lines must be a number"))?;
    if !n.is_finite() || n < f64::from(MIN_STORY_LINES) || n > f64::from(MAX_STORY_LINES) {
        return Err(invalid(format!(
            "max_story_lines must be between {MIN_STORY_LINES} and {MAX_STORY_LINES}"
        )));
    }
    Ok(n.round() as u8)
}

fn field(key: &str, label: &str, description: &str, kind: ConfigFieldKind) -> ConfigField {
    ConfigField {
        key: key.into(),
        label: label.into(),
        description: Some(description.into()),
        required: false,
        sensitive: false,
        kind,
    }
}

fn toggle(key: &str, label: &str, description: &str, default: bool) -> ConfigField {
    field(key, label, description, ConfigFieldKind::Toggle { default })
}

fn empty_result(title: &str, detail: &str) -> WidgetContentResult {
    WidgetContentResult {
        blocks: Vec::new(),
        empty_state: Some(WidgetEmptyState {
            title: title.into(),
            detail: Some(detail.into()),
        }),
        next_refresh_seconds: None,
    }
}

fn format_credit(wallpaper: &WidgetWallpaperContext) -> Option<String> {
    let (author, credit, source) = (
        wallpaper.author.trim(),
        wallpaper.credit.trim(),
        wallpaper.source_name.trim(),
    );
    let mut parts: Vec<&str> = Vec::new();
    if !credit.is_empty() {
        if !author.is_empty()
            && !credit
                .to_ascii_lowercase()
                .contains(&author.to_ascii_lowercase())
        {
            parts.push(author);
        }
        parts.push(credit);
    } else if !author.is_empty() {
        parts.push(author);
    }
    if !source.is_empty() {
        let lower = source.to_ascii_lowercase();
        if !parts
            .iter()
            .any(|p| p.to_ascii_lowercase().contains(&lower))
        {
            parts.push(source);
        }
    }
    (!parts.is_empty()).then(|| parts.join(" · "))
}

impl Plugin for WidgetStoryPlugin {
    fn manifest(&self) -> PluginManifest {
        let mut manifest = PluginManifest::new(
            "org.wallpaper.widget.widget-story",
            "Picture Story Widget",
            env!("CARGO_PKG_VERSION"),
            "Still",
            "Displays the title, story, optional translation, and credit of the current or selected wallpaper.",
            std::iter::empty::<String>(),
        );
        manifest.api_version = WIDGET_API_VERSION.into();
        manifest
    }

    fn widget(&self) -> Option<WidgetDescription> {
        Some(WidgetDescription {
            default_title: BTreeMap::from([
                ("en".into(), "Picture Story".into()),
                ("zh".into(), "图片故事".into()),
            ]),
            supported_surfaces: vec![WidgetSurface::InApp, WidgetSurface::Desktop],
            supported_bindings: vec![
                WidgetBindingKind::CurrentWallpaper,
                WidgetBindingKind::SelectedWallpaper,
            ],
            update_policy: WidgetUpdatePolicy::OnWallpaperChange,
            default_size: WidgetSize {
                width: 400,
                height: 240,
            },
            supports_manual_refresh: false,
            max_blocks: 8,
            text_inputs: Vec::new(),
        })
    }

    fn capabilities(&self) -> SourceCapabilities {
        SourceCapabilities::default()
    }

    fn config_schema(&self) -> ConfigSchema {
        ConfigSchema {
            version: 1,
            fields: vec![
                toggle(
                    "show_title",
                    "Show title",
                    "Display the wallpaper title as a heading.",
                    true,
                ),
                toggle(
                    "show_story",
                    "Show story",
                    "Display the wallpaper description or story.",
                    true,
                ),
                toggle(
                    "prefer_translation",
                    "Prefer translation",
                    "Show the translated story when an active translation is available.",
                    true,
                ),
                toggle(
                    "show_original_with_translation",
                    "Show original with translation",
                    "Include the original story below the translated text.",
                    false,
                ),
                toggle(
                    "show_credit",
                    "Show credit",
                    "Display author, credit, and source attribution.",
                    true,
                ),
                field(
                    "max_story_lines",
                    "Maximum story lines",
                    "Maximum visible lines per story block (1 to 24).",
                    ConfigFieldKind::Number {
                        default: Some(f64::from(DEFAULT_MAX_STORY_LINES)),
                    },
                ),
            ],
        }
    }

    fn config_ui_schema(&self) -> ConfigUiSchema {
        ConfigUiSchema {
            card: [
                "show_title",
                "show_story",
                "prefer_translation",
                "show_original_with_translation",
                "show_credit",
                "max_story_lines",
            ]
            .into_iter()
            .map(|key| CardConfigItem::new(key, CardFieldWidth::Full))
            .collect(),
        }
    }

    fn validate_config(&self, config: &BTreeMap<String, Value>) -> Result<(), PluginError> {
        StoryConfig::parse(config).map(|_| ())
    }

    fn render_widget(
        &self,
        request: &WidgetContentRequest,
    ) -> Result<WidgetContentResult, PluginError> {
        let cfg = StoryConfig::parse(&request.config)?;
        let zh = request.locale.trim().to_ascii_lowercase().starts_with("zh");

        let Some(wallpaper) = &request.wallpaper else {
            return Ok(match (request.binding, zh) {
                (WidgetBindingKind::SelectedWallpaper, true) => empty_result(
                    "尚未选中壁纸",
                    "在图库中选择一张壁纸后，这里会显示它的故事与署名信息。",
                ),
                (WidgetBindingKind::SelectedWallpaper, false) => empty_result(
                    "No wallpaper selected",
                    "Select a wallpaper in the library to view its story and attribution.",
                ),
                (_, true) => empty_result(
                    "当前没有展示中的壁纸",
                    "应用一张壁纸后，这里会显示它的故事与署名信息。",
                ),
                (_, false) => empty_result(
                    "No active wallpaper",
                    "Apply a wallpaper to display its story and attribution here.",
                ),
            });
        };

        let mut blocks = Vec::new();
        let title = wallpaper.title.trim();
        if cfg.show_title && !title.is_empty() {
            blocks.push(WidgetBlock::Heading { text: title.into() });
        }

        if cfg.show_story {
            let original = wallpaper.story_body.trim();
            let translated = wallpaper
                .story_translated
                .as_deref()
                .map(str::trim)
                .filter(|text| !text.is_empty());

            if cfg.prefer_translation
                && wallpaper.translation_active
                && let Some(translated_text) = translated
            {
                blocks.push(WidgetBlock::Body {
                    text: translated_text.into(),
                    max_lines: Some(cfg.max_story_lines),
                });
                if cfg.show_original_with_translation
                    && !original.is_empty()
                    && original != translated_text
                {
                    blocks.push(WidgetBlock::Divider);
                    blocks.push(WidgetBlock::Caption {
                        text: if zh { "原文" } else { "Original" }.into(),
                    });
                    blocks.push(WidgetBlock::Body {
                        text: original.into(),
                        max_lines: Some(cfg.max_story_lines),
                    });
                }
            } else if !original.is_empty() {
                blocks.push(WidgetBlock::Body {
                    text: original.into(),
                    max_lines: Some(cfg.max_story_lines),
                });
            }
        }

        if cfg.show_credit
            && let Some(credit_line) = format_credit(wallpaper)
        {
            blocks.push(WidgetBlock::Caption { text: credit_line });
        }

        if blocks.is_empty() {
            return Ok(if zh {
                empty_result("暂无图片故事", "当前壁纸未提供标题、故事说明或署名信息。")
            } else {
                empty_result(
                    "No story available",
                    "This wallpaper does not include a title, story, or attribution.",
                )
            });
        }

        Ok(WidgetContentResult {
            blocks,
            empty_state: None,
            next_refresh_seconds: None,
        })
    }
}

#[cfg(target_arch = "wasm32")]
wallpaper_plugin_sdk::export_source_plugin!(WidgetStoryPlugin);

#[cfg(test)]
mod tests;
