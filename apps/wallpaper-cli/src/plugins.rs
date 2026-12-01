use std::path::PathBuf;

use anyhow::{Context, Result};
use chrono::Utc;
use clap::Subcommand;
use wallpaper_core::PortablePaths;
use wallpaper_plugin_registry::{PluginRegistry, install_package, uninstall_package_with_cleanup};
use wallpaper_storage::Database;

#[derive(Debug, Subcommand)]
pub(crate) enum PluginManagementCommand {
    /// Install or update a validated portable package directory.
    Install { package: PathBuf },
    /// Uninstall an optional plugin package while preserving downloaded library images.
    Uninstall { id: String },
    /// Show packages that were skipped during discovery.
    Issues,
}

pub(crate) fn run(
    portable_paths: &PortablePaths,
    plugin_registry: &PluginRegistry,
    command: &PluginManagementCommand,
) -> Result<()> {
    match command {
        PluginManagementCommand::Install { package } => {
            let result =
                install_package(package, &portable_paths.plugins, &portable_paths.temporary)?;
            println!(
                "{}\t{}\t{}",
                if result.updated {
                    "updated"
                } else {
                    "installed"
                },
                result.descriptor.manifest.id,
                result.descriptor.manifest.version
            );
        }
        PluginManagementCommand::Uninstall { id } => {
            let database = Database::open(&portable_paths.database)
                .with_context(|| format!("failed to open {}", portable_paths.database.display()))?;
            database.bind_portable_root(&portable_paths.root)?;
            let removed = uninstall_package_with_cleanup(
                id,
                &portable_paths.plugins,
                &portable_paths.temporary,
                |descriptor| {
                    let now = Utc::now();
                    let pid = &descriptor.manifest.id;
                    database
                        .with_transaction(|db| {
                            if let Some(mut installation) = db.plugin_installation(pid)? {
                                installation.enabled = false;
                                installation.updated_at = now;
                                installation.deleted_at = Some(now);
                                db.upsert_plugin_installation(&installation)?;
                            }
                            db.delete_all_plugin_credentials(pid)?;
                            for mut instance in db.source_instances(Some(pid))? {
                                for mut content in db.source_contents(&instance.id)? {
                                    content.enabled = false;
                                    content.updated_at = now;
                                    content.deleted_at = Some(now);
                                    db.upsert_source_content(&content)?;
                                }
                                db.delete_all_source_credentials(&instance.id)?;
                                instance.enabled = false;
                                instance.updated_at = now;
                                instance.deleted_at = Some(now);
                                db.upsert_source_instance(&instance)?;
                            }
                            Ok(())
                        })
                        .map_err(|error| error.to_string())
                },
            )?;
            println!(
                "uninstalled\t{}\t{}",
                removed.descriptor.manifest.id, removed.descriptor.manifest.version
            );
        }
        PluginManagementCommand::Issues => {
            println!(
                "{}",
                serde_json::to_string_pretty(plugin_registry.issues())?
            );
        }
    }
    Ok(())
}
