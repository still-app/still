use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// Additive capability version. Existing sources/processors retain API 1.4.
pub const CONTENT_POLICY_API_VERSION: &str = "1.5.0";
/// Multiple source memberships for one deduplicated image.
pub const CONTENT_MEMBERSHIP_API_VERSION: &str = "1.11.0";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ContentPolicyScope {
    Gallery,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ContentPolicyDescription {
    pub scopes: Vec<ContentPolicyScope>,
    pub controls: Vec<ContentPolicyControl>,
}

/// Controls describe host-owned source instances, never filesystem/network
/// access or a product-specific plugin ID. Third-party policies use this ABI.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum ContentPolicyControl {
    SourceInstanceWeights {
        key: String,
        label: BTreeMap<String, String>,
        minimum: u16,
        maximum: u16,
        default: u16,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ContentCandidate {
    pub id: String,
    pub source_instance_id: Option<String>,
    /// Authoritative memberships when nonempty; legacy single-source input remains valid.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub source_instance_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ContentOrderRequest {
    pub scope: ContentPolicyScope,
    pub candidates: Vec<ContentCandidate>,
    pub limit: u32,
    pub config: BTreeMap<String, serde_json::Value>,
    #[serde(default)]
    pub state: serde_json::Value,
}

/// An ordered subset of supplied unique candidates, plus opaque bounded state.
/// The host appends it; previously emitted items retain their positions.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ContentOrder {
    pub ordered_ids: Vec<String>,
    pub state: serde_json::Value,
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn legacy_candidates_remain_decodable_and_plural_memberships_round_trip() {
        let old: ContentCandidate = serde_json::from_value(serde_json::json!({
            "id":"image", "source_instance_id":"local-a"
        }))
        .unwrap();
        assert!(old.source_instance_ids.is_empty());
        assert!(
            serde_json::to_value(&old)
                .unwrap()
                .get("source_instance_ids")
                .is_none()
        );
        let candidate = ContentCandidate {
            source_instance_ids: vec!["local-a".into(), "local-b".into()],
            ..old
        };
        assert_eq!(
            candidate,
            serde_json::from_value(serde_json::to_value(&candidate).unwrap()).unwrap()
        );
        assert!(crate::supports_plugin_api(CONTENT_MEMBERSHIP_API_VERSION));
        assert!(crate::supports_native_ui_api(
            CONTENT_MEMBERSHIP_API_VERSION
        ));
    }
}
