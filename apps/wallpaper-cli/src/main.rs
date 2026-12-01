use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

mod plugins;

use anyhow::{Context, Result, anyhow, bail};
use chrono::Utc;
use clap::{Args, Parser, Subcommand, ValueEnum};
use plugins::PluginManagementCommand;
use uuid::Uuid;
use wallpaper_core::root_lease::{DEFAULT_LEASE_TIMEOUT, LeaseMode, RootLease};
use wallpaper_core::{HistoryEvent, Placement, PortablePaths, scan_path};
use wallpaper_platform::{DesktopSnapshot, DriverClient};
use wallpaper_plugin_registry::PluginRegistry;
use wallpaper_plugin_sdk::{ConfigFieldKind, SourceExecutionContext, SourcePlugin, SourceRequest};
use wallpaper_source_host::{
    HostError, ImportOptions, SecretProvider, SourceHost, SourceOperation, UreqTransport,
};
use wallpaper_storage::Database;

#[derive(Debug, Parser)]
#[command(name = "wallpaper", version, about = "Wallpaper core development CLI")]
struct Cli {
    /// Data root. Defaults to STILL_DATA_DIR or StillData/ beside the executable.
    #[arg(long, global = true)]
    portable_root: Option<PathBuf>,
    /// Explicit profile mode. Installed uses Linux XDG directories.
    #[arg(long, global = true, value_parser = ["portable", "installed"])]
    storage_mode: Option<String>,
    #[command(subcommand)]
    command: Command,
}

#[derive(Debug, Subcommand)]
enum Command {
    Init,
    Scan {
        path: PathBuf,
    },
    List {
        #[arg(long)]
        favorites: bool,
    },
    Favorite {
        asset_id: Uuid,
        #[arg(long)]
        remove: bool,
    },
    History {
        #[arg(long, default_value_t = 20)]
        limit: usize,
    },
    Displays,
    /// Manage the same native driver packages, trust and selection as the GUI.
    Driver {
        #[command(subcommand)]
        command: DriverCommand,
    },
    Paths,
    Sources {
        #[arg(long)]
        compact: bool,
    },
    Source {
        #[command(subcommand)]
        command: SourceCommand,
    },
    Plugin {
        #[command(subcommand)]
        command: PluginManagementCommand,
    },
    Set {
        path: PathBuf,
        #[arg(long)]
        display: Option<String>,
        #[arg(long, default_value = "fill")]
        placement: Placement,
    },
}

#[derive(Debug, Subcommand)]
enum DriverCommand {
    List,
    Install {
        package: PathBuf,
    },
    Authorize {
        id: String,
        #[arg(long)]
        fingerprint: String,
    },
    Revoke {
        id: String,
    },
    Select {
        id: String,
    },
    Automatic,
    Disable,
    Probe,
    Current,
    Snapshot {
        path: PathBuf,
    },
    Restore {
        path: PathBuf,
    },
}

#[derive(Debug, Subcommand)]
enum SourceCommand {
    Preview(SourceArgs),
    Import(SourceImportArgs),
    Diagnose(SourceDiagnoseArgs),
}

#[derive(Debug, Clone, Args)]
struct SourceArgs {
    /// Stable source ID shown by `wallpaper sources --compact`.
    plugin_id: String,
    #[arg(long, value_enum, default_value_t = OperationArg::List)]
    operation: OperationArg,
    #[arg(long)]
    query: Option<String>,
    #[arg(long)]
    cursor: Option<String>,
    #[arg(long, default_value_t = 8)]
    limit: u16,
    /// JSON object containing source configuration.
    #[arg(long)]
    config: Option<PathBuf>,
    /// Override a setting, for example `--set market=zh-CN`.
    #[arg(long = "set", value_name = "KEY=VALUE")]
    settings: Vec<String>,
}

#[derive(Debug, Clone, Args)]
struct SourceImportArgs {
    #[command(flatten)]
    source: SourceArgs,
    #[arg(long, default_value_t = wallpaper_source_host::DEFAULT_MAX_DOWNLOAD_BYTES)]
    max_download_bytes: u64,
    /// Select a source-provided rendition for new downloads.
    #[arg(long, default_value = "original", value_parser = ["original", "balanced", "space-saver"])]
    quality: String,
}

