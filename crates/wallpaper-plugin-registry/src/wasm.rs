use std::{
    collections::{BTreeMap, HashMap},
    fs,
    path::Path,
    sync::{Arc, OnceLock, RwLock},
};

use serde::de::DeserializeOwned;
use sha2::{Digest, Sha256};
use wallpaper_plugin_sdk::{
    AuthorizationDescriptor, ConfigSchema, ConfigUiSchema, ContentOrder, ContentOrderRequest,
    ContentPolicyDescription, CredentialRefresh, HostHttpRequest, HostHttpResponse,
    ImageProcessingRequest, ImageProcessorDescription, ImageRenderPlan, PluginCommand,
    PluginDescription, PluginError, PluginManifest, PluginOperation, PluginWireResponse,
    SourceCapabilities, SourcePlugin, SourceRequest, TextProcessingPlan, TextProcessingRequest,
    TextProcessorDescription, UiActionRequest, UiActionResult, UiExtension, WallpaperItem,
    WallpaperPage, WidgetContentRequest, WidgetContentResult, WidgetDescription,
};
use wasmi::{Config, Engine, Linker, Module, Store, StoreLimits, StoreLimitsBuilder};

use crate::package::{
    PluginLocaleBundle, RegistryError, SourceDescriptor, load_package_i18n, load_verified_logo,
    load_verified_module, parse_package_manifest, validate_package_manifest,
};
use crate::validation::validate_description;

const MAX_MESSAGE_BYTES: usize = 16 * 1024 * 1024;
const MAX_MEMORY_BYTES: usize = 32 * 1024 * 1024;
const FUEL_PER_CALL: u64 = 10_000_000;
const FUEL_PER_INPUT_BYTE: u64 = 1_024;
// HTTP response bytes currently cross the JSON ABI as integer arrays. Whole
// portfolio feeds need more parsing work than short API pages; retain a hard
// ceiling without clipping the size-scaled allowance at roughly 185 KiB.
const MAX_FUEL_PER_CALL: u64 = 1_000_000_000;

const MAX_MODULE_CACHE_ENTRIES: usize = 64;

pub(crate) struct CachedWasmModule {
    engine: Engine,
    module: Module,
    description: PluginDescription,
    module_sha256_hex: String,
}

static WASM_MODULE_CACHE: OnceLock<RwLock<HashMap<[u8; 32], Arc<CachedWasmModule>>>> =
    OnceLock::new();

fn wasm_module_cache() -> &'static RwLock<HashMap<[u8; 32], Arc<CachedWasmModule>>> {
    WASM_MODULE_CACHE.get_or_init(|| RwLock::new(HashMap::new()))
}

fn compile_checked_module(module_bytes: &[u8]) -> Result<(Engine, Module), RegistryError> {
    let mut config = Config::default();
    config.consume_fuel(true);
    let engine = Engine::new(&config);
    let module =
        Module::new(&engine, module_bytes).map_err(|error| RegistryError::Wasm(error.to_string()))?;
    if let Some(import) = module.imports().next() {
        return Err(RegistryError::Wasm(format!(
            "imports are forbidden (requested {}::{})",
            import.module(),
            import.name()
        )));
    }
    Ok((engine, module))
}

fn cached_wasm_module(module_bytes: &[u8]) -> Result<Arc<CachedWasmModule>, RegistryError> {
    let digest: [u8; 32] = Sha256::digest(module_bytes).into();
    if let Ok(guard) = wasm_module_cache().read()
        && let Some(entry) = guard.get(&digest)
    {
        return Ok(Arc::clone(entry));
    }

    let (engine, module) = compile_checked_module(module_bytes)?;
    let description: PluginDescription =
        WasmSourcePlugin::invoke_compiled(&engine, &module, PluginCommand::Describe)?;
    let module_sha256_hex = digest.iter().map(|b| format!("{b:02x}")).collect();
    let entry = Arc::new(CachedWasmModule {
        engine,
        module,
        description,
        module_sha256_hex,
    });
    if let Ok(mut guard) = wasm_module_cache().write() {
        if guard.len() >= MAX_MODULE_CACHE_ENTRIES && !guard.contains_key(&digest) {
            guard.clear();
        }
        guard.insert(digest, Arc::clone(&entry));
    }
    Ok(entry)
}

pub(crate) struct WasmSourcePlugin {
    cached: Arc<CachedWasmModule>,
    pub(crate) descriptor: SourceDescriptor,
}

