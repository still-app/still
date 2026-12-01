use std::collections::BTreeMap;

use serde_json::Value;
use wallpaper_plugin_sdk::*;

pub struct ExampleWidgetPlugin;

fn text_field(key: &str, label: &str, default: Option<&str>) -> ConfigField {
    ConfigField {
        key: key.into(),
        label: label.into(),
        description: None,
        required: false,
        sensitive: false,
        kind: ConfigFieldKind::Text {
            default: default.map(str::to_string),
        },
    }
}

impl Plugin for ExampleWidgetPlugin {
    fn manifest(&self) -> PluginManifest {
        let mut manifest = PluginManifest::new(
            "org.wallpaper.widget.example",
            "Example Widget",
            env!("CARGO_PKG_VERSION"),
            "Your Name",
            "Minimal third-party widget template for Still API 1.12.0.",
            std::iter::empty::<String>(),
        );
        manifest.api_version = WIDGET_API_VERSION.into();
        manifest
    }

    fn widget(&self) -> Option<WidgetDescription> {
        Some(WidgetDescription {
            default_title: BTreeMap::from([("en".into(), "Example Widget".into())]),
            supported_surfaces: vec![WidgetSurface::InApp, WidgetSurface::Desktop],
            supported_bindings: vec![WidgetBindingKind::None],
            update_policy: WidgetUpdatePolicy::Static,
            default_size: WidgetSize { width: 320, height: 140 },
            supports_manual_refresh: false,
            max_blocks: 4,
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
                text_field("heading", "Heading", Some("Focus")),
                text_field("message", "Message", None),
            ],
        }
    }

    fn config_ui_schema(&self) -> ConfigUiSchema {
        ConfigUiSchema {
            card: vec![
                CardConfigItem::new("heading", CardFieldWidth::Full),
                CardConfigItem::new("message", CardFieldWidth::Full),
            ],
        }
    }

    fn validate_config(&self, config: &BTreeMap<String, Value>) -> Result<(), PluginError> {
        for key in ["heading", "message"] {
            if let Some(value) = config.get(key)
                && !value.is_null()
                && !value.is_string()
            {
                return Err(PluginError::InvalidConfig(format!("{key} must be a string")));
            }
        }
        Ok(())
    }

    fn render_widget(&self, request: &WidgetContentRequest) -> Result<WidgetContentResult, PluginError> {
        self.validate_config(&request.config)?;
        let get = |k| request.config.get(k).and_then(Value::as_str).map(str::trim).unwrap_or("");
        let mut blocks = Vec::new();
        if !get("heading").is_empty() {
            blocks.push(WidgetBlock::Heading { text: get("heading").into() });
        }
        if !get("message").is_empty() {
            blocks.push(WidgetBlock::Body { text: get("message").into(), max_lines: Some(4) });
        }
        let empty_state = blocks.is_empty().then(|| WidgetEmptyState {
            title: "Nothing to display".into(),
            detail: Some("Enter a heading or message in widget settings.".into()),
        });
        Ok(WidgetContentResult { blocks, empty_state, next_refresh_seconds: None })
    }
}

wallpaper_plugin_sdk::export_source_plugin!(ExampleWidgetPlugin);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn renders_fixture_blocks() {
        let plugin = ExampleWidgetPlugin;
        let desc = plugin.widget().unwrap();
        desc.validate().unwrap();
        let req: WidgetContentRequest =
            serde_json::from_str(include_str!("../tests/fixtures/request.json")).unwrap();
        let result = plugin.render_widget(&req).unwrap();
        result.validate(desc.max_blocks).unwrap();
        assert_eq!(result.blocks.len(), 2);
    }
}