#[derive(Debug, Clone, Args)]
struct SourceDiagnoseArgs {
    #[command(flatten)]
    source: SourceArgs,
    /// Execute one real discovery request after local checks pass.
    #[arg(long)]
    live: bool,
}

#[derive(Debug, Clone, Copy, Default, ValueEnum)]
enum OperationArg {
    #[default]
    List,
    Search,
    Random,
}

impl From<OperationArg> for SourceOperation {
    fn from(value: OperationArg) -> Self {
        match value {
            OperationArg::List => Self::List,
            OperationArg::Search => Self::Search,
            OperationArg::Random => Self::Random,
        }
    }
}

fn main() -> Result<()> {
    let cli = Cli::parse();
    let resolution = wallpaper_core::storage_layout::resolve_storage(
        wallpaper_core::storage_layout::ResolveStorageRequest {
            root: cli.portable_root.clone(),
            mode: cli.storage_mode.as_deref().map(|value| {
                if value == "installed" {
                    wallpaper_core::storage_layout::StorageMode::Installed
                } else {
                    wallpaper_core::storage_layout::StorageMode::Portable
                }
            }),
            executable: None,
            operating_system: None,
            environment: None,
        },
    )?;
    let portable_paths = PortablePaths::from_layout(resolution.layout);
    for warning in resolution.warnings {
        eprintln!("{warning}");
    }
    if matches!(&cli.command, Command::Paths) {
        println!("{}", serde_json::to_string_pretty(&portable_paths)?);
        return Ok(());
    }
    let preview = matches!(
        &cli.command,
        Command::Source {
            command: SourceCommand::Preview(_) | SourceCommand::Diagnose(_),
        }
    );
    if !preview {
        let preparation = RootLease::acquire(
            &portable_paths.root,
            LeaseMode::Exclusive,
            DEFAULT_LEASE_TIMEOUT,
        )?;
        portable_paths.layout.prepare()?;
        drop(preparation);
    }
    // Keep the shared lease throughout discovery/downloads and all writes, not
    // merely while opening SQLite. Maintenance must not move their metadata.
    let _root_lease = if preview {
        RootLease::acquire_existing(
            &portable_paths.root,
            LeaseMode::Shared,
            DEFAULT_LEASE_TIMEOUT,
        )?
    } else {
        Some(RootLease::acquire(
            &portable_paths.root,
            LeaseMode::Shared,
            DEFAULT_LEASE_TIMEOUT,
        )?)
    };
    if !preview {
        portable_paths.ensure_layout()?;
    } else if !portable_paths.plugins.is_dir() {
        bail!(
            "No source plugins are installed in this portable root; install a plugin before previewing it"
        );
    }
    if let Command::Driver { command } = &cli.command {
        driver_command(&portable_paths, command)?;
        return Ok(());
    }
    let plugin_registry = PluginRegistry::discover(&portable_paths.plugins)
        .context("failed to load portable plugins")?;
    if let Command::Sources { compact } = &cli.command {
        print_sources(&plugin_registry, *compact)?;
        return Ok(());
    }
    if let Command::Plugin { command } = &cli.command {
        plugins::run(&portable_paths, &plugin_registry, command)?;
        return Ok(());
    }
    let database_path = portable_paths.database.clone();
    let database = if preview {
        if database_path.exists() {
            Database::open_read_only(&database_path)
        } else {
            Database::in_memory()
        }
    } else {
        Database::open(&database_path)
    }
    .with_context(|| format!("failed to open {}", database_path.display()))?;
    if !preview {
        database.bind_portable_root(&portable_paths.root)?;
    }

    match cli.command {
        Command::Init => println!("initialized {}", database_path.display()),
        Command::Scan { path } => scan(&database, &path)?,
        Command::List { favorites } => list(&database, favorites)?,
        Command::Favorite { asset_id, remove } => {
            if database.asset(asset_id)?.is_none() {
                bail!("asset {asset_id} does not exist");
            }
            database.set_favorite(asset_id, !remove)?;
            println!(
                "{} {asset_id}",
                if remove { "unfavorited" } else { "favorited" }
            );
        }
        Command::History { limit } => {
            for event in database.history(limit)? {
                println!(
                    "{}\t{}\t{}\t{}",
                    event.applied_at.to_rfc3339(),
                    event.asset_id,
                    event.display_id.as_deref().unwrap_or("all"),
                    if event.succeeded { "ok" } else { "failed" }
                );
            }
        }
        Command::Displays => {
            let platform = DriverClient::discover(&portable_paths)?.active()?;
            println!(
                "{}",
                serde_json::to_string_pretty(&platform.capabilities()?)?
            );
            for display in platform.list_displays()? {
                println!("{}", serde_json::to_string(&display)?);
            }
        }
        Command::Paths => unreachable!("handled before opening the database"),
        Command::Driver { .. } => unreachable!("handled before opening the database"),
        Command::Sources { compact } => {
            print_sources(&plugin_registry, compact)?;
        }
        Command::Source { command } => match command {
            SourceCommand::Preview(arguments) => {
                preview_source(&plugin_registry, &database, &arguments)?
            }
            SourceCommand::Import(arguments) => import_source(
                &plugin_registry,
                &database,
                &arguments,
                &portable_paths.source_files,
            )?,
            SourceCommand::Diagnose(arguments) => {
                diagnose_source(&plugin_registry, &database, &arguments)?
            }
        },
        Command::Plugin { .. } => unreachable!("handled before opening the database"),
        Command::Set {
            path,
            display,
            placement,
        } => {
            let path = std::fs::canonicalize(path).context("wallpaper image is unavailable")?;
            if !path.is_file() {
                bail!("set requires one local image file");
            }
            let asset = scan_path(&path)?
                .into_iter()
                .next()
                .map(|value| value.asset)
                .ok_or_else(|| anyhow!("set requires a supported local image file"))?;
            database.upsert_asset(&asset)?;
            let applied = (|| -> Result<Option<String>> {
                let platform = DriverClient::discover(&portable_paths)?.active()?;
                Ok(platform.set_desktop(&path, placement, display.as_deref())?)
            })();
            database.record_history(&HistoryEvent {
                id: Uuid::new_v4(),
                asset_id: asset.id,
                display_id: match &applied {
                    Ok(target) => target.clone(),
                    Err(_) => display,
                },
                rule_id: None,
                applied_at: Utc::now(),
                succeeded: applied.is_ok(),
                error_code: applied
                    .as_ref()
                    .err()
                    .map(|error| error.to_string().chars().take(1000).collect()),
            })?;
            applied?;
            println!("wallpaper applied");
        }
    }
    Ok(())
}