impl WasmSourcePlugin {
    pub(crate) fn load(package: &Path) -> Result<Self, RegistryError> {
        let package_manifest_path = package.join("plugin.toml");
        let package_manifest =
            parse_package_manifest(&fs::read_to_string(&package_manifest_path)?)?;
        validate_package_manifest(&package_manifest)?;

        let module_bytes = load_verified_module(package, &package_manifest)?;
        let logo_data_url = load_verified_logo(package, &package_manifest)?;
        let file_i18n = load_package_i18n(package)?;

        let cached = cached_wasm_module(&module_bytes)?;
        let description = cached.description.clone();
        validate_description(&package_manifest, &description)?;
        let mut manifest = description.manifest;
        let mut i18n: BTreeMap<String, PluginLocaleBundle> = BTreeMap::new();
        for (locale, localized) in &package_manifest.i18n {
            let locale = locale.trim().to_ascii_lowercase();
            if locale.is_empty() {
                continue;
            }
            let entry = i18n.entry(locale.clone()).or_default();
            if let Some(name) = localized
                .name
                .as_deref()
                .map(str::trim)
                .filter(|value| !value.is_empty())
            {
                entry.name = Some(name.to_owned());
                manifest.name_i18n.insert(locale.clone(), name.to_owned());
            }
            if let Some(desc) = localized
                .description
                .as_deref()
                .map(str::trim)
                .filter(|value| !value.is_empty())
            {
                entry.description = Some(desc.to_owned());
                manifest.description_i18n.insert(locale, desc.to_owned());
            }
        }
        for (locale, bundle) in file_i18n {
            if let Some(name) = &bundle.name {
                manifest.name_i18n.insert(locale.clone(), name.clone());
            }
            if let Some(desc) = &bundle.description {
                manifest
                    .description_i18n
                    .insert(locale.clone(), desc.clone());
            }
            let entry = i18n.entry(locale).or_default();
            if bundle.name.is_some() {
                entry.name = bundle.name;
            }
            if bundle.description.is_some() {
                entry.description = bundle.description;
            }
            if !bundle.fields.is_empty() {
                entry.fields = bundle.fields;
            }
            if !bundle.strings.is_empty() {
                entry.strings = bundle.strings;
            }
        }
        if manifest.description.trim().is_empty() {
            if let Some(desc) = package_manifest
                .description
                .as_deref()
                .map(str::trim)
                .filter(|value| !value.is_empty())
            {
                manifest.description = desc.to_owned();
            } else if let Some(desc) = manifest.description_i18n.get("en") {
                manifest.description = desc.clone();
            }
        }
        if package_manifest.builtin {
            manifest.builtin = true;
        }
        let descriptor = SourceDescriptor {
            widget: description.widget,
            ui: description.ui,
            text_processor: description.text_processor,
            setup_guide: description.setup_guide,
            content_policy: description.content_policy,
            manifest,
            image_processor: description.image_processor,
            capabilities: description.capabilities,
            config_schema: description.config_schema,
            config_ui_schema: description.config_ui_schema,
            content_schema: description.content_schema,
            content_ui_schema: description.content_ui_schema,
            authorization: description.authorization,
            logo_data_url,
            i18n,
        };
        Ok(Self { cached, descriptor })
    }

    fn invoke<T: DeserializeOwned>(&self, command: PluginCommand) -> Result<T, RegistryError> {
        Self::invoke_compiled(&self.cached.engine, &self.cached.module, command)
    }

    #[cfg(test)]
    pub(crate) fn invoke_module<T: DeserializeOwned>(
        module_bytes: &[u8],
        command: PluginCommand,
    ) -> Result<T, RegistryError> {
        let (engine, module) = compile_checked_module(module_bytes)?;
        Self::invoke_compiled(&engine, &module, command)
    }

