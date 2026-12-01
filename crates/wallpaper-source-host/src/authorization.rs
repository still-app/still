use std::collections::BTreeMap;

use base64::Engine as _;
use chrono::{DateTime, Utc};
use wallpaper_plugin_sdk::{CredentialTarget, HostHttpRequest};

use crate::HostError;

/// A validated grant ready for the host's credential store.
pub struct AuthorizedCredential {
    pub access_token: String,
    pub expires_at: DateTime<Utc>,
}

pub trait SecretProvider: Send + Sync {
    fn resolve(&self, reference: &str) -> Result<String, HostError>;
    fn expires_at(&self, _reference: &str) -> Result<Option<DateTime<Utc>>, HostError> {
        Ok(None)
    }
    fn update(
        &self,
        reference: &str,
        _value: &str,
        _expires_at: DateTime<Utc>,
    ) -> Result<(), HostError> {
        Err(HostError::InvalidSecretReference(format!(
            "credential backend cannot update {reference}"
        )))
    }
}

#[derive(Debug, Default)]
pub struct NoSecrets;

impl SecretProvider for NoSecrets {
    fn resolve(&self, reference: &str) -> Result<String, HostError> {
        Err(HostError::MissingSecret(reference.into()))
    }
}

pub(crate) fn apply_credentials(
    secrets: &dyn SecretProvider,
    config: &BTreeMap<String, serde_json::Value>,
    request: &mut HostHttpRequest,
) -> Result<(), HostError> {
    for injection in request.credential_injections.clone() {
        let reference = config
            .get(&injection.config_key)
            .and_then(serde_json::Value::as_str)
            .filter(|value| !value.trim().is_empty());
        let Some(reference) = reference else {
            if injection.required {
                return Err(HostError::InvalidSecretReference(format!(
                    "{} is required",
                    injection.config_key
                )));
            }
            continue;
        };
        let value = secrets.resolve(reference)?;
        if value.contains(['\r', '\n']) {
            return Err(HostError::InvalidSecretReference(
                "secret contains a line break".into(),
            ));
        }
        match injection.target {
            CredentialTarget::Header { name, prefix } => {
                request.headers.insert(name, format!("{prefix}{value}"));
            }
            CredentialTarget::Query { name } => {
                let pairs: Vec<(String, String)> = request
                    .url
                    .query_pairs()
                    .filter(|(existing, _)| existing != name.as_str())
                    .map(|(key, value)| (key.into_owned(), value.into_owned()))
                    .collect();
                request.url.set_query(None);
                let mut query = request.url.query_pairs_mut();
                query.extend_pairs(pairs);
                query.append_pair(&name, &value);
            }
            CredentialTarget::Form { name } => {
                request.form_fields.insert(name, value);
            }
            CredentialTarget::BasicPassword {
                username_config_key,
            } => {
                let username = config
                    .get(&username_config_key)
                    .and_then(serde_json::Value::as_str)
                    .ok_or_else(|| {
                        HostError::InvalidSecretReference(format!(
                            "{username_config_key} is required for HTTP Basic authorization"
                        ))
                    })?;
                let encoded =
                    base64::engine::general_purpose::STANDARD.encode(format!("{username}:{value}"));
                request
                    .headers
                    .insert("Authorization".into(), format!("Basic {encoded}"));
            }
        }
    }
    Ok(())
}