fn driver_command(paths: &PortablePaths, command: &DriverCommand) -> Result<()> {
    let client = DriverClient::discover(paths)?;
    match command {
        DriverCommand::List => println!("{}", serde_json::to_string_pretty(&client.installed()?)?),
        DriverCommand::Install { package } => println!(
            "installed {}; review `wallpaper driver list` and authorize its fingerprint before selecting it",
            client.install(package)?
        ),
        DriverCommand::Authorize { id, fingerprint } => client.authorize(id, fingerprint)?,
        DriverCommand::Revoke { id } => client.revoke(id)?,
        DriverCommand::Select { id } => client.select(id)?,
        DriverCommand::Automatic => client.automatic()?,
        DriverCommand::Disable => client.disable()?,
        DriverCommand::Probe => println!(
            "{}",
            serde_json::to_string_pretty(&client.active()?.capabilities()?)?
        ),
        DriverCommand::Current => println!(
            "{}",
            serde_json::to_string_pretty(&client.active()?.current_desktop_wallpapers()?)?
        ),
        DriverCommand::Snapshot { path } => {
            let snapshot = client.active()?.capture_desktop_state()?.ok_or_else(|| {
                anyhow!("Selected driver cannot capture exact native desktop state")
            })?;
            if path.exists() {
                bail!("snapshot output already exists; choose a new filename");
            }
            let mut options = std::fs::OpenOptions::new();
            options.create_new(true).write(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                options.mode(0o600);
            }
            let mut file = options.open(path)?;
            wallpaper_core::private_storage::protect_private_file(path, false)?;
            use std::io::Write;
            file.write_all(&serde_json::to_vec_pretty(&snapshot)?)?;
            file.sync_all()?;
        }
        DriverCommand::Restore { path } => {
            let meta = std::fs::symlink_metadata(path)?;
            if !meta.is_file() || meta.file_type().is_symlink() || meta.len() > 1024 * 1024 {
                bail!("snapshot must be a regular non-linked JSON file up to 1 MiB");
            }
            use std::io::Read;
            let mut bytes = Vec::new();
            std::fs::File::open(path)?
                .take(1024 * 1024 + 1)
                .read_to_end(&mut bytes)?;
            if bytes.len() > 1024 * 1024 {
                bail!("snapshot exceeds 1 MiB");
            }
            let snapshot: DesktopSnapshot = serde_json::from_slice(&bytes)?;
            client.active()?.restore_desktop_state(&snapshot)?;
        }
    }
    Ok(())
}

