use super::validation::{message, sensitive_field, validate_proxy};
use super::{Command, Config, SourceContext};
use chrono::{DateTime, Utc};
use serde_json::{Value, json};
use std::path::PathBuf;
use url::Url;
use wallpaper_core::SourceInstance;
use wallpaper_plugin_sdk::SourcePlugin;
use wallpaper_source_host::{HostError, SecretProvider, SourceHost, UreqTransport};
use wallpaper_storage::Database;

impl SourceContext {
    pub(super) fn proxy_command(&self, command: Command) -> Result<Value, String> {
        match command {
            Command::GetProxy => Ok(json!({
                "url": self.database.setting("network.proxy_url").map_err(message)?.unwrap_or_default(),
                "username": self.database.setting("network.proxy_username").map_err(message)?.unwrap_or_default(),
                "passwordConfigured": self.database.setting("network.proxy_password").map_err(message)?.is_some_and(|value| !value.is_empty()),
            })),
            Command::SaveProxy {
                url,
                username,
                password,
            } => {
                let url = url.trim();
                if !url.is_empty() {
                    validate_proxy(url)?;
                }
                self.database
                    .with_transaction(|database| {
                        database.set_setting("network.proxy_url", url)?;
                        database.set_setting("network.proxy_username", username.trim())?;
                        if let Some(password) = password {
                            database.set_setting("network.proxy_password", &password)?;
                        }
                        Ok(())
                    })
                    .map_err(message)?;
                Ok(Value::Null)
            }
            _ => unreachable!("only proxy commands are routed here"),
        }
    }

    /// First-time grants and later renewal share the source host's typed
    /// authorization request. The desktop owns persistence and never returns
    /// token values across the UI bridge.
    pub(super) fn prepare_authorization(
        &self,
        instance: &SourceInstance,
        plugin: &dyn SourcePlugin,
        config: &mut Config,
        host: &SourceHost<UreqTransport, DatabaseSecrets>,
        proxy: Option<&Url>,
    ) -> Result<(), String> {
        let Some(authorization) = plugin.authorization() else {
            return Ok(());
        };
        let key = authorization.access_credential_key;
        if config
            .get(&key)
            .and_then(Value::as_str)
            .is_some_and(|value| !value.is_empty())
        {
            return Ok(());
        }
        sensitive_field(&plugin.config_schema(), &key)?;
        if plugin
            .build_authorization_refresh_request(config)
            .map_err(message)?
            .is_none()
        {
            return Ok(());
        }
        let token = host
            .authorize_with_proxy(plugin, config, proxy)
            .map_err(message)?;
        let reference = format!("db:{}:{key}", instance.id);
        let mut authorized = instance.clone();
        authorized.config.insert(key.clone(), json!(reference));
        authorized.updated_at = Utc::now();
        self.database
            .with_transaction(|database| {
                database.set_source_credential(
                    &instance.id,
                    &key,
                    &token.access_token,
                    Some(token.expires_at),
                    None,
                )?;
                database.upsert_source_instance(&authorized)
            })
            .map_err(message)?;
        config.insert(key, json!(reference));
        Ok(())
    }

    pub(super) fn proxy(&self, enabled: bool) -> Result<Option<Url>, String> {
        if !enabled {
            return Ok(None);
        }
        let url = self
            .database
            .setting("network.proxy_url")
            .map_err(message)?
            .ok_or("Configure the application proxy first")?;
        let mut url = validate_proxy(&url)?;
        let username = self
            .database
            .setting("network.proxy_username")
            .map_err(message)?
            .unwrap_or_default();
        let password = self
            .database
            .setting("network.proxy_password")
            .map_err(message)?
            .unwrap_or_default();
        if !password.is_empty() && username.is_empty() {
            return Err("Proxy password requires a username".into());
        }
        if !username.is_empty() {
            url.set_username(&username)
                .map_err(|_| "Invalid proxy username")?;
        }
        if !password.is_empty() {
            url.set_password(Some(&password))
                .map_err(|_| "Invalid proxy password")?;
        }
        Ok(Some(url))
    }
}

pub(super) struct DatabaseSecrets {
    pub(super) path: PathBuf,
    pub(super) instance_id: String,
}

impl DatabaseSecrets {
    fn field<'a>(&self, reference: &'a str) -> Result<&'a str, HostError> {
        let (id, field) = reference
            .strip_prefix("db:")
            .and_then(|value| value.rsplit_once(':'))
            .ok_or_else(|| {
                HostError::InvalidSecretReference("Invalid database credential reference".into())
            })?;
        if id != self.instance_id || field.is_empty() {
            return Err(HostError::InvalidSecretReference(
                "Credential belongs to another source".into(),
            ));
        }
        Ok(field)
    }

    fn database(&self) -> Result<Database, HostError> {
        Database::open(&self.path)
            .map_err(|_| HostError::MissingSecret("Credential database is unavailable".into()))
    }
}

impl SecretProvider for DatabaseSecrets {
    fn resolve(&self, reference: &str) -> Result<String, HostError> {
        let field = self.field(reference)?;
        self.database()?
            .source_credential(&self.instance_id, field)
            .map_err(|_| HostError::MissingSecret(field.into()))?
            .ok_or_else(|| HostError::MissingSecret(field.into()))
    }
    fn expires_at(&self, reference: &str) -> Result<Option<DateTime<Utc>>, HostError> {
        let field = self.field(reference)?;
        self.database()?
            .source_credential_expires_at(&self.instance_id, field)
            .map_err(|_| HostError::MissingSecret(field.into()))
    }
    fn update(
        &self,
        reference: &str,
        value: &str,
        expires_at: DateTime<Utc>,
    ) -> Result<(), HostError> {
        let field = self.field(reference)?;
        self.database()?
            .update_source_credential(&self.instance_id, field, value, expires_at)
            .map_err(|_| HostError::MissingSecret(field.into()))
    }
}
