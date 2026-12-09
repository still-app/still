use std::path::PathBuf;

use anyhow::{Context, Result};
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
                    wallpaper_sources::cleanup_uninstalled_plugin(
                        &database,
                        &descriptor.manifest.id,
                    )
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
