use std::collections::BTreeMap;

use super::text_inputs::{model::WidgetTextSource, validate_sources};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};
use wallpaper_plugin_sdk::{WidgetBindingKind, WidgetSurface};
use wallpaper_storage::Database;

const SETTING_KEY: &str = "widgets.state";
const MAX_STATE_BYTES: usize = 512 * 1024;
const MAX_INSTANCES: usize = 32;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct WidgetStyle {
    pub font_family: String,
    pub font_size: f64,
    pub text_color: String,
    pub background_color: String,
    pub background_opacity: f64,
    pub border_color: String,
    pub border_width: f64,
    pub border_radius: f64,
    pub shadow_enabled: bool,
    pub shadow_blur: f64,
    pub shadow_opacity: f64,
    pub glass: bool,
    pub padding: f64,
    pub alignment: String,
    pub effects: BTreeMap<String, Value>,
}

impl Default for WidgetStyle {
    fn default() -> Self {
        Self {
            font_family: String::new(),
            font_size: 16.0,
            text_color: "#FFF4F6F8".into(),
            background_color: "#FF182029".into(),
            background_opacity: 0.68,
            border_color: "#2EFFFFFF".into(),
            border_width: 1.0,
            border_radius: 0.0,
            shadow_enabled: false,
            shadow_blur: 0.0,
            shadow_opacity: 0.0,
            glass: true,
            padding: 24.0,
            alignment: "left".into(),
            effects: BTreeMap::new(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct WidgetPlacement {
    pub display_id: Option<String>,
    pub anchor: String,
    pub offset_x: f64,
    pub offset_y: f64,
    pub width: f64,
    pub height: f64,
    pub layer: String,
    pub locked: bool,
    pub click_through: bool,
}

impl Default for WidgetPlacement {
    fn default() -> Self {
        Self {
            display_id: None,
            anchor: "bottom_left".into(),
            offset_x: 36.0,
            offset_y: 48.0,
            width: 400.0,
            height: 196.0,
            layer: "desktop_bottom".into(),
            locked: false,
            click_through: false,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WidgetInstance {
    pub id: String,
    pub plugin_id: String,
    pub name: String,
    #[serde(default = "default_true")]
    pub enabled: bool,
    #[serde(default)]
    pub binding: WidgetBindingKind,
    #[serde(default = "default_surface")]
    pub surface: String,
    #[serde(default)]
    pub config: BTreeMap<String, Value>,
    #[serde(default)]
    pub text_sources: BTreeMap<String, Vec<WidgetTextSource>>,
    #[serde(default)]
    pub style: WidgetStyle,
    #[serde(default)]
    pub placement: WidgetPlacement,
}

fn default_true() -> bool {
    true
}

fn default_surface() -> String {
    "in_app".into()
}

impl WidgetInstance {
    pub fn validate(&self) -> Result<(), String> {
        validate_sources(&self.text_sources, None)?;
        if self.id.is_empty()
            || self.id.len() > 80
            || !self
                .id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
        {
            return Err("Invalid widget instance ID".into());
        }
        if self.plugin_id.is_empty() || self.plugin_id.len() > 160 {
            return Err("Invalid widget plugin ID".into());
        }
        if self.name.trim().is_empty() || self.name.len() > 120 {
            return Err("Widget name must be 1 to 120 characters".into());
        }
        if !matches!(self.surface.as_str(), "in_app" | "desktop" | "both") {
            return Err("Widget surface must be in_app, desktop, or both".into());
        }
        if !self.style.font_size.is_finite()
            || !(8.0..=72.0).contains(&self.style.font_size)
            || !self.style.background_opacity.is_finite()
            || !(0.0..=1.0).contains(&self.style.background_opacity)
            || !self.style.border_width.is_finite()
            || !(0.0..=8.0).contains(&self.style.border_width)
            || !self.style.border_radius.is_finite()
            || !(0.0..=48.0).contains(&self.style.border_radius)
            || !self.style.padding.is_finite()
            || !(0.0..=64.0).contains(&self.style.padding)
            || !matches!(self.style.alignment.as_str(), "left" | "center" | "right")
        {
            return Err("Widget style values are out of safe bounds".into());
        }
        if !self.placement.width.is_finite()
            || !(120.0..=2400.0).contains(&self.placement.width)
            || !self.placement.height.is_finite()
            || !(64.0..=1600.0).contains(&self.placement.height)
            || !self.placement.offset_x.is_finite()
            || !self.placement.offset_y.is_finite()
            || !matches!(
                self.placement.anchor.as_str(),
                "top_left"
                    | "top_center"
                    | "top_right"
                    | "center_left"
                    | "center"
                    | "center_right"
                    | "bottom_left"
                    | "bottom_center"
                    | "bottom_right"
            )
            || !matches!(
                self.placement.layer.as_str(),
                "desktop_bottom" | "normal" | "always_on_top"
            )
        {
            return Err("Widget placement values are out of safe bounds".into());
        }
        Ok(())
    }

    pub fn supports_surface(&self, supported: &[WidgetSurface]) -> bool {
        match self.surface.as_str() {
            "in_app" => supported.contains(&WidgetSurface::InApp),
            "desktop" => supported.contains(&WidgetSurface::Desktop),
            "both" => {
                supported.contains(&WidgetSurface::InApp)
                    && supported.contains(&WidgetSurface::Desktop)
            }
            _ => false,
        }
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct WidgetsState {
    pub enabled_plugins: BTreeMap<String, bool>,
    pub instances: Vec<WidgetInstance>,
    pub revision: String,
}

impl WidgetsState {
    pub fn revision_token(&self) -> &str {
        if self.revision.is_empty() {
            "initial"
        } else {
            &self.revision
        }
    }

    pub fn plugin_enabled(&self, plugin_id: &str) -> bool {
        self.enabled_plugins
            .get(plugin_id)
            .copied()
            .unwrap_or(false)
    }
}

pub fn load(database: &Database) -> Result<WidgetsState, String> {
    database
        .setting(SETTING_KEY)
        .map_err(|error| error.to_string())?
        .map(|raw| {
            if raw.len() > MAX_STATE_BYTES {
                return Err("Widgets state exceeds 512 KiB".into());
            }
            serde_json::from_str(&raw).map_err(|_| "Invalid widgets state".into())
        })
        .unwrap_or_else(|| Ok(WidgetsState::default()))
}

pub fn save(
    database: &Database,
    expected_revision: Option<&str>,
    state: &mut WidgetsState,
) -> Result<String, String> {
    if state.instances.len() > MAX_INSTANCES {
        return Err(format!("Cannot exceed {MAX_INSTANCES} widget instances"));
    }
    let current = load(database)?;
    if let Some(expected) = expected_revision
        && expected != current.revision_token()
    {
        return Err("Widget settings changed; reload before saving".into());
    }
    state.revision.clear();
    let payload = serde_json::to_vec(state).map_err(|error| error.to_string())?;
    let next_revision = format!("{:x}", Sha256::digest(&payload));
    state.revision = next_revision.clone();
    let serialized = serde_json::to_string(state).map_err(|error| error.to_string())?;
    if serialized.len() > MAX_STATE_BYTES {
        return Err("Widgets state exceeds 512 KiB".into());
    }
    database
        .set_setting(SETTING_KEY, &serialized)
        .map_err(|error| error.to_string())?;
    Ok(next_revision)
}
