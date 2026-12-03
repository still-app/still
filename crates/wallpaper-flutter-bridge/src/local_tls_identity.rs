//! Device-bound LAN identity. Never exported as part of a portable backup.

use std::{
    fs::{self, OpenOptions},
    io::{self, Write},
    path::{Path, PathBuf},
};

use chrono::{Datelike, Utc};
use rcgen::{CertificateParams, DistinguishedName, DnType, ExtendedKeyUsagePurpose, KeyPair};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use wallpaper_core::{PortablePaths, private_storage};
use wallpaper_storage::StorageError;
use x509_parser::pem::parse_x509_pem;

const DIRECTORY: &str = "wallpaper-sync-identity-v2";
const CERTIFICATE: &str = "certificate.pem";
const KEY: &str = "private-key.pem";
const MAX_PEM_BYTES: u64 = 16 * 1024;

pub(super) fn execute(root: PathBuf) -> Result<Value, String> {
    let database = super::open_database(root.clone())?;
    let paths = PortablePaths::open_root(root).map_err(|e| e.to_string())?;
    // The existing profile transaction serializes creation across processes.
    // Rename publishes both files together; a failed generation publishes none.
    database
        .with_transaction(|_| {
            identity(&paths.layout.config)
                .map_err(|error| StorageError::InvalidInput(error.to_string()))
        })
        .map_err(|error| format!("Cannot open LAN device identity: {error}"))
}

fn identity(config: &Path) -> Result<Value, Box<dyn std::error::Error>> {
    let parent = config.join("permissions");
    private_storage::ensure_private_directory(&parent, true)?;
    let directory = parent.join(DIRECTORY);
    match fs::symlink_metadata(&directory) {
        Ok(_) => private_storage::ensure_private_directory(&directory, true)?,
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            create_identity(&parent, &directory)?;
        }
        Err(error) => return Err(error.into()),
    }
    // Never replace an invalid existing identity: doing so would silently break
    // peer pins and turn an unexpected local file change into a new identity.
    read_identity(&directory)
}

fn create_identity(parent: &Path, destination: &Path) -> Result<(), Box<dyn std::error::Error>> {
    let staging = tempfile::Builder::new()
        .prefix(".wallpaper-sync-identity-v2-")
        .tempdir_in(parent)?;
    private_storage::ensure_private_directory(staging.path(), true)?;
    let key = KeyPair::generate()?;
    let mut parameters = CertificateParams::new(vec!["still.local".into(), "localhost".into()])?;
    parameters.distinguished_name = DistinguishedName::new();
    // Each self-signed leaf needs its own issuer DN. A TLS context may hold
    // several paired leaves; identical names can select the wrong trust anchor.
    let public_id = format!("{:x}", Sha256::digest(key.public_key_raw()));
    parameters.distinguished_name.push(
        DnType::CommonName,
        format!("Still LAN {}", &public_id[..32]),
    );
    parameters.is_ca = rcgen::IsCa::ExplicitNoCa;
    parameters.not_before = rcgen::date_time_ymd(Utc::now().year() - 1, 1, 1);
    parameters.not_after = rcgen::date_time_ymd(Utc::now().year() + 10, 1, 1);
    // Leave KU absent on the directly trusted self-signed leaf. BoringSSL's
    // issuer check rejects a trust anchor whose KU lacks keyCertSign, although
    // this certificate must not become a CA. Explicit non-CA + TLS EKU remain.
    parameters.extended_key_usages = vec![
        ExtendedKeyUsagePurpose::ServerAuth,
        ExtendedKeyUsagePurpose::ClientAuth,
    ];
    let certificate = parameters.self_signed(&key)?;
    write_private(&staging.path().join(KEY), key.serialize_pem().as_bytes())?;
    write_private(
        &staging.path().join(CERTIFICATE),
        certificate.pem().as_bytes(),
    )?;
    read_identity(staging.path())?;
    fs::rename(staging.path(), destination)?;
    Ok(())
}

fn write_private(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.open(path)?;
    // Apply Windows ACL before writing any private material.
    private_storage::protect_private_file(path, false)?;
    file.write_all(bytes)?;
    file.sync_all()
}

fn read_private(path: &Path) -> Result<String, Box<dyn std::error::Error>> {
    let metadata = fs::symlink_metadata(path)?;
    if !metadata.is_file() || metadata.len() > MAX_PEM_BYTES {
        return Err("LAN identity must contain bounded regular PEM files".into());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if metadata.nlink() != 1 {
            return Err("LAN identity cannot use hard links".into());
        }
    }
    private_storage::protect_private_file(path, false)?;
    Ok(fs::read_to_string(path)?)
}

