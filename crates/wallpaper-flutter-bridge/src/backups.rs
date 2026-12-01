use std::fs::{self, File, OpenOptions};
use std::io::{self, BufReader, BufWriter, Write};
use std::path::{Path, PathBuf};

use age::secrecy::SecretString;
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;
use wallpaper_core::PortablePaths;
use wallpaper_storage::Database;

#[derive(Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
pub(super) enum Command {
    ExportDatabase { include_credentials: bool },
    ValidateRestoreDatabase { path: Option<PathBuf> },
    RestoreDatabase { path: Option<PathBuf> },
    Encrypt { path: PathBuf, password: String },
    Decrypt { path: PathBuf, password: String },
}

// Never derive Debug for requests carrying a password.
impl std::fmt::Debug for Command {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("BackupCommand(<redacted>)")
    }
}

pub(super) fn execute(root: PathBuf, command: Command) -> Result<Value, String> {
    if !root.is_absolute() {
        return Err("Portable root must be absolute".into());
    }
    let paths = PortablePaths::open_root(root).map_err(|error| error.to_string())?;
    // Restore is the final persistent commit after Dart installs its validated
    // metadata. Recreating missing metadata directories here would escape its
    // rollback journal if SQLite reports BUSY. Preparation owns only temp files;
    // the earlier validation command creates/checks the ordinary root layout.
    if !matches!(command, Command::RestoreDatabase { .. }) {
        paths.ensure_layout().map_err(message)?;
    }
    let output = paths.temporary.join(format!("backup-{}", Uuid::new_v4()));
    let result = match command {
        Command::ValidateRestoreDatabase { path } => {
            if let Some(path) = &path {
                require_owned_path(path, &paths.temporary)?;
            }
            Database::validate_restore_backup(&paths.database, path.as_deref()).map_err(message)?;
            return Ok(Value::Null);
        }
        Command::RestoreDatabase { path } => {
            if let Some(path) = &path {
                require_owned_path(path, &paths.temporary)?;
            }
            Database::restore_backup_in_place(&paths.database, path.as_deref()).map_err(message)?;
            return Ok(Value::Null);
        }
        Command::ExportDatabase {
            include_credentials,
        } => {
            let database = Database::open(&paths.database).map_err(message)?;
            database.bind_portable_root(&paths.root).map_err(message)?;
            database
                .export_backup(&output, include_credentials)
                .map_err(message)
        }
        Command::Encrypt { path, password } => {
            if password.chars().count() < 12 {
                return Err("Use a backup password of at least 12 characters".into());
            }
            require_owned_path(&path, &paths.temporary)?;
            encrypt(&path, &output, password)
        }
        Command::Decrypt { path, password } => {
            require_owned_path(&path, &paths.root.join("backups"))?;
            decrypt(&path, &output, password)
        }
    };
    if let Err(error) = result {
        let _ = fs::remove_file(&output);
        return Err(error);
    }
    Ok(json!(output))
}

fn require_owned_path(path: &Path, parent: &Path) -> Result<(), String> {
    if path
        .file_name()
        .and_then(|name| name.to_str())
        .is_some_and(wallpaper_core::root_lease::is_root_coordination_file)
    {
        return Err("Root coordination metadata is not portable backup data".into());
    }
    let resolved = path.canonicalize().map_err(message)?;
    let parent = parent.canonicalize().map_err(message)?;
    if !resolved.starts_with(parent) || !resolved.is_file() {
        return Err("Backup path is outside its portable directory".into());
    }
    Ok(())
}

fn create_private(path: &Path) -> io::Result<File> {
    let mut options = OpenOptions::new();
    options.create_new(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options.open(path)
}

fn encrypt(source: &Path, target: &Path, password: String) -> Result<(), String> {
    let input = File::open(source).map_err(message)?;
    let output = BufWriter::new(create_private(target).map_err(message)?);
    let encryptor = age::Encryptor::with_user_passphrase(SecretString::new(password.into()));
    let mut encrypted = encryptor.wrap_output(output).map_err(message)?;
    io::copy(&mut BufReader::new(input), &mut encrypted).map_err(message)?;
    let mut output = encrypted.finish().map_err(message)?;
    output.flush().map_err(message)?;
    output.get_ref().sync_all().map_err(message)
}

fn decrypt(source: &Path, target: &Path, password: String) -> Result<(), String> {
    let input = BufReader::new(File::open(source).map_err(message)?);
    let decryptor =
        age::Decryptor::new_buffered(input).map_err(|_| "Invalid encrypted backup".to_owned())?;
    if !decryptor.is_scrypt() {
        return Err("This backup requires a password".into());
    }
    let mut identity = age::scrypt::Identity::new(SecretString::new(password.into()));
    identity.set_max_work_factor(20);
    let mut decrypted = decryptor
        .decrypt(std::iter::once(&identity as &dyn age::Identity))
        .map_err(|_| "Incorrect password or damaged backup".to_owned())?;
    let mut output = BufWriter::new(create_private(target).map_err(message)?);
    io::copy(&mut decrypted, &mut output)
        .map_err(|_| "Encrypted backup is incomplete or damaged".to_owned())?;
    output.flush().map_err(message)?;
    output.get_ref().sync_all().map_err(message)
}

fn message(error: impl std::fmt::Display) -> String {
    error.to_string()
}
