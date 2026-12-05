use super::Config;
use serde_json::{Value, json};
use url::Url;
use wallpaper_plugin_sdk::{ConfigFieldKind, ConfigSchema, SourcePlugin};

pub(super) fn defaults(schema: &ConfigSchema) -> Config {
    schema
        .fields
        .iter()
        .filter(|field| !field.sensitive)
        .filter_map(|field| {
            let value = match &field.kind {
                ConfigFieldKind::Text { default } => default.clone().map(Value::String),
                ConfigFieldKind::Url { default } => default.as_ref().map(|url| json!(url)),
                ConfigFieldKind::Number { default } => default
                    .and_then(serde_json::Number::from_f64)
                    .map(Value::Number),
                ConfigFieldKind::Toggle { default } => Some(json!(default)),
                ConfigFieldKind::Select { options } => {
                    options.first().map(|option| json!(option.value))
                }
                ConfigFieldKind::MultiSelect { .. } => Some(json!([])),
                _ => None,
            }?;
            Some((field.key.clone(), value))
        })
        .collect()
}

pub(super) fn validate_fields(schema: &ConfigSchema, config: &Config) -> Result<(), String> {
    for (key, value) in config {
        let field = schema
            .fields
            .iter()
            .find(|field| field.key == *key && !field.sensitive)
            .ok_or_else(|| format!("Unknown configuration field: {key}"))?;
        let valid = value.is_null()
            || match &field.kind {
                ConfigFieldKind::Toggle { .. } => value.is_boolean(),
                ConfigFieldKind::Number { .. } => value.is_number(),
                ConfigFieldKind::Select { options } => options
                    .iter()
                    .any(|option| value.as_str() == Some(option.value.as_str())),
                ConfigFieldKind::MultiSelect { options } => {
                    value.as_array().is_some_and(|values| {
                        values.iter().all(|value| {
                            options
                                .iter()
                                .any(|option| value.as_str() == Some(option.value.as_str()))
                        })
                    })
                }
                _ => value.is_string(),
            };
        if !valid {
            return Err(format!("Invalid value for {}", field.label));
        }
    }
    Ok(())
}

pub(super) fn sensitive_field(schema: &ConfigSchema, key: &str) -> Result<(), String> {
    if schema
        .fields
        .iter()
        .any(|field| field.key == key && field.sensitive)
    {
        Ok(())
    } else {
        Err(format!("Unknown credential field: {key}"))
    }
}

pub(super) fn display_name(name: String, fallback: &str) -> Result<String, String> {
    let name = name.trim();
    if name.chars().count() > 160 {
        return Err("Name must be at most 160 characters".into());
    }
    Ok(if name.is_empty() {
        fallback.to_owned()
    } else {
        name.to_owned()
    })
}

pub(super) fn safe_component(value: &str) -> bool {
    !value.is_empty()
        && value != "."
        && value != ".."
        && value.len() <= 160
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'-' | b'_'))
}

pub(super) fn validate_proxy(value: &str) -> Result<Url, String> {
    let url = Url::parse(value).map_err(message)?;
    if !matches!(url.scheme(), "http" | "https")
        || url.host_str().is_none()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Err("Use an HTTP(S) proxy address and separate credential fields".into());
    }
    Ok(url)
}

pub(super) fn message(error: impl std::fmt::Display) -> String {
    error.to_string()
}

pub(super) fn validate_preview_identity(
    saved: &Value,
    token: &str,
    plugin: &dyn SourcePlugin,
) -> Result<(), String> {
    let manifest = plugin.manifest();
    if saved["token"].as_str() != Some(token)
        || saved["plugin_id"].as_str() != Some(manifest.id.as_str())
        || saved["plugin_version"].as_str() != Some(manifest.version.as_str())
    {
        return Err("Preview expired or plugin changed; refresh the content".into());
    }
    Ok(())
}
