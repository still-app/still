use super::*;

#[test]
fn network_policy_requires_https_and_declared_host() {
    let manifest = PluginManifest {
        id: "test".into(),
        name: "Test".into(),
        version: "1.0.0".into(),
        api_version: PLUGIN_API_VERSION.into(),
        minimum_client_version: "0.1.0".into(),
        author: "Test".into(),
        description: String::new(),
        allowed_hosts: vec!["example.com".into()],
        repository_url: None,
        documentation_url: None,
        license: "MPL-2.0".into(),
        update_manifest_url: None,
        network: NetworkPolicy::default(),
        name_i18n: BTreeMap::new(),
        description_i18n: BTreeMap::new(),
        builtin: false,
    };
    let request = HostHttpRequest {
        method: HttpMethod::Get,
        url: Url::parse("https://example.com/feed").unwrap(),
        headers: BTreeMap::new(),
        form_fields: BTreeMap::new(),
        max_response_bytes: 1024,
        network_scope: NetworkScope::DeclaredHost,
        credential_injections: Vec::new(),
    };
    assert!(host_is_allowed(&manifest, &request));

    let mut insecure = request.clone();
    insecure.url = Url::parse("http://example.com/feed").unwrap();
    assert!(!host_is_allowed(&manifest, &insecure));
}

#[test]
fn configured_url_scope_allows_only_the_configured_origin() {
    let manifest = PluginManifest::new("test", "Test", "1.0.0", "Test", "", Vec::<String>::new());
    let config = BTreeMap::from([(
        "feed_url".into(),
        serde_json::json!("https://feeds.example.com/pictures.xml"),
    )]);
    let request = HostHttpRequest {
        method: HttpMethod::Get,
        url: Url::parse("https://feeds.example.com/next.xml").unwrap(),
        headers: BTreeMap::new(),
        form_fields: BTreeMap::new(),
        max_response_bytes: 1024,
        network_scope: NetworkScope::ConfiguredUrl {
            config_key: "feed_url".into(),
        },
        credential_injections: Vec::new(),
    };

    assert!(request_is_allowed(&manifest, &request, &config));
    let mut escaped = request;
    escaped.url = Url::parse("https://tracker.example.net/pixel").unwrap();
    assert!(!request_is_allowed(&manifest, &escaped, &config));
}

#[test]
fn subdomain_scope_does_not_allow_lookalike_domains() {
    let manifest = PluginManifest::new("test", "Test", "1.0.0", "Test", "", ["artstation.com"]);
    let mut request = HostHttpRequest {
        method: HttpMethod::Get,
        url: Url::parse("https://artist.artstation.com/rss").unwrap(),
        headers: BTreeMap::new(),
        form_fields: BTreeMap::new(),
        max_response_bytes: 1024,
        network_scope: NetworkScope::SubdomainOf {
            parent: "artstation.com".into(),
        },
        credential_injections: Vec::new(),
    };
    assert!(request_is_allowed(&manifest, &request, &BTreeMap::new()));
    request.url = Url::parse("https://artstation.com.attacker.example/rss").unwrap();
    assert!(!request_is_allowed(&manifest, &request, &BTreeMap::new()));
}

#[test]
fn subdomain_scope_rejects_undeclared_parent_host() {
    let manifest = PluginManifest::new("test", "Test", "1.0.0", "Test", "", Vec::<String>::new());
    let request = HostHttpRequest {
        method: HttpMethod::Get,
        url: Url::parse("https://attacker.example/secret").unwrap(),
        headers: BTreeMap::new(),
        form_fields: BTreeMap::new(),
        max_response_bytes: 1024,
        network_scope: NetworkScope::SubdomainOf {
            parent: "attacker.example".into(),
        },
        credential_injections: Vec::new(),
    };
    assert!(!request_is_allowed(&manifest, &request, &BTreeMap::new()));
}

#[test]
fn strip_html_to_plain_text_decodes_entities_and_collapses_whitespace() {
    let input = "<p>Hello&nbsp;<strong>World</strong> &amp; &#39;Still&#x21;&#39;</p>";
    assert_eq!(strip_html_to_plain_text(input), "Hello World & 'Still!'");
}

#[test]
fn successful_null_response_is_distinct_from_a_missing_result() {
    let response: PluginWireResponse = serde_json::from_str(r#"{"ok":true,"value":null}"#).unwrap();
    assert_eq!(response.value, Some(serde_json::Value::Null));
    let response: PluginWireResponse = serde_json::from_str(r#"{"ok":true}"#).unwrap();
    assert_eq!(response.value, None);
}

#[test]
fn version_1_manifest_deserializes_with_safe_defaults() {
    let old = serde_json::json!({
        "id": "org.wallpaper.source.old",
        "name": "Old",
        "version": "1.0.0",
        "api_version": "1.0.0",
        "minimum_client_version": "0.1.0",
        "author": "Community",
        "description": "Old manifest",
        "allowed_hosts": ["example.com"]
    });
    let manifest: PluginManifest = serde_json::from_value(old).unwrap();
    assert_eq!(manifest.license, "MPL-2.0");
    assert_eq!(manifest.network, NetworkPolicy::default());
    assert!(manifest.update_manifest_url.is_none());
    assert!(manifest.name_i18n.is_empty());
    assert!(manifest.description_i18n.is_empty());
    assert!(!manifest.builtin);
}