struct DatabaseSecrets {
    values: BTreeMap<String, String>,
}

impl SecretProvider for DatabaseSecrets {
    fn resolve(&self, reference: &str) -> Result<String, HostError> {
        self.values
            .get(reference)
            .cloned()
            .ok_or_else(|| HostError::MissingSecret(reference.into()))
    }
}

fn database_secrets(
    database: &Database,
    config: &BTreeMap<String, serde_json::Value>,
) -> Result<DatabaseSecrets> {
    let mut values = BTreeMap::new();
    for reference in config.values().filter_map(serde_json::Value::as_str) {
        let Some(value) = reference.strip_prefix("db:") else {
            continue;
        };
        let Some((plugin_id, field_key)) = value.rsplit_once(':') else {
            continue;
        };
        if let Some(secret) = database.plugin_credential(plugin_id, field_key)? {
            values.insert(reference.to_owned(), secret);
        }
    }
    Ok(DatabaseSecrets { values })
}

fn preview_source(
    registry: &PluginRegistry,
    database: &Database,
    arguments: &SourceArgs,
) -> Result<()> {
    let plugin = installed_plugin(registry, &arguments.plugin_id)?;
    let request = source_request(database, plugin.as_ref(), arguments)?;
    let page = SourceHost::new(UreqTransport, database_secrets(database, &request.config)?)
        .discover(plugin.as_ref(), arguments.operation.into(), &request)
        .with_context(|| format!("source {} failed", arguments.plugin_id))?;
    println!("{}", serde_json::to_string_pretty(&page)?);
    Ok(())
}

fn diagnose_source(
    registry: &PluginRegistry,
    database: &Database,
    arguments: &SourceDiagnoseArgs,
) -> Result<()> {
    let plugin = installed_plugin(registry, &arguments.source.plugin_id)?;
    let manifest = plugin.manifest();
    let request = source_request(database, plugin.as_ref(), &arguments.source)?;
    let mut credentials = Vec::new();
    let mut credential_errors = Vec::new();
    for field in plugin
        .config_schema()
        .fields
        .into_iter()
        .filter(|field| field.sensitive)
    {
        let reference = request
            .config
            .get(&field.key)
            .and_then(serde_json::Value::as_str)
            .filter(|value| !value.is_empty());
        let (configured, backend, status) = match reference {
            None if field.required => {
                credential_errors.push(format!("missing {}", field.label));
                (false, "none", "required")
            }
            None => (false, "none", "optional"),
            Some(reference) => {
                match database_secrets(database, &request.config)?.resolve(reference) {
                    Ok(_) => (true, "portable_database", "available"),
                    Err(_) => {
                        credential_errors.push(format!(
                            "{} is not stored in the portable database",
                            field.label
                        ));
                        (false, "portable_database", "unavailable")
                    }
                }
            }
        };
        credentials.push(serde_json::json!({
            "field": field.key,
            "configured": configured,
            "backend": backend,
            "status": status,
        }));
    }
    let live_items = if arguments.live && credential_errors.is_empty() {
        Some(
            SourceHost::new(UreqTransport, database_secrets(database, &request.config)?)
                .discover(plugin.as_ref(), arguments.source.operation.into(), &request)
                .with_context(|| {
                    format!("source {} live check failed", arguments.source.plugin_id)
                })?
                .items
                .len(),
        )
    } else {
        None
    };
    println!(
        "{}",
        serde_json::to_string_pretty(&serde_json::json!({
            "pluginId": manifest.id,
            "pluginVersion": manifest.version,
            "apiVersion": manifest.api_version,
            "configSchemaVersion": plugin.config_schema().version,
            "configuration": "valid",
            "credentials": credentials,
            "liveRequested": arguments.live,
            "liveItems": live_items,
            "ok": credential_errors.is_empty() && (!arguments.live || live_items.is_some()),
        }))?
    );
    if !credential_errors.is_empty() {
        bail!(
            "credential diagnostics failed: {}",
            credential_errors.join("; ")
        );
    }
    Ok(())
}

