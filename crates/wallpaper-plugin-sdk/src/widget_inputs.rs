//! Declarative, host-mediated text collections. Widgets never receive file or network access.
use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::{PluginError, UiText};

pub const WIDGET_TEXT_INPUT_API_VERSION: &str = "1.13.0";

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WidgetTextEntry {
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub author: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source_url: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WidgetTextInputCondition {
    pub config_key: String,
    pub values: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WidgetTextInputDefinition {
    pub key: String,
    pub label: UiText,
    pub formats: Vec<String>,
    pub allow_remote: bool,
    pub allow_import: bool,
    pub max_bytes: u32,
    pub max_entries: u16,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub active_when: Option<WidgetTextInputCondition>,
}

impl WidgetTextInputDefinition {
    pub fn active(&self, config: &BTreeMap<String, Value>) -> bool {
        self.active_when.as_ref().is_none_or(|condition| {
            config
                .get(&condition.config_key)
                .and_then(Value::as_str)
                .is_some_and(|value| condition.values.iter().any(|allowed| allowed == value))
        })
    }

    pub fn validate(&self) -> Result<(), PluginError> {
        let valid_key = !self.key.is_empty()
            && self.key.len() <= 80
            && self
                .key
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'));
        if !valid_key
            || self.label.is_empty()
            || self.label.values().any(|v| v.len() > 200)
            || (!self.allow_remote && !self.allow_import)
            || self.max_bytes == 0
            || self.max_bytes > 262_144
            || self.max_entries == 0
            || self.max_entries > 256
            || self.formats.is_empty()
            || self.formats.len() > 4
            || self
                .formats
                .iter()
                .any(|f| !matches!(f.as_str(), "rss" | "atom" | "json" | "text"))
            || self.active_when.as_ref().is_some_and(|c| {
                c.config_key.is_empty()
                    || c.values.is_empty()
                    || c.config_key.len() > 80
                    || c.values.len() > 16
                    || c.values.iter().any(|v| v.len() > 80)
            })
        {
            return Err(PluginError::InvalidConfig(
                "Invalid widget text input declaration".into(),
            ));
        }
        Ok(())
    }
}
