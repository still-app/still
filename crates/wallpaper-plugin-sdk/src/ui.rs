//! Additive native UI declarations. This describes content and user intents;
//! it never grants filesystem, process, network, HTML or script capabilities.
use crate::{ConfigSchema, PluginError};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{BTreeMap, HashSet};

pub const PLUGIN_UI_API_VERSION: &str = "1.8.0";
pub const PLUGIN_UI_REGIONS_API_VERSION: &str = "1.9.0";
pub const PLUGIN_UI_COLLECTIONS_API_VERSION: &str = "1.10.0";
pub fn supports_native_ui_api(version: &str) -> bool {
    matches!(
        version,
        PLUGIN_UI_API_VERSION
            | PLUGIN_UI_REGIONS_API_VERSION
            | PLUGIN_UI_COLLECTIONS_API_VERSION
            | crate::CONTENT_MEMBERSHIP_API_VERSION
            | crate::WIDGET_API_VERSION
            | crate::WIDGET_TEXT_INPUT_API_VERSION
    )
}
pub type UiText = BTreeMap<String, String>;
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UiIcon {
    #[default]
    Document,
    Settings,
    Image,
    Palette,
    Translate,
    Check,
    Info,
    Bolt,
    Eye,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UiPlacement {
    Settings,
    Navigation,
    Tab,
    Region,
}
/// Named flow-layout extension points. Plugins never choose screen coordinates.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UiRegion {
    Settings,
    Sources,
    Displays,
    History,
    AccountSync,
    Widgets,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UiCollectionContext {
    SourceInstances,
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct UiExtension {
    pub pages: Vec<UiPage>,
    #[serde(default)]
    pub actions: Vec<UiAction>,
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct UiPage {
    pub id: String,
    pub title: UiText,
    #[serde(default)]
    pub icon: UiIcon,
    pub placement: UiPlacement,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub region: Option<UiRegion>,
    #[serde(default, skip_serializing_if = "is_zero")]
    pub order: u16,
    pub body: UiNode,
}
fn is_zero(value: &u16) -> bool {
    *value == 0
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct UiAction {
    pub id: String,
    pub label: UiText,
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct UiNode {
    #[serde(flatten)]
    pub kind: UiNodeKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub visible_when: Option<UiCondition>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub enabled_when: Option<UiCondition>,
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum UiNodeKind {
    CollectionNumber {
        key: String,
        context: UiCollectionContext,
        #[serde(default)]
        label: Option<UiText>,
    },
    Text {
        text: UiText,
        #[serde(default)]
        role: UiTextRole,
    },
    Icon {
        icon: UiIcon,
    },
    Field {
        key: String,
        #[serde(default)]
        label: Option<UiText>,
        #[serde(default)]
        required_when: Option<UiCondition>,
        #[serde(default)]
        read_only: bool,
    },
    Switch {
        key: String,
        #[serde(default)]
        label: Option<UiText>,
    },
    Button {
        label: UiText,
        intent: UiIntent,
        #[serde(default)]
        primary: bool,
    },
    HelpLink {
        label: UiText,
        url: url::Url,
    },
    Row {
        children: Vec<UiNode>,
    },
    Column {
        children: Vec<UiNode>,
    },
    Group {
        #[serde(default)]
        title: Option<UiText>,
        children: Vec<UiNode>,
    },
}
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UiTextRole {
    Title,
    #[default]
    Body,
    Caption,
}
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum UiIntent {
    Save,
    Validate,
    Invoke { action_id: String },
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum UiCondition {
    Equals { field: String, value: Value },
    HasValue { field: String },
    All { conditions: Vec<UiCondition> },
    Any { conditions: Vec<UiCondition> },
    Not { condition: Box<UiCondition> },
}
impl UiCondition {
    pub fn evaluate(&self, config: &BTreeMap<String, Value>) -> bool {
        match self {
            Self::Equals { field, value } => {
                match (config.get(field).unwrap_or(&Value::Null), value) {
                    (Value::Number(left), Value::Number(right)) => left.as_f64() == right.as_f64(),
                    (left, right) => left == right,
                }
            }
            Self::HasValue { field } => config.get(field).is_some_and(|value| match value {
                Value::Null => false,
                Value::String(v) => !v.trim().is_empty(),
                Value::Array(v) => !v.is_empty(),
                Value::Object(v) => !v.is_empty(),
                _ => true,
            }),
            Self::All { conditions } => conditions
                .iter()
                .all(|condition| condition.evaluate(config)),
            Self::Any { conditions } => conditions
                .iter()
                .any(|condition| condition.evaluate(config)),
            Self::Not { condition } => !condition.evaluate(config),
        }
    }
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct UiActionRequest {
    pub action_id: String,
    pub config: BTreeMap<String, Value>,
}
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct UiActionResult {
    pub message: String,
    #[serde(default)]
    pub config_patch: BTreeMap<String, Value>,
}
fn invalid(message: &str) -> PluginError {
    PluginError::InvalidConfig(message.into())
}
fn identity(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 80
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
}
fn text(value: &UiText) -> bool {
    !value.is_empty()
        && value.len() <= 16
        && value.iter().all(|(key, value)| {
            !key.is_empty() && key.len() <= 35 && !value.trim().is_empty() && value.len() <= 4096
        })
}
impl UiExtension {
    pub fn minimum_api_version(&self, schema: &ConfigSchema) -> &'static str {
        if self
            .pages
            .iter()
            .any(|page| matches!(page.region, Some(UiRegion::AccountSync | UiRegion::Widgets)))
        {
            crate::WIDGET_API_VERSION
        } else if schema
            .fields
            .iter()
            .any(|field| matches!(field.kind, crate::ConfigFieldKind::NumberMap { .. }))
        {
            PLUGIN_UI_COLLECTIONS_API_VERSION
        } else if self.pages.iter().any(|page| page.region.is_some()) {
            PLUGIN_UI_REGIONS_API_VERSION
        } else {
            PLUGIN_UI_API_VERSION
        }
    }
    pub fn validate(&self, schema: &ConfigSchema) -> Result<(), PluginError> {
        for field in &schema.fields {
            if let crate::ConfigFieldKind::NumberMap {
                minimum,
                maximum,
                default,
            } = field.kind
                && (field.sensitive
                    || minimum > maximum
                    || minimum < -1_000_000_000
                    || maximum > 1_000_000_000
                    || maximum - minimum > 1_000_000
                    || default < minimum
                    || default > maximum)
            {
                return Err(invalid("Invalid bounded number-map schema"));
            }
        }
        if self.pages.is_empty()
            || self.pages.len() > 8
            || self.actions.len() > 32
            || schema.fields.len() > 128
        {
            return Err(invalid("UI extension exceeds its page/action/field limit"));
        }
        if serde_json::to_vec(self)
            .map_err(|error| invalid(&error.to_string()))?
            .len()
            > 256 * 1024
        {
            return Err(invalid("UI extension exceeds 256 KiB"));
        }
        let fields: HashSet<_> = schema
            .fields
            .iter()
            .map(|field| field.key.as_str())
            .collect();
        let secret_fields: HashSet<_> = schema
            .fields
            .iter()
            .filter(|field| {
                field.sensitive || matches!(field.kind, crate::ConfigFieldKind::SecretReference)
            })
            .map(|field| field.key.as_str())
            .collect();
        fn secret_conditions(node: &UiNode, secrets: &HashSet<&str>) -> Result<(), PluginError> {
            fn check(rule: &UiCondition, secrets: &HashSet<&str>) -> Result<(), PluginError> {
                match rule {
                    UiCondition::Equals { field, .. } if secrets.contains(field.as_str()) => {
                        return Err(invalid("Credential conditions may test presence only"));
                    }
                    UiCondition::All { conditions } | UiCondition::Any { conditions } => {
                        for rule in conditions {
                            check(rule, secrets)?;
                        }
                    }
                    UiCondition::Not { condition } => check(condition, secrets)?,
                    _ => {}
                }
                Ok(())
            }
            for rule in [&node.visible_when, &node.enabled_when]
                .into_iter()
                .flatten()
            {
                check(rule, secrets)?;
            }
            match &node.kind {
                UiNodeKind::Field {
                    required_when: Some(rule),
                    ..
                } => check(rule, secrets)?,
                UiNodeKind::Row { children }
                | UiNodeKind::Column { children }
                | UiNodeKind::Group { children, .. } => {
                    for node in children {
                        secret_conditions(node, secrets)?;
                    }
                }
                _ => {}
            }
            Ok(())
        }
        let mut action_ids = HashSet::new();
        for action in &self.actions {
            if !identity(&action.id)
                || !text(&action.label)
                || !action_ids.insert(action.id.as_str())
            {
                return Err(invalid("Invalid or duplicate UI action"));
            }
        }
        let mut page_ids = HashSet::new();
        let mut count = 0;
        for page in &self.pages {
            if !identity(&page.id) || !text(&page.title) || !page_ids.insert(page.id.as_str()) {
                return Err(invalid("Invalid or duplicate UI page"));
            }
            if (page.placement == UiPlacement::Region) != page.region.is_some()
                || page.order > 1000
                || (page.placement != UiPlacement::Region && page.order != 0)
            {
                return Err(invalid(
                    "A region contribution requires a named region and order 0..1000",
                ));
            }
            fn condition(
                value: &UiCondition,
                fields: &HashSet<&str>,
                depth: usize,
            ) -> Result<(), PluginError> {
                fn count(value: &UiCondition) -> usize {
                    match value {
                        UiCondition::All { conditions } | UiCondition::Any { conditions } => {
                            1 + conditions.iter().map(count).sum::<usize>()
                        }
                        UiCondition::Not { condition } => 1 + count(condition),
                        _ => 1,
                    }
                }
                if depth == 0 && count(value) > 128 {
                    return Err(invalid("UI condition exceeds 128 nodes"));
                }
                if depth > 8 {
                    return Err(invalid("UI condition nesting exceeds 8"));
                }
                match value {
                    UiCondition::Equals { field, value } => {
                        if !fields.contains(field.as_str())
                            || value.is_array()
                            || value.is_object()
                            || value.as_str().is_some_and(|v| v.len() > 4096)
                            || value
                                .as_f64()
                                .is_some_and(|value| value.abs() > 9_007_199_254_740_991.0)
                        {
                            return Err(invalid(
                                "UI condition references an unknown field or a non-scalar value",
                            ));
                        }
                    }
                    UiCondition::HasValue { field } => {
                        if !fields.contains(field.as_str()) {
                            return Err(invalid("UI condition references an unknown field"));
                        }
                    }
                    UiCondition::All { conditions } | UiCondition::Any { conditions } => {
                        if conditions.is_empty() || conditions.len() > 16 {
                            return Err(invalid("UI condition requires 1 to 16 branches"));
                        }
                        for value in conditions {
                            condition(value, fields, depth + 1)?;
                        }
                    }
                    UiCondition::Not { condition: value } => condition(value, fields, depth + 1)?,
                }
                Ok(())
            }
            fn node(
                value: &UiNode,
                fields: &HashSet<&str>,
                actions: &HashSet<&str>,
                schema: &ConfigSchema,
                count: &mut usize,
                depth: usize,
            ) -> Result<(), PluginError> {
                *count += 1;
                if *count > 256 || depth > 8 {
                    return Err(invalid("UI extension exceeds 256 nodes or nesting depth 8"));
                }
                for rule in [&value.visible_when, &value.enabled_when]
                    .into_iter()
                    .flatten()
                {
                    condition(rule, fields, 0)?;
                }
                match &value.kind {
                    UiNodeKind::CollectionNumber { key, label, .. } => {
                        if !schema.fields.iter().any(|field| {
                            field.key == *key
                                && matches!(field.kind, crate::ConfigFieldKind::NumberMap { .. })
                        }) || label.as_ref().is_some_and(|value| !text(value))
                        {
                            return Err(invalid("Collection numbers require a number-map field"));
                        }
                    }
                    UiNodeKind::Text { text: value, .. } => {
                        if !text(value) {
                            return Err(invalid("Invalid localized UI text"));
                        }
                    }
                    UiNodeKind::Icon { .. } => {}
                    UiNodeKind::Field {
                        key,
                        label,
                        required_when,
                        ..
                    } => {
                        if !fields.contains(key.as_str())
                            || label.as_ref().is_some_and(|v| !text(v))
                        {
                            return Err(invalid("UI field references an unknown field"));
                        }
                        if let Some(rule) = required_when {
                            condition(rule, fields, 0)?;
                        }
                    }
                    UiNodeKind::Switch { key, label } => {
                        if !schema.fields.iter().any(|field| {
                            field.key == *key
                                && matches!(field.kind, crate::ConfigFieldKind::Toggle { .. })
                        }) || label.as_ref().is_some_and(|v| !text(v))
                        {
                            return Err(invalid("UI switch requires a toggle field"));
                        }
                    }
                    UiNodeKind::Button { label, intent, .. } => {
                        if !text(label) {
                            return Err(invalid("Invalid UI button label"));
                        }
                        if let UiIntent::Invoke { action_id } = intent
                            && !actions.contains(action_id.as_str())
                        {
                            return Err(invalid("UI button references an undeclared action"));
                        }
                    }
                    UiNodeKind::HelpLink { label, url } => {
                        if !text(label)
                            || url.scheme() != "https"
                            || url.as_str().len() > 2048
                            || !url.username().is_empty()
                            || url.password().is_some()
                        {
                            return Err(invalid(
                                "UI help links require a credential-free HTTPS URL",
                            ));
                        }
                    }
                    UiNodeKind::Row { children }
                    | UiNodeKind::Column { children }
                    | UiNodeKind::Group { children, .. } => {
                        if children.len() > 64 {
                            return Err(invalid("UI group exceeds 64 children"));
                        }
                        for child in children {
                            node(child, fields, actions, schema, count, depth + 1)?;
                        }
                        if let UiNodeKind::Group {
                            title: Some(title), ..
                        } = &value.kind
                            && !text(title)
                        {
                            return Err(invalid("Invalid UI group title"));
                        }
                    }
                }
                Ok(())
            }
            node(&page.body, &fields, &action_ids, schema, &mut count, 0)?;
            secret_conditions(&page.body, &secret_fields)?;
        }
        if serde_json::to_vec(self)
            .map_err(|e| invalid(&e.to_string()))?
            .len()
            > 256 * 1024
        {
            return Err(invalid("UI extension exceeds 256 KiB"));
        }
        Ok(())
    }
}

/// Fields participate only while their complete parent chain is visible and
/// enabled. Values of inactive branches are retained for switching back.
pub fn ui_active_fields(
    extension: &UiExtension,
    config: &BTreeMap<String, Value>,
) -> BTreeMap<String, bool> {
    fn visit(
        node: &UiNode,
        config: &BTreeMap<String, Value>,
        active: bool,
        result: &mut BTreeMap<String, bool>,
    ) {
        let active = active
            && node
                .visible_when
                .as_ref()
                .is_none_or(|rule| rule.evaluate(config))
            && node
                .enabled_when
                .as_ref()
                .is_none_or(|rule| rule.evaluate(config));
        match &node.kind {
            UiNodeKind::Field {
                key, required_when, ..
            } if active => {
                let required = required_when
                    .as_ref()
                    .is_some_and(|rule| rule.evaluate(config));
                result
                    .entry(key.clone())
                    .and_modify(|value| *value |= required)
                    .or_insert(required);
            }
            UiNodeKind::Switch { key, .. } | UiNodeKind::CollectionNumber { key, .. } if active => {
                result.entry(key.clone()).or_insert(false);
            }
            UiNodeKind::Row { children }
            | UiNodeKind::Column { children }
            | UiNodeKind::Group { children, .. } => {
                for child in children {
                    visit(child, config, active, result);
                }
            }
            _ => {}
        }
    }
    let mut result = BTreeMap::new();
    for page in &extension.pages {
        visit(&page.body, config, true, &mut result);
    }
    result
}
pub fn ui_default_config(schema: &ConfigSchema) -> BTreeMap<String, Value> {
    schema
        .fields
        .iter()
        .filter_map(|field| {
            let value = match &field.kind {
                crate::ConfigFieldKind::Text {
                    default: Some(value),
                } => Some(Value::String(value.clone())),
                crate::ConfigFieldKind::Url {
                    default: Some(value),
                } => Some(Value::String(value.to_string())),
                crate::ConfigFieldKind::Number {
                    default: Some(value),
                } => serde_json::Number::from_f64(*value).map(Value::Number),
                crate::ConfigFieldKind::Toggle { default } => Some(Value::Bool(*default)),
                crate::ConfigFieldKind::Select { options } => options
                    .first()
                    .map(|option| Value::String(option.value.clone())),
                crate::ConfigFieldKind::MultiSelect { .. } => Some(Value::Array(Vec::new())),
                crate::ConfigFieldKind::NumberMap { .. } => Some(Value::Object(Default::default())),
                _ => None,
            };
            value.map(|value| (field.key.clone(), value))
        })
        .collect()
}
pub fn validate_ui_field(field: &crate::ConfigField, value: &Value) -> Result<(), PluginError> {
    if value.is_null() {
        return Ok(());
    }
    let valid = match &field.kind {
        crate::ConfigFieldKind::NumberMap {
            minimum, maximum, ..
        } => value.as_object().is_some_and(|values| {
            values.len() <= 4096
                && values.iter().all(|(key, value)| {
                    !key.is_empty()
                        && key.len() <= 200
                        && value
                            .as_i64()
                            .is_some_and(|value| value >= *minimum && value <= *maximum)
                })
        }),
        crate::ConfigFieldKind::Number { .. } => value
            .as_f64()
            .is_some_and(|value| value.is_finite() && value.abs() <= 9_007_199_254_740_991.0),
        crate::ConfigFieldKind::Toggle { .. } => value.is_boolean(),
        crate::ConfigFieldKind::Select { options } => value
            .as_str()
            .is_some_and(|value| options.iter().any(|option| option.value == value)),
        crate::ConfigFieldKind::MultiSelect { options } => value.as_array().is_some_and(|values| {
            let mut seen = HashSet::new();
            values.len() <= 128
                && values.iter().all(|value| {
                    value.as_str().is_some_and(|value| {
                        seen.insert(value) && options.iter().any(|option| option.value == value)
                    })
                })
        }),
        crate::ConfigFieldKind::Url { .. } => value.as_str().is_some_and(|value| {
            value.is_empty()
                || url::Url::parse(value).is_ok_and(|url| {
                    matches!(url.scheme(), "http" | "https")
                        && url.username().is_empty()
                        && url.password().is_none()
                })
        }),
        _ => value.as_str().is_some_and(|value| value.len() <= 8192),
    };
    if !valid {
        return Err(invalid(&format!(
            "Invalid value for UI field {}",
            field.key
        )));
    }
    Ok(())
}
pub fn validate_ui_config(
    extension: &UiExtension,
    schema: &ConfigSchema,
    config: &BTreeMap<String, Value>,
    require_complete: bool,
) -> Result<(), PluginError> {
    if config.len() > 256
        || serde_json::to_vec(config)
            .map_err(|e| invalid(&e.to_string()))?
            .len()
            > 64 * 1024
    {
        return Err(invalid("UI configuration exceeds 64 KiB"));
    }
    let active = ui_active_fields(extension, config);
    for field in &schema.fields {
        if let Some(required) = active.get(&field.key) {
            let value = config.get(&field.key).unwrap_or(&Value::Null);
            validate_ui_field(field, value)?;
            let empty = match value {
                Value::Null => true,
                Value::String(value) => value.trim().is_empty(),
                Value::Array(value) => value.is_empty(),
                Value::Object(value) => value.is_empty(),
                _ => false,
            };
            if require_complete && (field.required || *required) && empty {
                return Err(invalid(&format!("{} is required", field.label)));
            }
        }
    }
    Ok(())
}

pub fn ui_action_available(
    extension: &UiExtension,
    action_id: &str,
    config: &BTreeMap<String, Value>,
) -> bool {
    fn visit(node: &UiNode, id: &str, config: &BTreeMap<String, Value>, active: bool) -> bool {
        let active = active
            && node
                .visible_when
                .as_ref()
                .is_none_or(|rule| rule.evaluate(config))
            && node
                .enabled_when
                .as_ref()
                .is_none_or(|rule| rule.evaluate(config));
        if !active {
            return false;
        }
        match &node.kind {
            UiNodeKind::Button {
                intent: UiIntent::Invoke { action_id },
                ..
            } => action_id == id,
            UiNodeKind::Row { children }
            | UiNodeKind::Column { children }
            | UiNodeKind::Group { children, .. } => {
                children.iter().any(|node| visit(node, id, config, active))
            }
            _ => false,
        }
    }
    extension
        .pages
        .iter()
        .any(|page| visit(&page.body, action_id, config, true))
}
#[cfg(test)]
#[path = "ui_tests.rs"]
mod tests;
