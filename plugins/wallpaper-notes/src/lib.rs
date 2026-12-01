use serde_json::{Value, json};
use std::collections::BTreeMap;
use wallpaper_plugin_sdk::*;
pub struct WallpaperNotesPlugin;
fn field(key: &str, label: &str, kind: ConfigFieldKind, required: bool) -> ConfigField {
    ConfigField {
        key: key.into(),
        label: label.into(),
        description: None,
        required,
        sensitive: key == "private_value",
        kind,
    }
}
fn invalid(message: &str) -> PluginError {
    PluginError::InvalidConfig(message.into())
}
impl Plugin for WallpaperNotesPlugin {
    fn manifest(&self) -> PluginManifest {
        let mut value = PluginManifest::new(
            "org.wallpaper.utility.wallpaper-notes",
            "Text formatter example",
            env!("CARGO_PKG_VERSION"),
            "Still",
            "A developer utility example for formatting user-provided text with native UI fields and actions",
            std::iter::empty::<String>(),
        );
        value.api_version = PLUGIN_UI_REGIONS_API_VERSION.into();
        value
    }
    fn capabilities(&self) -> SourceCapabilities {
        SourceCapabilities::default()
    }
    fn config_schema(&self) -> ConfigSchema {
        ConfigSchema {
            version: 1,
            fields: vec![
                field(
                    "title",
                    "Heading",
                    ConfigFieldKind::Text {
                        default: Some("Text formatting example".into()),
                    },
                    true,
                ),
                field(
                    "note",
                    "Input text",
                    ConfigFieldKind::Text { default: None },
                    true,
                ),
                field(
                    "style",
                    "Format",
                    ConfigFieldKind::Select {
                        options: vec![
                            SelectOption {
                                value: "paragraph".into(),
                                label: "Paragraph".into(),
                            },
                            SelectOption {
                                value: "lines".into(),
                                label: "Compact lines".into(),
                            },
                        ],
                    },
                    true,
                ),
                field(
                    "include_credit",
                    "Append a footer",
                    ConfigFieldKind::Toggle { default: false },
                    false,
                ),
                field(
                    "credit",
                    "Footer text",
                    ConfigFieldKind::Text { default: None },
                    false,
                ),
                field(
                    "remember_private_value",
                    "Try private storage",
                    ConfigFieldKind::Toggle { default: false },
                    false,
                ),
                field(
                    "private_value",
                    "Private value",
                    ConfigFieldKind::SecretReference,
                    false,
                ),
                field(
                    "preview",
                    "Formatted text",
                    ConfigFieldKind::Text { default: None },
                    false,
                ),
            ],
        }
    }
    fn config_ui_schema(&self) -> ConfigUiSchema {
        ConfigUiSchema {
            card: self
                .config_schema()
                .fields
                .into_iter()
                .map(|field| CardConfigItem::new(field.key, CardFieldWidth::Full))
                .collect(),
        }
    }
    fn ui(&self) -> Option<UiExtension> {
        Some(
            serde_json::from_str(include_str!("../tests/fixtures/ui.json"))
                .expect("checked bundled UI"),
        )
    }
    fn validate_config(&self, config: &BTreeMap<String, Value>) -> Result<(), PluginError> {
        let ui = self.ui().ok_or(PluginError::Unsupported)?;
        validate_ui_config(&ui, &self.config_schema(), config, true)?;
        let style = config
            .get("style")
            .and_then(Value::as_str)
            .unwrap_or("paragraph");
        if !["paragraph", "lines"].contains(&style) {
            return Err(invalid("Unknown text format"));
        }
        Ok(())
    }
    fn run_ui_action(&self, request: &UiActionRequest) -> Result<UiActionResult, PluginError> {
        self.validate_config(&request.config)?;
        let text = |key: &str| {
            request
                .config
                .get(key)
                .and_then(Value::as_str)
                .unwrap_or("")
                .trim()
        };
        let preview = match request.action_id.as_str() {
            "clear_preview" => String::new(),
            "format" => {
                let note = text("note")
                    .split_whitespace()
                    .collect::<Vec<_>>()
                    .join(" ");
                let delimiter = if text("style") == "lines" {
                    "\n"
                } else {
                    "\n\n"
                };
                let mut result = format!("{}{delimiter}{note}", text("title"));
                if request.config.get("include_credit") == Some(&Value::Bool(true)) {
                    result.push_str(&format!("\n— {}", text("credit")));
                }
                result
            }
            _ => return Err(invalid("Unknown text action")),
        };
        Ok(UiActionResult {
            message: "Formatted text saved".into(),
            config_patch: BTreeMap::from([("preview".into(), json!(preview))]),
        })
    }
}
#[cfg(target_arch = "wasm32")]
wallpaper_plugin_sdk::export_source_plugin!(WallpaperNotesPlugin);
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn example_formats_text_and_footer_without_accessing_private_values() {
        let request: UiActionRequest =
            serde_json::from_str(include_str!("../tests/fixtures/note.json")).unwrap();
        let plugin = WallpaperNotesPlugin;
        plugin
            .ui()
            .unwrap()
            .validate(&plugin.config_schema())
            .unwrap();
        let result = plugin.run_ui_action(&request).unwrap();
        assert_eq!(
            result.config_patch["preview"],
            "Example draft\n\nMultiple spaces become readable.\n— Optional footer"
        );
        assert!(
            plugin
                .ui()
                .unwrap()
                .pages
                .iter()
                .all(|page| page.placement != UiPlacement::Region)
        );
    }
    #[test]
    fn only_active_branch_requires_its_private_value() {
        let plugin = WallpaperNotesPlugin;
        let mut request: UiActionRequest =
            serde_json::from_str(include_str!("../tests/fixtures/note.json")).unwrap();
        request
            .config
            .insert("remember_private_value".into(), Value::Bool(true));
        assert!(plugin.validate_config(&request.config).is_err());
        request.config.insert(
            "private_value".into(),
            Value::String("opaque-reference".into()),
        );
        let result = plugin.run_ui_action(&request).unwrap();
        assert!(
            !serde_json::to_string(&result)
                .unwrap()
                .contains("opaque-reference")
        );
    }
}
