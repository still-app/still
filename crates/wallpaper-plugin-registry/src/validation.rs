use std::collections::HashSet;

use wallpaper_plugin_sdk::{
    ConfigSchema, ConfigUiSchema, ContentPolicyControl, PluginDescription, SourceCapabilities,
    TextOperation, TextTransport,
};

use crate::package::{PluginPackageManifest, RegistryError};

pub(crate) fn validate_description(
    package: &PluginPackageManifest,
    description: &PluginDescription,
) -> Result<(), RegistryError> {
    let manifest = &description.manifest;
    if let Some(guide) = &description.setup_guide {
        let fields = &description.config_schema.fields;
        if guide.steps.len() > 16
            || guide.links.len() > 8
            || guide.credential_groups.len() > 8
            || guide
                .title
                .values()
                .chain(guide.steps.iter().flat_map(|step| step.values()))
                .any(|text| text.len() > 4096)
            || guide.links.iter().any(|link| {
                link.url.scheme() != "https"
                    || link.url.host_str().is_none()
                    || !link.url.username().is_empty()
                    || link.url.password().is_some()
            })
            || guide.credential_groups.iter().any(|group| {
                group.is_empty()
                    || group.len() > 8
                    || group
                        .iter()
                        .any(|key| !fields.iter().any(|field| &field.key == key))
            })
        {
            return Err(RegistryError::InvalidPackage(
                "Invalid source setup guide".into(),
            ));
        }
    }
    validate_minimum_client(&manifest.minimum_client_version)?;
    if manifest.id != package.id
        || manifest.name != package.name
        || manifest.version != package.version
        || manifest.api_version != package.api_version
        || description.config_schema.version != package.config_schema_version
    {
        return Err(RegistryError::InvalidPackage(
            "plugin.toml does not match the module description".into(),
        ));
    }

    if [
        description.content_policy.is_some(),
        description.image_processor.is_some(),
        description.text_processor.is_some(),
        description.widget.is_some(),
    ]
    .into_iter()
    .filter(|v| *v)
    .count()
        > 1
    {
        return Err(RegistryError::InvalidPackage(
            "a package must expose one plugin kind".into(),
        ));
    }
    let kind = if description.widget.is_some() {
        "widget"
    } else if description.text_processor.is_some() {
        "text_processor"
    } else if description.content_policy.is_some() {
        "content_policy"
    } else if description.image_processor.is_some() {
        "image_processor"
    } else if description.ui.is_some() && description.capabilities == SourceCapabilities::default()
    {
        "utility"
    } else {
        "source"
    };
    if description.config_schema.fields.iter().any(|field| {
        matches!(
            field.kind,
            wallpaper_plugin_sdk::ConfigFieldKind::NumberMap { .. }
        )
    }) && description.ui.is_none()
    {
        return Err(RegistryError::InvalidPackage(
            "Structured number maps require a native UI collection".into(),
        ));
    }
    if let Some(ui) = &description.ui {
        let required = ui.minimum_api_version(&description.config_schema);
        if !wallpaper_plugin_sdk::supports_native_ui_api(&package.api_version)
            || (required == wallpaper_plugin_sdk::PLUGIN_UI_REGIONS_API_VERSION
                && package.api_version == wallpaper_plugin_sdk::PLUGIN_UI_API_VERSION)
            || (required == wallpaper_plugin_sdk::PLUGIN_UI_COLLECTIONS_API_VERSION
                && !matches!(
                    package.api_version.as_str(),
                    wallpaper_plugin_sdk::PLUGIN_UI_COLLECTIONS_API_VERSION
                        | wallpaper_plugin_sdk::CONTENT_MEMBERSHIP_API_VERSION
                        | wallpaper_plugin_sdk::WIDGET_API_VERSION
                        | wallpaper_plugin_sdk::WIDGET_TEXT_INPUT_API_VERSION
                ))
            || (required == wallpaper_plugin_sdk::WIDGET_API_VERSION
                && !matches!(
                    package.api_version.as_str(),
                    wallpaper_plugin_sdk::WIDGET_API_VERSION
                        | wallpaper_plugin_sdk::WIDGET_TEXT_INPUT_API_VERSION
                ))
        {
            return Err(RegistryError::InvalidPackage(format!(
                "This native UI requires plugin API {required} or a compatible later version"
            )));
        }
        ui.validate(&description.config_schema)
            .map_err(|error| RegistryError::InvalidPackage(error.to_string()))?;
        if kind == "utility" && !description.manifest.allowed_hosts.is_empty() {
            return Err(RegistryError::InvalidPackage(
                "Utility UI grants no network capability".into(),
            ));
        }
    }
    if package.kind != kind {
        return Err(RegistryError::InvalidPackage(
            "plugin kind does not match its capabilities".into(),
        ));
    }
    if let Some(widget) = &description.widget {
        if !widget.text_inputs.is_empty()
            && package.api_version != wallpaper_plugin_sdk::WIDGET_TEXT_INPUT_API_VERSION
        {
            return Err(RegistryError::InvalidPackage(
                "Widget text inputs require API 1.13.0".into(),
            ));
        }
        if !matches!(
            package.api_version.as_str(),
            wallpaper_plugin_sdk::WIDGET_API_VERSION
                | wallpaper_plugin_sdk::WIDGET_TEXT_INPUT_API_VERSION
        ) || description.capabilities != SourceCapabilities::default()
            || !description.manifest.allowed_hosts.is_empty()
        {
            return Err(RegistryError::InvalidPackage(
                "Invalid widget API version or source permissions".into(),
            ));
        }
        widget
            .validate()
            .map_err(|error| RegistryError::InvalidPackage(error.to_string()))?;
    }
    if let Some(processor) = &description.text_processor
        && (!matches!(
            package.api_version.as_str(),
            wallpaper_plugin_sdk::TEXT_PROCESSING_API_VERSION
                | wallpaper_plugin_sdk::PLUGIN_UI_API_VERSION
                | wallpaper_plugin_sdk::PLUGIN_UI_REGIONS_API_VERSION
                | wallpaper_plugin_sdk::PLUGIN_UI_COLLECTIONS_API_VERSION
                | wallpaper_plugin_sdk::CONTENT_MEMBERSHIP_API_VERSION
                | wallpaper_plugin_sdk::WIDGET_API_VERSION
                | wallpaper_plugin_sdk::WIDGET_TEXT_INPUT_API_VERSION
        ) || processor.operations != [TextOperation::Translate]
            || processor.transports != [TextTransport::OpenaiChat]
            || description.capabilities != SourceCapabilities::default()
            || !description.manifest.allowed_hosts.is_empty())
    {
        return Err(RegistryError::InvalidPackage(
            "Invalid text processing capability, transport or source permissions".into(),
        ));
    }
    if let Some(policy) = &description.content_policy {
        if !matches!(
            package.api_version.as_str(),
            wallpaper_plugin_sdk::CONTENT_POLICY_API_VERSION
                | wallpaper_plugin_sdk::PLUGIN_UI_API_VERSION
                | wallpaper_plugin_sdk::PLUGIN_UI_REGIONS_API_VERSION
                | wallpaper_plugin_sdk::PLUGIN_UI_COLLECTIONS_API_VERSION
                | wallpaper_plugin_sdk::CONTENT_MEMBERSHIP_API_VERSION
                | wallpaper_plugin_sdk::WIDGET_API_VERSION
                | wallpaper_plugin_sdk::WIDGET_TEXT_INPUT_API_VERSION
        ) || policy.scopes.is_empty()
            || policy.controls.is_empty()
            || policy.controls.len() > 16
        {
            return Err(RegistryError::InvalidPackage(
                "invalid content policy descriptor or API version".into(),
            ));
        }
        let mut keys = HashSet::new();
        for control in &policy.controls {
            let ContentPolicyControl::SourceInstanceWeights {
                key,
                label,
                minimum,
                maximum,
                default,
            } = control;
            if key.is_empty()
                || key.len() > 80
                || !keys.insert(key)
                || *minimum < 1
                || *maximum > 1000
                || minimum > maximum
                || default < minimum
                || default > maximum
                || label.values().all(|text| text.trim().is_empty())
            {
                return Err(RegistryError::InvalidPackage(
                    "invalid content policy control".into(),
                ));
            }
        }
    }
    if let Some(processor) = &description.image_processor {
        if let Some(enhancement) = &processor.enhancement {
            if !matches!(
                package.api_version.as_str(),
                wallpaper_plugin_sdk::IMAGE_ENHANCEMENT_API_VERSION
                    | wallpaper_plugin_sdk::PLUGIN_UI_API_VERSION
                    | wallpaper_plugin_sdk::PLUGIN_UI_REGIONS_API_VERSION
                    | wallpaper_plugin_sdk::PLUGIN_UI_COLLECTIONS_API_VERSION
                    | wallpaper_plugin_sdk::CONTENT_MEMBERSHIP_API_VERSION
                    | wallpaper_plugin_sdk::WIDGET_API_VERSION
                    | wallpaper_plugin_sdk::WIDGET_TEXT_INPUT_API_VERSION
            ) || enhancement.resources.len() > 8
                || enhancement.models.len() > 16
                || enhancement.modes.is_empty()
                || enhancement
                    .modes
                    .keys()
                    .any(|key| !processor.options.iter().any(|option| &option.id == key))
            {
                return Err(RegistryError::InvalidPackage(
                    "Invalid image enhancement descriptor or API version".into(),
                ));
            }
            for resource in &enhancement.resources {
                let url = url::Url::parse(&resource.url).map_err(|_| {
                    RegistryError::InvalidPackage("Invalid inference resource URL".into())
                })?;
                if url.scheme() != "https"
                    || !url.username().is_empty()
                    || url.password().is_some()
                    || resource.sha256.len() != 64
                    || !resource
                        .sha256
                        .bytes()
                        .all(|v| v.is_ascii_hexdigit() && !v.is_ascii_uppercase())
                    || !matches!(
                        resource.executable.as_str(),
                        "realesrgan-ncnn-vulkan"
                            | "realesrgan-ncnn-vulkan.exe"
                            | "still-sr-ncnn"
                            | "still-sr-ncnn.exe"
                            | "still-sr-ort"
                            | "still-sr-ort.exe"
                            | "still-sr-coreml"
                            | "still-outpaint-sd"
                            | "still-outpaint-sd.exe"
                    )
                {
                    return Err(RegistryError::InvalidPackage(
                        "Unsafe inference resource declaration".into(),
                    ));
                }
            }
            for model in &enhancement.models {
                if model.id.is_empty()
                    || !model
                        .id
                        .bytes()
                        .all(|v| v.is_ascii_alphanumeric() || matches!(v, b'-' | b'_'))
                    || !matches!(model.scale, 2 | 4)
                {
                    return Err(RegistryError::InvalidPackage(
                        "Unsupported inference model declaration".into(),
                    ));
                }
            }
        }
        let mut options = HashSet::new();
        if processor.options.is_empty() || processor.options.len() > 32 {
            return Err(RegistryError::InvalidPackage(
                "image processor must expose 1 to 32 options".into(),
            ));
        }
        for option in &processor.options {
            if option.id.is_empty()
                || option.id.len() > 80
                || !option
                    .id
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_'))
                || !options.insert(&option.id)
                || option.label.values().all(|value| value.trim().is_empty())
            {
                return Err(RegistryError::InvalidPackage(
                    "image processor options must have unique safe IDs and visible names".into(),
                ));
            }
        }
    }

    // Source instance/content editors still use their card contract. Other
    // capabilities can use the native UI contract directly; imposing a second
    // source-card layout would duplicate or strand structured controls.
    if kind == "source" || description.ui.is_none() {
        validate_layout(
            "instance configuration",
            &description.config_schema,
            &description.config_ui_schema,
        )?;
        validate_layout(
            "content configuration",
            &description.content_schema,
            &description.content_ui_schema,
        )?;
    }
    Ok(())
}

