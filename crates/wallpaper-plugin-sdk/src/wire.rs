use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::{
    AuthorizationDescriptor, ConfigSchema, ConfigUiSchema, ContentOrderRequest,
    ContentPolicyDescription, HostHttpResponse, ImageProcessingRequest, ImageProcessorDescription,
    PluginError, PluginManifest, SourceCapabilities, SourcePlugin, SourceRequest, SourceSetupGuide,
    TextProcessingRequest, TextProcessorDescription, UiActionRequest, UiExtension, WallpaperItem,
    WidgetContentRequest, WidgetDescription,
};

/// Versioned, JSON-encoded ABI between the portable host and an isolated
/// plugin module. Modules receive no WASI imports; all I/O remains a host
/// capability represented by these messages.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
pub enum PluginCommand {
    Describe,
    RenderWidget {
        request: WidgetContentRequest,
    },
    RunUiAction {
        request: UiActionRequest,
    },
    PlanText {
        request: TextProcessingRequest,
    },
    PlanImage {
        request: ImageProcessingRequest,
    },
    OrderContent {
        request: ContentOrderRequest,
    },
    ValidateConfig {
        config: BTreeMap<String, serde_json::Value>,
    },
    MigrateConfig {
        from_version: u32,
        config: BTreeMap<String, serde_json::Value>,
    },
    BuildRequest {
        operation: PluginOperation,
        request: SourceRequest,
    },
    ParseResponse {
        operation: PluginOperation,
        request: SourceRequest,
        response: HostHttpResponse,
    },
    BuildResolve {
        item_id: String,
        config: BTreeMap<String, serde_json::Value>,
    },
    ParseResolve {
        item_id: String,
        response: HostHttpResponse,
    },
    BuildDownloadEvent {
        item: Box<WallpaperItem>,
        config: BTreeMap<String, serde_json::Value>,
    },
    BuildAuthorizationRefresh {
        config: BTreeMap<String, serde_json::Value>,
    },
    ParseAuthorizationRefresh {
        response: HostHttpResponse,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PluginOperation {
    List,
    Search,
    Random,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PluginDescription {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub widget: Option<WidgetDescription>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ui: Option<UiExtension>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text_processor: Option<TextProcessorDescription>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub setup_guide: Option<SourceSetupGuide>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub content_policy: Option<ContentPolicyDescription>,
    #[serde(default)]
    pub image_processor: Option<ImageProcessorDescription>,
    pub manifest: PluginManifest,
    pub config_schema: ConfigSchema,
    pub config_ui_schema: ConfigUiSchema,
    #[serde(default)]
    pub content_schema: ConfigSchema,
    #[serde(default)]
    pub content_ui_schema: ConfigUiSchema,
    #[serde(default)]
    pub authorization: Option<AuthorizationDescriptor>,
    pub capabilities: SourceCapabilities,
}

impl PluginDescription {
    pub fn kind(&self) -> crate::PluginKind {
        if self.widget.is_some() {
            crate::PluginKind::Widget
        } else if self.text_processor.is_some() {
            crate::PluginKind::TextProcessor
        } else if self.content_policy.is_some() {
            crate::PluginKind::ContentPolicy
        } else if self.image_processor.is_some() {
            crate::PluginKind::ImageProcessor
        } else if self.ui.is_some() && self.capabilities == SourceCapabilities::default() {
            crate::PluginKind::Utility
        } else {
            crate::PluginKind::Source
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PluginWireResponse {
    pub ok: bool,
    #[serde(
        default,
        skip_serializing_if = "Option::is_none",
        deserialize_with = "present_response_value"
    )]
    pub value: Option<serde_json::Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

fn present_response_value<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> Result<Option<serde_json::Value>, D::Error> {
    // `null` is a valid result for validation and optional capability commands.
    // Keep it distinct from an omitted field, which is a protocol violation.
    serde_json::Value::deserialize(deserializer).map(Some)
}

pub fn dispatch_plugin_command(plugin: &dyn SourcePlugin, input: &[u8]) -> Vec<u8> {
    let result = serde_json::from_slice::<PluginCommand>(input)
        .map_err(|error| format!("invalid plugin command: {error}"))
        .and_then(|command| dispatch_decoded_command(plugin, command));
    let response = match result {
        Ok(value) => PluginWireResponse {
            ok: true,
            value: Some(value),
            error: None,
        },
        Err(error) => PluginWireResponse {
            ok: false,
            value: None,
            error: Some(error),
        },
    };
    serde_json::to_vec(&response).unwrap_or_else(|error| {
        format!(r#"{{"ok":false,"error":"wire serialization failed: {error}"}}"#).into_bytes()
    })
}

fn dispatch_decoded_command(
    plugin: &dyn SourcePlugin,
    command: PluginCommand,
) -> Result<serde_json::Value, String> {
    let value = match command {
        PluginCommand::Describe => serde_json::to_value(PluginDescription {
            widget: plugin.widget(),
            ui: plugin.ui(),
            text_processor: plugin.text_processor(),
            setup_guide: plugin.setup_guide(),
            content_policy: plugin.content_policy(),
            manifest: plugin.manifest(),
            image_processor: plugin.image_processor(),
            config_schema: plugin.config_schema(),
            config_ui_schema: plugin.config_ui_schema(),
            content_schema: plugin.content_schema(),
            content_ui_schema: plugin.content_ui_schema(),
            authorization: plugin.authorization(),
            capabilities: plugin.capabilities(),
        })
        .map_err(|error| error.to_string()),
        PluginCommand::RenderWidget { request } => plugin
            .render_widget(&request)
            .and_then(|result| {
                let max_blocks = plugin.widget().map_or(16, |desc| desc.max_blocks);
                result.validate(max_blocks)?;
                serde_json::to_value(result)
                    .map_err(|error| PluginError::InvalidResponse(error.to_string()))
            })
            .map_err(|error| error.to_string()),
        PluginCommand::RunUiAction { request } => plugin
            .run_ui_action(&request)
            .and_then(|value| {
                serde_json::to_value(value)
                    .map_err(|error| PluginError::InvalidResponse(error.to_string()))
            })
            .map_err(|error| error.to_string()),
        PluginCommand::PlanText { request } => request
            .validate()
            .and_then(|()| plugin.plan_text(&request))
            .and_then(|plan| {
                plan.validate()?;
                serde_json::to_value(plan)
                    .map_err(|error| PluginError::InvalidResponse(error.to_string()))
            })
            .map_err(|error| error.to_string()),
        PluginCommand::OrderContent { request } => plugin
            .order_content(&request)
            .and_then(|order| {
                serde_json::to_value(order)
                    .map_err(|error| PluginError::InvalidResponse(error.to_string()))
            })
            .map_err(|error| error.to_string()),
        PluginCommand::PlanImage { request } => plugin
            .plan_image(&request)
            .and_then(|plan| {
                serde_json::to_value(plan)
                    .map_err(|error| PluginError::InvalidResponse(error.to_string()))
            })
            .map_err(|error| error.to_string()),
        PluginCommand::ValidateConfig { config } => plugin
            .validate_config(&config)
            .map(|()| serde_json::Value::Null)
            .map_err(|error| error.to_string()),
        PluginCommand::MigrateConfig {
            from_version,
            config,
        } => plugin
            .migrate_config(from_version, config)
            .and_then(|value| {
                serde_json::to_value(value)
                    .map_err(|error| PluginError::InvalidResponse(error.to_string()))
            })
            .map_err(|error| error.to_string()),
        PluginCommand::BuildRequest { operation, request } => match operation {
            PluginOperation::List => plugin.build_list_request(&request),
            PluginOperation::Search => plugin.build_search_request(&request),
            PluginOperation::Random => plugin.build_random_request(&request),
        }
        .and_then(|value| {
            serde_json::to_value(value)
                .map_err(|error| PluginError::InvalidResponse(error.to_string()))
        })
        .map_err(|error| error.to_string()),
        PluginCommand::ParseResponse {
            operation,
            request,
            response,
        } => match operation {
            PluginOperation::List => plugin.parse_list_response(&request, response),
            PluginOperation::Search => plugin.parse_search_response(&request, response),
            PluginOperation::Random => plugin.parse_random_response(&request, response),
        }
        .and_then(|value| {
            serde_json::to_value(value)
                .map_err(|error| PluginError::InvalidResponse(error.to_string()))
        })
        .map_err(|error| error.to_string()),
        PluginCommand::BuildResolve { item_id, config } => plugin
            .build_resolve_request(&item_id, &config)
            .and_then(|value| {
                serde_json::to_value(value)
                    .map_err(|error| PluginError::InvalidResponse(error.to_string()))
            })
            .map_err(|error| error.to_string()),
        PluginCommand::ParseResolve { item_id, response } => plugin
            .parse_resolve_response(&item_id, response)
            .and_then(|value| {
                serde_json::to_value(value)
                    .map_err(|error| PluginError::InvalidResponse(error.to_string()))
            })
            .map_err(|error| error.to_string()),
        PluginCommand::BuildDownloadEvent { item, config } => plugin
            .build_download_event_request(&item, &config)
            .and_then(|value| {
                serde_json::to_value(value)
                    .map_err(|error| PluginError::InvalidResponse(error.to_string()))
            })
            .map_err(|error| error.to_string()),
        PluginCommand::BuildAuthorizationRefresh { config } => plugin
            .build_authorization_refresh_request(&config)
            .and_then(|value| {
                serde_json::to_value(value)
                    .map_err(|error| PluginError::InvalidResponse(error.to_string()))
            })
            .map_err(|error| error.to_string()),
        PluginCommand::ParseAuthorizationRefresh { response } => plugin
            .parse_authorization_refresh_response(response)
            .and_then(|value| {
                serde_json::to_value(value)
                    .map_err(|error| PluginError::InvalidResponse(error.to_string()))
            })
            .map_err(|error| error.to_string()),
    }?;
    Ok(value)
}

/// Exports the small allocation/run/free ABI used by the portable Wasm host.
/// Invoke this macro exactly once from a plugin crate for `wasm32` builds.
#[macro_export]
macro_rules! export_source_plugin {
    ($plugin:expr) => {
        #[unsafe(no_mangle)]
        pub extern "C" fn wallpaper_plugin_alloc(length: u32) -> u32 {
            let buffer = vec![0_u8; length as usize].into_boxed_slice();
            Box::into_raw(buffer) as *mut u8 as u32
        }

        #[unsafe(no_mangle)]
        pub extern "C" fn wallpaper_plugin_run(pointer: u32, length: u32) -> u64 {
            let input_pointer =
                std::ptr::slice_from_raw_parts_mut(pointer as *mut u8, length as usize);
            let input = unsafe { Box::from_raw(input_pointer) };
            let output = $crate::dispatch_plugin_command(&$plugin, &input).into_boxed_slice();
            let output_length = output.len() as u32;
            let output_pointer = Box::into_raw(output) as *mut u8 as u32;
            (u64::from(output_pointer) << 32) | u64::from(output_length)
        }

        #[unsafe(no_mangle)]
        pub extern "C" fn wallpaper_plugin_free(pointer: u32, length: u32) {
            if length > 0 {
                let slice = std::ptr::slice_from_raw_parts_mut(pointer as *mut u8, length as usize);
                unsafe {
                    drop(Box::from_raw(slice));
                }
            }
        }
    };
}