    pub(crate) fn invoke_compiled<T: DeserializeOwned>(
        engine: &Engine,
        module: &Module,
        command: PluginCommand,
    ) -> Result<T, RegistryError> {
        let input = serde_json::to_vec(&command)
            .map_err(|error| RegistryError::Protocol(error.to_string()))?;
        if input.len() > MAX_MESSAGE_BYTES {
            return Err(RegistryError::Protocol(
                "request exceeds protocol limit".into(),
            ));
        }

        struct State {
            limits: StoreLimits,
        }
        let limits = StoreLimitsBuilder::new()
            .memory_size(MAX_MEMORY_BYTES)
            .instances(1)
            .memories(1)
            .tables(1)
            .table_elements(10_000)
            .trap_on_grow_failure(true)
            .build();
        let mut store = Store::new(engine, State { limits });
        store.limiter(|state| &mut state.limits);
        // Parsing a page with full explanations costs more than describing a
        // plugin. Scale with the bounded wire payload while retaining a hard
        // ceiling for untrusted modules, including those that never return.
        let fuel = FUEL_PER_CALL
            .saturating_add((input.len() as u64).saturating_mul(FUEL_PER_INPUT_BYTE))
            .min(MAX_FUEL_PER_CALL);
        store
            .set_fuel(fuel)
            .map_err(|error| RegistryError::Wasm(error.to_string()))?;
        let instance = Linker::new(engine)
            .instantiate_and_start(&mut store, module)
            .map_err(|error| RegistryError::Wasm(error.to_string()))?;
        let memory = instance
            .get_memory(&store, "memory")
            .ok_or_else(|| RegistryError::Wasm("missing memory export".into()))?;
        let alloc = instance
            .get_typed_func::<i32, i32>(&store, "wallpaper_plugin_alloc")
            .map_err(|error| RegistryError::Wasm(error.to_string()))?;
        let run = instance
            .get_typed_func::<(i32, i32), i64>(&store, "wallpaper_plugin_run")
            .map_err(|error| RegistryError::Wasm(error.to_string()))?;
        let free = instance
            .get_typed_func::<(i32, i32), ()>(&store, "wallpaper_plugin_free")
            .map_err(|error| RegistryError::Wasm(error.to_string()))?;

        let input_pointer = alloc
            .call(&mut store, input.len() as i32)
            .map_err(|error| RegistryError::Wasm(error.to_string()))?;
        memory
            .write(&mut store, input_pointer as usize, &input)
            .map_err(|error| RegistryError::Wasm(error.to_string()))?;
        let packed = run
            .call(&mut store, (input_pointer, input.len() as i32))
            .map_err(|error| RegistryError::Wasm(error.to_string()))? as u64;
        let output_pointer = (packed >> 32) as u32;
        let output_length = packed as u32;
        if output_length as usize > MAX_MESSAGE_BYTES {
            return Err(RegistryError::Protocol(
                "response exceeds protocol limit".into(),
            ));
        }
        let mut output = vec![0_u8; output_length as usize];
        memory
            .read(&store, output_pointer as usize, &mut output)
            .map_err(|error| RegistryError::Wasm(error.to_string()))?;
        free.call(&mut store, (output_pointer as i32, output_length as i32))
            .map_err(|error| RegistryError::Wasm(error.to_string()))?;

        let response: PluginWireResponse = serde_json::from_slice(&output)
            .map_err(|error| RegistryError::Protocol(error.to_string()))?;
        if !response.ok {
            return Err(RegistryError::Protocol(
                response
                    .error
                    .unwrap_or_else(|| "plugin returned an error".into()),
            ));
        }
        serde_json::from_value(
            response
                .value
                .ok_or_else(|| RegistryError::Protocol("plugin omitted response value".into()))?,
        )
        .map_err(|error| RegistryError::Protocol(error.to_string()))
    }

    fn plugin_result<T: DeserializeOwned>(&self, command: PluginCommand) -> Result<T, PluginError> {
        self.invoke(command)
            .map_err(|error| PluginError::InvalidResponse(error.to_string()))
    }

    fn build_request(
        &self,
        operation: PluginOperation,
        request: &SourceRequest,
    ) -> Result<HostHttpRequest, PluginError> {
        self.plugin_result(PluginCommand::BuildRequest {
            operation,
            request: request.clone(),
        })
    }

    fn parse_response(
        &self,
        operation: PluginOperation,
        request: &SourceRequest,
        response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        self.plugin_result(PluginCommand::ParseResponse {
            operation,
            request: request.clone(),
            response,
        })
    }
}

impl SourcePlugin for WasmSourcePlugin {
    fn ui(&self) -> Option<UiExtension> {
        self.descriptor.ui.clone()
    }

    fn run_ui_action(&self, request: &UiActionRequest) -> Result<UiActionResult, PluginError> {
        let ui = self.ui().ok_or(PluginError::Unsupported)?;
        if request.config.len() > 256
            || serde_json::to_vec(&request.config)
                .map_err(|e| PluginError::InvalidConfig(e.to_string()))?
                .len()
                > 64 * 1024
            || !ui
                .actions
                .iter()
                .any(|action| action.id == request.action_id)
        {
            return Err(PluginError::InvalidConfig(
                "UI action or payload is not declared/bounded".into(),
            ));
        }
        let value: UiActionResult = self.plugin_result(PluginCommand::RunUiAction {
            request: request.clone(),
        })?;
        if value.message.len() > 8192
            || serde_json::to_vec(&value.config_patch)
                .map_err(|e| PluginError::InvalidResponse(e.to_string()))?
                .len()
                > 64 * 1024
        {
            return Err(PluginError::InvalidResponse(
                "UI action response exceeds limits".into(),
            ));
        }
        Ok(value)
    }

    fn module_fingerprint(&self) -> Option<String> {
        Some(self.cached.module_sha256_hex.clone())
    }

    fn widget(&self) -> Option<WidgetDescription> {
        self.descriptor.widget.clone()
    }

