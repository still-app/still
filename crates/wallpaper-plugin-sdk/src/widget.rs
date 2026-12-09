//! Additive widget capability contract (API 1.12.0).
//!
//! Widgets separate content generation (pure Wasm) from display surfaces
//! (in-app cards, native desktop overlays). A widget module receives no WASI,
//! filesystem, or network imports; the host supplies bounded context only for
//! declared bindings and caches outputs by content hash so static widgets incur
//! zero background repaints.
use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::{PluginError, UiText, WidgetTextEntry, WidgetTextInputDefinition};

pub const WIDGET_API_VERSION: &str = "1.12.0";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PluginKind {
    Source,
    ImageProcessor,
    ContentPolicy,
    TextProcessor,
    Utility,
    Widget,
}

impl PluginKind {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Source => "source",
            Self::ImageProcessor => "image_processor",
            Self::ContentPolicy => "content_policy",
            Self::TextProcessor => "text_processor",
            Self::Utility => "utility",
            Self::Widget => "widget",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WidgetSurface {
    InApp,
    Desktop,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WidgetBindingKind {
    #[default]
    None,
    CurrentWallpaper,
    SelectedWallpaper,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum WidgetUpdatePolicy {
    Static,
    OnWallpaperChange,
    OnSelectionChange,
    Interval {
        min_seconds: u32,
        default_seconds: u32,
    },
    Daily,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct WidgetSize {
    pub width: u32,
    pub height: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WidgetDescription {
    pub default_title: UiText,
    pub supported_surfaces: Vec<WidgetSurface>,
    pub supported_bindings: Vec<WidgetBindingKind>,
    pub update_policy: WidgetUpdatePolicy,
    pub default_size: WidgetSize,
    #[serde(default)]
    pub supports_manual_refresh: bool,
    #[serde(default = "default_max_blocks")]
    pub max_blocks: u8,
    #[serde(default)]
    pub text_inputs: Vec<WidgetTextInputDefinition>,
}

fn default_max_blocks() -> u8 {
    8
}

impl WidgetDescription {
    pub fn validate(&self) -> Result<(), PluginError> {
        if self.text_inputs.len() > 4 {
            return Err(PluginError::InvalidConfig(
                "Widget supports at most four text inputs".into(),
            ));
        }
        let mut keys = std::collections::BTreeSet::new();
        for input in &self.text_inputs {
            input.validate()?;
            if !keys.insert(&input.key) {
                return Err(PluginError::InvalidConfig(
                    "Duplicate widget text input".into(),
                ));
            }
        }
        if self.default_title.is_empty()
            || self
                .default_title
                .values()
                .all(|value| value.trim().is_empty())
            || self.default_title.values().any(|value| value.len() > 200)
        {
            return Err(PluginError::InvalidConfig(
                "Widget requires a bounded default title".into(),
            ));
        }
        if self.supported_surfaces.is_empty() || self.supported_bindings.is_empty() {
            return Err(PluginError::InvalidConfig(
                "Widget must declare at least one surface and binding".into(),
            ));
        }
        if self.default_size.width < 120
            || self.default_size.width > 1920
            || self.default_size.height < 64
            || self.default_size.height > 1200
        {
            return Err(PluginError::InvalidConfig(
                "Widget default size is outside safe bounds".into(),
            ));
        }
        if self.max_blocks == 0 || self.max_blocks > 16 {
            return Err(PluginError::InvalidConfig(
                "Widget max_blocks must be between 1 and 16".into(),
            ));
        }
        if let WidgetUpdatePolicy::Interval {
            min_seconds,
            default_seconds,
        } = self.update_policy
            && (min_seconds < 60 || default_seconds < min_seconds || default_seconds > 86_400)
        {
            return Err(PluginError::InvalidConfig(
                "Widget interval policy requires min_seconds >= 60 and bounded default_seconds"
                    .into(),
            ));
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct WidgetWallpaperContext {
    pub asset_id: String,
    pub title: String,
    #[serde(default)]
    pub story_body: String,
    #[serde(default)]
    pub story_translated: Option<String>,
    #[serde(default)]
    pub translation_active: bool,
    #[serde(default)]
    pub author: String,
    #[serde(default)]
    pub credit: String,
    #[serde(default)]
    pub source_name: String,
    #[serde(default)]
    pub source_page_url: Option<String>,
    #[serde(default)]
    pub width: u32,
    #[serde(default)]
    pub height: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WidgetContentRequest {
    pub instance_id: String,
    #[serde(default)]
    pub config: BTreeMap<String, Value>,
    #[serde(default)]
    pub binding: WidgetBindingKind,
    #[serde(default)]
    pub locale: String,
    #[serde(default)]
    pub now_unix_seconds: i64,
    #[serde(default)]
    pub refresh_nonce: u64,
    #[serde(default)]
    pub wallpaper: Option<WidgetWallpaperContext>,
    #[serde(default)]
    pub inputs: BTreeMap<String, Vec<WidgetTextEntry>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum WidgetBlock {
    Heading {
        text: String,
    },
    Body {
        text: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        max_lines: Option<u8>,
    },
    Quote {
        text: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        attribution: Option<String>,
    },
    Caption {
        text: String,
    },
    Metadata {
        label: String,
        value: String,
    },
    Divider,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WidgetEmptyState {
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct WidgetContentResult {
    #[serde(default)]
    pub blocks: Vec<WidgetBlock>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub empty_state: Option<WidgetEmptyState>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub next_refresh_seconds: Option<u32>,
}

impl WidgetContentResult {
    pub fn validate(&self, max_blocks: u8) -> Result<(), PluginError> {
        let limit = usize::from(max_blocks.min(16));
        if self.blocks.len() > limit {
            return Err(PluginError::InvalidResponse(format!(
                "Widget returned {} blocks, exceeding limit {limit}",
                self.blocks.len()
            )));
        }
        if !self.blocks.is_empty() && self.empty_state.is_some() {
            return Err(PluginError::InvalidResponse(
                "Widget result cannot include both blocks and empty_state".into(),
            ));
        }
        let encoded = serde_json::to_vec(self)
            .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
        if encoded.len() > 64 * 1024 {
            return Err(PluginError::InvalidResponse(
                "Widget content result exceeds 64 KiB".into(),
            ));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn widget_description_and_result_enforce_bounds() {
        let description = WidgetDescription {
            default_title: BTreeMap::from([("en".into(), "Picture Story".into())]),
            supported_surfaces: vec![WidgetSurface::InApp, WidgetSurface::Desktop],
            supported_bindings: vec![
                WidgetBindingKind::CurrentWallpaper,
                WidgetBindingKind::SelectedWallpaper,
            ],
            update_policy: WidgetUpdatePolicy::OnWallpaperChange,
            default_size: WidgetSize {
                width: 360,
                height: 180,
            },
            supports_manual_refresh: false,
            max_blocks: 8,
            text_inputs: Vec::new(),
        };
        assert!(description.validate().is_ok());

        let invalid_interval = WidgetDescription {
            update_policy: WidgetUpdatePolicy::Interval {
                min_seconds: 10,
                default_seconds: 60,
            },
            ..description.clone()
        };
        assert!(invalid_interval.validate().is_err());

        let result = WidgetContentResult {
            blocks: vec![WidgetBlock::Heading {
                text: "Title".into(),
            }],
            empty_state: None,
            next_refresh_seconds: None,
        };
        assert!(result.validate(description.max_blocks).is_ok());

        let conflicting = WidgetContentResult {
            empty_state: Some(WidgetEmptyState {
                title: "Empty".into(),
                detail: None,
            }),
            ..result
        };
        assert!(conflicting.validate(description.max_blocks).is_err());
    }
}