fn read_identity(directory: &Path) -> Result<Value, Box<dyn std::error::Error>> {
    let certificate_pem = read_private(&directory.join(CERTIFICATE))?;
    let key_path = directory.join(KEY);
    let key = KeyPair::from_pem(&read_private(&key_path)?)?;
    let (remaining, pem) = parse_x509_pem(certificate_pem.as_bytes())?;
    if !remaining.iter().all(u8::is_ascii_whitespace) || pem.label != "CERTIFICATE" {
        return Err("LAN identity must contain exactly one certificate".into());
    }
    let certificate = pem.parse_x509()?;
    let usages = certificate
        .extended_key_usage()?
        .ok_or("LAN identity has no TLS usage")?;
    if certificate.issuer() != certificate.subject()
        || !certificate.validity().is_valid()
        || certificate.public_key().subject_public_key.data.as_ref() != key.public_key_raw()
        || !usages.value.server_auth
        || !usages.value.client_auth
    {
        return Err("LAN identity certificate and private key are invalid or do not match".into());
    }
    certificate.verify_signature(None)?;
    Ok(json!({
        "certificate_pem": certificate_pem,
        "certificate_sha256": format!("{:x}", Sha256::digest(&pem.contents)),
        "private_key_path": wallpaper_core::clean_windows_path(fs::canonicalize(key_path)?),
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn identity_survives_restart_and_concurrent_open_without_exporting_key() {
        let root = tempfile::tempdir().unwrap();
        let first = execute(root.path().to_path_buf()).unwrap();
        let handles = (0..4)
            .map(|_| {
                let path = root.path().to_path_buf();
                std::thread::spawn(move || execute(path).unwrap())
            })
            .collect::<Vec<_>>();
        for handle in handles {
            assert_eq!(first, handle.join().unwrap());
        }
        assert_eq!(first["certificate_sha256"].as_str().unwrap().len(), 64);
        let key = Path::new(first["private_key_path"].as_str().unwrap());
        assert!(key.is_absolute());
        assert!(!first.to_string().contains("PRIVATE KEY"));
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                fs::metadata(key).unwrap().permissions().mode() & 0o777,
                0o600
            );
            assert_eq!(
                fs::metadata(key.parent().unwrap())
                    .unwrap()
                    .permissions()
                    .mode()
                    & 0o777,
                0o700
            );
        }
    }

    #[test]
    fn broken_or_mismatched_identity_is_not_replaced() {
        let root = tempfile::tempdir().unwrap();
        let first = execute(root.path().to_path_buf()).unwrap();
        let key = Path::new(first["private_key_path"].as_str().unwrap());
        let certificate = fs::read(key.parent().unwrap().join(CERTIFICATE)).unwrap();
        fs::write(key, KeyPair::generate().unwrap().serialize_pem()).unwrap();
        assert!(
            execute(root.path().to_path_buf())
                .unwrap_err()
                .contains("do not match")
        );
        assert_eq!(
            certificate,
            fs::read(key.parent().unwrap().join(CERTIFICATE)).unwrap()
        );
        fs::write(key, "invalid PEM").unwrap();
        assert!(execute(root.path().to_path_buf()).is_err());
        assert_eq!(fs::read_to_string(key).unwrap(), "invalid PEM");
    }

    #[test]
    fn hard_linked_private_key_is_rejected_without_modifying_external_file() {
        let root = tempfile::tempdir().unwrap();
        let first = execute(root.path().to_path_buf()).unwrap();
        let key = Path::new(first["private_key_path"].as_str().unwrap());
        let outside = root.path().join("external-key");
        fs::rename(key, &outside).unwrap();
        fs::hard_link(&outside, key).unwrap();
        let original = fs::read(&outside).unwrap();
        assert!(execute(root.path().to_path_buf()).is_err());
        assert_eq!(fs::read(outside).unwrap(), original);
    }

    #[cfg(unix)]
    #[test]
    fn symbolic_identity_directory_is_rejected() {
        let root = tempfile::tempdir().unwrap();
        let external = tempfile::tempdir().unwrap();
        let permissions = root.path().join("permissions");
        fs::create_dir(&permissions).unwrap();
        std::os::unix::fs::symlink(external.path(), permissions.join(DIRECTORY)).unwrap();
        assert!(execute(root.path().to_path_buf()).is_err());
        assert_eq!(fs::read_dir(external.path()).unwrap().count(), 0);
    }
}