fn import_source(
    registry: &PluginRegistry,
    database: &Database,
    arguments: &SourceImportArgs,
    source_cache: &Path,
) -> Result<()> {
    let plugin = installed_plugin(registry, &arguments.source.plugin_id)?;
    let request = source_request(database, plugin.as_ref(), &arguments.source)?;
    let host = SourceHost::new(UreqTransport, database_secrets(database, &request.config)?);
    let page = host
        .discover(plugin.as_ref(), arguments.source.operation.into(), &request)
        .with_context(|| format!("source {} failed", arguments.source.plugin_id))?;
    if page.items.is_empty() {
        bail!("source returned no importable images");
    }
    let mut options = ImportOptions::new(source_cache.join(&arguments.source.plugin_id));
    options.max_download_bytes = arguments.max_download_bytes;
    options.quality = match arguments.quality.as_str() {
        "balanced" => wallpaper_source_host::DownloadQuality::Balanced,
        "space-saver" => wallpaper_source_host::DownloadQuality::SpaceSaver,
        _ => wallpaper_source_host::DownloadQuality::Original,
    };
    let mut imported = 0_usize;
    let mut reused = 0_usize;
    let mut failures = Vec::new();
    for item in &page.items {
        if let Some(asset) = database
            .asset_by_source(&arguments.source.plugin_id, &item.id)?
            .filter(wallpaper_core::Asset::is_available)
        {
            reused += 1;
            println!(
                "cached\t{}\t{}\t{}",
                asset.id,
                item.title.as_deref().unwrap_or(&item.id),
                asset
                    .local_path
                    .as_deref()
                    .map(|path| path.display().to_string())
                    .unwrap_or_default()
            );
            continue;
        }
        match host.import_item(plugin.as_ref(), &request.config, item, &options) {
            Ok(asset) => {
                database.upsert_asset(&asset)?;
                imported += 1;
                println!(
                    "imported\t{}\t{}\t{}",
                    asset.id,
                    item.title.as_deref().unwrap_or(&item.id),
                    asset
                        .local_path
                        .as_deref()
                        .map(|path| path.display().to_string())
                        .unwrap_or_default()
                );
            }
            Err(error) => failures.push(format!("{}: {error}", item.id)),
        }
    }
    eprintln!(
        "source import finished: {imported} imported, {reused} cached, {} failed",
        failures.len()
    );
    for failure in &failures {
        eprintln!("failed\t{failure}");
    }
    if imported == 0 && reused == 0 {
        return Err(anyhow!("all source downloads failed"));
    }
    Ok(())
}

