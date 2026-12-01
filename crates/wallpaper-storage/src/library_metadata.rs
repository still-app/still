//! User text overlays live beside assets in the same database. Source assets
//! stay untouched, so a source refresh and clearing an edit preserve provenance.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use uuid::Uuid;
use wallpaper_core::{Asset, Attribution};

use super::{Database, StorageError};

const PREFIX: &str = "library.metadata.";

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum LibraryMetadataField {
    Title,
    Description,
    Author,
    License,
    SourceUri,
    AttributionText,
}

impl LibraryMetadataField {
    fn validate(self, text: &str) -> Result<(), StorageError> {
        let limit = match self {
            Self::Description => 65_536,
            Self::AttributionText => 16_384,
            _ => 4_096,
        };
        if text.len() > limit || text.contains('\0') {
            return Err(StorageError::InvalidInput(
                "Metadata text exceeds its limit or contains NUL".into(),
            ));
        }
        if self == Self::SourceUri && !text.is_empty() {
            let uri = url::Url::parse(text)
                .map_err(|_| StorageError::InvalidInput("Enter an absolute source URL".into()))?;
            if !matches!(uri.scheme(), "https" | "http" | "file") {
                return Err(StorageError::InvalidInput(
                    "Source URL must use https, http or file".into(),
                ));
            }
        }
        Ok(())
    }
}

pub type LibraryMetadataPatch = BTreeMap<LibraryMetadataField, Option<String>>;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LibraryMetadataValues {
    pub title: Option<String>,
    pub description: Option<String>,
    pub author: Option<String>,
    pub license: Option<String>,
    pub source_uri: Option<String>,
    pub attribution_text: Option<String>,
}

impl From<&Asset> for LibraryMetadataValues {
    fn from(asset: &Asset) -> Self {
        let attribution = asset.attribution.as_ref();
        Self {
            title: asset.title.clone(),
            description: asset.description.clone(),
            author: attribution.and_then(|value| value.author.clone()),
            license: attribution.and_then(|value| value.license.clone()),
            source_uri: asset.source_page_url.clone(),
            attribution_text: attribution.and_then(|value| value.text.clone()),
        }
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LibraryMetadataDocument {
    pub asset_id: Uuid,
    pub revision: String,
    pub original: LibraryMetadataValues,
    pub overrides: BTreeMap<LibraryMetadataField, String>,
    pub asset: Asset,
}

#[derive(Debug, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Record {
    schema_version: u32,
    revision: String,
    overrides: BTreeMap<LibraryMetadataField, String>,
}

impl Record {
    fn initial() -> Self {
        Self {
            schema_version: 1,
            revision: "initial".into(),
            overrides: BTreeMap::new(),
        }
    }

    fn parse(json: &str) -> Result<Self, StorageError> {
        let value: Self = serde_json::from_str(json)?;
        if value.schema_version != 1 || value.revision.is_empty() {
            return Err(StorageError::InvalidInput(
                "Unsupported library metadata record".into(),
            ));
        }
        for (field, text) in &value.overrides {
            field.validate(text)?;
        }
        Ok(value)
    }

    fn document(self, mut asset: Asset) -> LibraryMetadataDocument {
        let original = LibraryMetadataValues::from(&asset);
        for (field, text) in &self.overrides {
            match field {
                LibraryMetadataField::Title => asset.title = Some(text.clone()),
                LibraryMetadataField::Description => asset.description = Some(text.clone()),
                LibraryMetadataField::SourceUri => asset.source_page_url = Some(text.clone()),
                field => {
                    let attribution = asset.attribution.get_or_insert(Attribution {
                        author: None,
                        author_url: None,
                        license: None,
                        license_url: None,
                        text: None,
                    });
                    match field {
                        LibraryMetadataField::Author => attribution.author = Some(text.clone()),
                        LibraryMetadataField::License => attribution.license = Some(text.clone()),
                        LibraryMetadataField::AttributionText => {
                            attribution.text = Some(text.clone())
                        }
                        _ => unreachable!(),
                    }
                }
            }
        }
        LibraryMetadataDocument {
            asset_id: asset.id,
            revision: self.revision,
            original,
            overrides: self.overrides,
            asset,
        }
    }
}

impl Database {
    pub fn library_metadata(&self, id: Uuid) -> Result<LibraryMetadataDocument, StorageError> {
        let asset = self
            .asset(id)?
            .filter(|asset| asset.deleted_at.is_none() && asset.local_path.is_some())
            .ok_or_else(|| StorageError::InvalidInput("Library asset was not found".into()))?;
        let record = self
            .setting(&format!("{PREFIX}{id}"))?
            .map(|json| Record::parse(&json))
            .transpose()?
            .unwrap_or_else(Record::initial);
        Ok(record.document(asset))
    }

    /// Load only edited rows, including cleared records whose revisions must
    /// remain valid. This is an overlay cache, not a second asset catalog.
    pub fn library_metadata_documents(&self) -> Result<Vec<LibraryMetadataDocument>, StorageError> {
        let mut query = self.connection.prepare(
            "SELECT s.value,a.json FROM settings s JOIN assets a
             ON s.key = ?1 || a.id WHERE a.deleted_at IS NULL
             AND a.local_path IS NOT NULL ORDER BY a.id",
        )?;
        let rows = query.query_map([PREFIX], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?;
        rows.map(|row| {
            let (record, asset) = row?;
            Ok(Record::parse(&record)?.document(serde_json::from_str(&asset)?))
        })
        .collect()
    }

    pub fn save_library_metadata(
        &self,
        id: Uuid,
        expected_revision: &str,
        patch: &LibraryMetadataPatch,
    ) -> Result<LibraryMetadataDocument, StorageError> {
        for (field, text) in patch {
            if let Some(text) = text {
                field.validate(text)?;
            }
        }
        self.with_transaction(|database| {
            let current = database.library_metadata(id)?;
            if current.revision != expected_revision {
                return Err(StorageError::InvalidInput("metadata_conflict: Reload this image before saving; its metadata was edited elsewhere".into()));
            }
            let mut overrides = current.overrides;
            for (field, text) in patch {
                if let Some(text) = text { overrides.insert(*field, text.clone()); }
                else { overrides.remove(field); }
            }
            let record = Record { schema_version: 1, revision: Uuid::new_v4().to_string(), overrides };
            database.set_setting(&format!("{PREFIX}{id}"), &serde_json::to_string(&record)?)?;
            database.library_metadata(id)
        })
    }

    pub fn clear_library_metadata(
        &self,
        id: Uuid,
        expected_revision: &str,
    ) -> Result<LibraryMetadataDocument, StorageError> {
        let fields = [
            LibraryMetadataField::Title,
            LibraryMetadataField::Description,
            LibraryMetadataField::Author,
            LibraryMetadataField::License,
            LibraryMetadataField::SourceUri,
            LibraryMetadataField::AttributionText,
        ];
        self.save_library_metadata(
            id,
            expected_revision,
            &fields.into_iter().map(|field| (field, None)).collect(),
        )
    }
}

#[cfg(test)]
#[path = "library_metadata_tests.rs"]
mod tests;