pub(crate) fn validate_minimum_client(required: &str) -> Result<(), RegistryError> {
    fn version(value: &str) -> Option<[u64; 3]> {
        let parts = value
            .split('.')
            .map(|part| {
                if part.is_empty()
                    || part.len() > 1 && part.starts_with('0')
                    || !part.bytes().all(|byte| byte.is_ascii_digit())
                {
                    None
                } else {
                    part.parse::<u64>().ok()
                }
            })
            .collect::<Option<Vec<_>>>()?;
        parts.try_into().ok()
    }
    match (version(required), version(env!("CARGO_PKG_VERSION"))) {
        (Some(required), Some(current)) if required <= current => Ok(()),
        _ => Err(RegistryError::InvalidPackage(format!(
            "plugin requires unsupported client version {required}"
        ))),
    }
}

fn validate_layout(
    label: &str,
    schema: &ConfigSchema,
    ui_schema: &ConfigUiSchema,
) -> Result<(), RegistryError> {
    let fields: HashSet<_> = schema
        .fields
        .iter()
        .map(|field| field.key.as_str())
        .collect();
    if fields.len() != schema.fields.len() {
        return Err(RegistryError::InvalidPackage(format!(
            "{label} schema contains duplicate field keys"
        )));
    }
    let mut placed = HashSet::new();
    for item in &ui_schema.card {
        if !fields.contains(item.field_key.as_str()) || !placed.insert(item.field_key.as_str()) {
            return Err(RegistryError::InvalidPackage(format!(
                "invalid card configuration field {}",
                item.field_key
            )));
        }
    }
    if placed != fields {
        return Err(RegistryError::InvalidPackage(format!(
            "every {label} field must be placed exactly once"
        )));
    }
    Ok(())
}