    fn render_widget(
        &self,
        request: &WidgetContentRequest,
    ) -> Result<WidgetContentResult, PluginError> {
        let description = self.widget().ok_or(PluginError::Unsupported)?;
        if !description.supported_bindings.contains(&request.binding) {
            return Err(PluginError::InvalidConfig(
                "Widget does not support the requested binding".into(),
            ));
        }
        let result: WidgetContentResult = self.plugin_result(PluginCommand::RenderWidget {
            request: request.clone(),
        })?;
        result.validate(description.max_blocks)?;
        Ok(result)
    }

    fn text_processor(&self) -> Option<TextProcessorDescription> {
        self.descriptor.text_processor.clone()
    }

    fn plan_text(
        &self,
        request: &TextProcessingRequest,
    ) -> Result<TextProcessingPlan, PluginError> {
        request.validate()?;
        let description = self.text_processor().ok_or(PluginError::Unsupported)?;
        if !description.operations.contains(&request.operation) {
            return Err(PluginError::Unsupported);
        }
        let plan: TextProcessingPlan = self.plugin_result(PluginCommand::PlanText {
            request: request.clone(),
        })?;
        plan.validate()?;
        Ok(plan)
    }

    fn content_policy(&self) -> Option<ContentPolicyDescription> {
        self.descriptor.content_policy.clone()
    }

    fn order_content(&self, request: &ContentOrderRequest) -> Result<ContentOrder, PluginError> {
        self.plugin_result(PluginCommand::OrderContent {
            request: request.clone(),
        })
    }

    fn image_processor(&self) -> Option<ImageProcessorDescription> {
        self.descriptor.image_processor.clone()
    }

    fn plan_image(&self, request: &ImageProcessingRequest) -> Result<ImageRenderPlan, PluginError> {
        self.plugin_result(PluginCommand::PlanImage {
            request: request.clone(),
        })
    }

    fn manifest(&self) -> PluginManifest {
        self.descriptor.manifest.clone()
    }

    fn config_schema(&self) -> ConfigSchema {
        self.descriptor.config_schema.clone()
    }

    fn config_ui_schema(&self) -> ConfigUiSchema {
        self.descriptor.config_ui_schema.clone()
    }

    fn content_schema(&self) -> ConfigSchema {
        self.descriptor.content_schema.clone()
    }

    fn content_ui_schema(&self) -> ConfigUiSchema {
        self.descriptor.content_ui_schema.clone()
    }

    fn authorization(&self) -> Option<AuthorizationDescriptor> {
        self.descriptor.authorization.clone()
    }

    fn setup_guide(&self) -> Option<wallpaper_plugin_sdk::SourceSetupGuide> {
        self.descriptor.setup_guide.clone()
    }

    fn capabilities(&self) -> SourceCapabilities {
        self.descriptor.capabilities.clone()
    }

    fn validate_config(
        &self,
        config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<(), PluginError> {
        self.plugin_result(PluginCommand::ValidateConfig {
            config: config.clone(),
        })
    }

    fn migrate_config(
        &self,
        from_version: u32,
        config: BTreeMap<String, serde_json::Value>,
    ) -> Result<BTreeMap<String, serde_json::Value>, PluginError> {
        self.plugin_result(PluginCommand::MigrateConfig {
            from_version,
            config,
        })
    }

    fn build_list_request(&self, request: &SourceRequest) -> Result<HostHttpRequest, PluginError> {
        self.build_request(PluginOperation::List, request)
    }

    fn parse_list_response(
        &self,
        request: &SourceRequest,
        response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        self.parse_response(PluginOperation::List, request, response)
    }

    fn build_search_request(
        &self,
        request: &SourceRequest,
    ) -> Result<HostHttpRequest, PluginError> {
        self.build_request(PluginOperation::Search, request)
    }

    fn parse_search_response(
        &self,
        request: &SourceRequest,
        response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        self.parse_response(PluginOperation::Search, request, response)
    }

    fn build_random_request(
        &self,
        request: &SourceRequest,
    ) -> Result<HostHttpRequest, PluginError> {
        self.build_request(PluginOperation::Random, request)
    }

    fn parse_random_response(
        &self,
        request: &SourceRequest,
        response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        self.parse_response(PluginOperation::Random, request, response)
    }

    fn build_download_event_request(
        &self,
        item: &WallpaperItem,
        config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<Option<HostHttpRequest>, PluginError> {
        self.plugin_result(PluginCommand::BuildDownloadEvent {
            item: Box::new(item.clone()),
            config: config.clone(),
        })
    }

    fn build_authorization_refresh_request(
        &self,
        config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<Option<HostHttpRequest>, PluginError> {
        self.plugin_result(PluginCommand::BuildAuthorizationRefresh {
            config: config.clone(),
        })
    }

    fn parse_authorization_refresh_response(
        &self,
        response: HostHttpResponse,
    ) -> Result<CredentialRefresh, PluginError> {
        self.plugin_result(PluginCommand::ParseAuthorizationRefresh { response })
    }
}