fn source_request(
    database: &Database,
    plugin: &dyn SourcePlugin,
    arguments: &SourceArgs,
) -> Result<SourceRequest> {
    let mut config = default_source_config(plugin);
    if let Some(stored) = database.plugin_installation(&arguments.plugin_id)? {
        config.extend(stored.config);
    }
    if let Some(path) = &arguments.config {
        let bytes =
            std::fs::read(path).with_context(|| format!("failed to read {}", path.display()))?;
        let from_file: BTreeMap<String, serde_json::Value> = serde_json::from_slice(&bytes)
            .with_context(|| format!("{} must contain one JSON object", path.display()))?;
        config.extend(from_file);
    }
    for setting in &arguments.settings {
        let (key, raw_value) = setting
            .split_once('=')
            .ok_or_else(|| anyhow!("setting must use KEY=VALUE: {setting}"))?;
        if key.trim().is_empty() {
            bail!("setting key cannot be empty");
        }
        let value = serde_json::from_str(raw_value)
            .unwrap_or_else(|_| serde_json::Value::String(raw_value.into()));
        config.insert(key.into(), value);
    }
    let requested_at = Utc::now();
    let request = SourceRequest {
        context: SourceExecutionContext {
            random_seed: requested_at.timestamp_nanos_opt().unwrap_or_default() as u64,
            requested_at,
        },
        config,
        query: arguments.query.clone(),
        cursor: arguments.cursor.clone(),
        limit: arguments.limit.clamp(1, 100),
    };
    plugin.validate_config(&request.config)?;
    Ok(request)
}

fn default_source_config(plugin: &dyn SourcePlugin) -> BTreeMap<String, serde_json::Value> {
    plugin
        .config_schema()
        .fields
        .into_iter()
        .filter_map(|field| {
            let value = match field.kind {
                ConfigFieldKind::Text { default } => default.map(serde_json::Value::String),
                ConfigFieldKind::Url { default } => {
                    default.map(|url| serde_json::Value::String(url.to_string()))
                }
                ConfigFieldKind::Number { default } => default
                    .and_then(serde_json::Number::from_f64)
                    .map(serde_json::Value::Number),
                ConfigFieldKind::Toggle { default } => Some(serde_json::Value::Bool(default)),
                ConfigFieldKind::Select { options } => options
                    .first()
                    .map(|option| serde_json::Value::String(option.value.clone())),
                ConfigFieldKind::MultiSelect { .. } => Some(serde_json::json!([])),
                ConfigFieldKind::NumberMap { .. } => Some(serde_json::json!({})),
                ConfigFieldKind::Color
                | ConfigFieldKind::Resolution
                | ConfigFieldKind::AspectRatio
                | ConfigFieldKind::SecretReference => None,
            }?;
            Some((field.key, value))
        })
        .collect()
}

fn installed_plugin(
    registry: &PluginRegistry,
    plugin_id: &str,
) -> Result<std::sync::Arc<dyn SourcePlugin>> {
    registry
        .find(plugin_id)
        .ok_or_else(|| anyhow!("source plugin is not installed: {plugin_id}"))
}

fn print_sources(registry: &PluginRegistry, compact: bool) -> Result<()> {
    let descriptors = registry.descriptors();
    if compact {
        for source in descriptors {
            println!(
                "{}\t{}\t{}",
                source.manifest.id, source.manifest.version, source.manifest.name
            );
        }
    } else {
        println!("{}", serde_json::to_string_pretty(&descriptors)?);
    }
    Ok(())
}

fn scan(database: &Database, path: &Path) -> Result<()> {
    let discovered = scan_path(path)?;
    for item in &discovered {
        database.upsert_asset(&item.asset)?;
    }
    println!("indexed {} image(s)", discovered.len());
    Ok(())
}

fn list(database: &Database, favorites_only: bool) -> Result<()> {
    let favorite_ids: std::collections::HashSet<_> = database
        .favorites()?
        .into_iter()
        .filter(|favorite| favorite.deleted_at.is_none())
        .map(|favorite| favorite.asset_id)
        .collect();
    for asset in database.list_assets()? {
        if favorites_only && !favorite_ids.contains(&asset.id) {
            continue;
        }
        println!(
            "{}\t{}x{}\t{}{}",
            asset.id,
            asset.width,
            asset.height,
            if favorite_ids.contains(&asset.id) {
                "★ "
            } else {
                ""
            },
            asset
                .local_path
                .as_ref()
                .map(|path| path.display().to_string())
                .or(asset.source_page_url)
                .unwrap_or_default()
        );
    }
    Ok(())
}
