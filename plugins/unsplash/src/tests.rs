use super::*;
use wallpaper_plugin_sdk::request_is_allowed;

fn request() -> SourceRequest {
    SourceRequest {
        context: Default::default(),
        config: BTreeMap::from([
            ("mode".into(), serde_json::json!("search")),
            ("identifier".into(), serde_json::json!("nature")),
            ("content_filter".into(), serde_json::json!("high")),
            ("access_key".into(), serde_json::json!("secret:unsplash")),
        ]),
        query: None,
        cursor: None,
        limit: 20,
    }
}

#[test]
fn zero_config_uses_picsum_and_skips_api_download_event() {
    let mut req = SourceRequest {
        context: wallpaper_plugin_sdk::SourceExecutionContext {
            requested_at: chrono::DateTime::UNIX_EPOCH,
            random_seed: 0,
        },
        config: BTreeMap::new(),
        query: None,
        cursor: None,
        limit: 2,
    };
    assert!(UnsplashPlugin.validate_config(&req.config).is_ok());
    let built = UnsplashPlugin.build_list_request(&req).unwrap();
    assert_eq!(built.url.host_str(), Some("picsum.photos"));
    assert_eq!(built.url.path(), "/v2/list");
    let list_pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
    assert_eq!(list_pairs["page"], "2");
    assert_eq!(list_pairs["limit"], "100");
    assert!(built.credential_injections.is_empty());
    assert!(request_is_allowed(
        &UnsplashPlugin.manifest(),
        &built,
        &req.config
    ));
    let body = br#"[
        {"id":"0","author":"Alejandro Escamilla","width":5000,"height":3333,"url":"https://unsplash.com/photos/yC-Yzbqy7PY","download_url":"https://picsum.photos/id/0/5000/3333"},
        {"id":"101","author":"Portrait Only","width":1500,"height":2400,"url":"https://unsplash.com/photos/portrait","download_url":"https://picsum.photos/id/101/1500/2400"},
        {"id":"123","author":"Mark Doda","width":4928,"height":3264,"url":"https://unsplash.com/photos/mark1","download_url":"https://picsum.photos/id/123/4928/3264"},
        {"id":"124","author":"Mark Doda","width":4928,"height":3264,"url":"https://unsplash.com/photos/mark2","download_url":"https://picsum.photos/id/124/4928/3264"},
        {"id":"125","author":"Anton Sulsky","width":3504,"height":2336,"url":"https://unsplash.com/photos/anton1","download_url":"https://picsum.photos/id/125/3504/2336"},
        {"id":"126","author":"Zugr","width":4272,"height":2511,"url":"https://unsplash.com/photos/zugr1","download_url":"https://picsum.photos/id/126/4272/2511"}
    ]"#;
    let page = UnsplashPlugin
        .parse_list_response(
            &req,
            HostHttpResponse {
                status: 200,
                content_type: Some("application/json".into()),
                body: body.to_vec(),
            },
        )
        .unwrap();
    assert_eq!(page.items.len(), 2);
    assert_eq!(page.items[0].id, "picsum:123");
    assert_eq!(page.items[1].id, "picsum:125");
    assert_eq!(page.next_cursor.as_deref(), Some("2:2"));
    assert_eq!(
        page.items[0].source_page_url.as_str(),
        "https://unsplash.com/photos/mark1"
    );
    assert_eq!(
        page.items[0].variants[0].url.as_str(),
        "https://picsum.photos/id/123/4928/3264"
    );
    assert!(
        UnsplashPlugin
            .build_download_event_request(&page.items[0], &req.config)
            .unwrap()
            .is_none()
    );

    req.context.random_seed = 7;
    let random_http = UnsplashPlugin.build_random_request(&req).unwrap();
    let pairs: BTreeMap<_, _> = random_http.url.query_pairs().into_owned().collect();
    assert_eq!(pairs["page"], "9");
}

#[test]
fn page_urls_select_the_api_resource_without_leaking_query_parameters() {
    for (input, path, query) in [
        (
            "https://unsplash.com/@ada/photos?client_id=not-a-credential",
            "/users/ada/photos",
            None,
        ),
        (
            "https://unsplash.com/collections/123/nature",
            "/collections/123/photos",
            None,
        ),
        (
            "https://unsplash.com/t/nature",
            "/topics/nature/photos",
            None,
        ),
        (
            "https://unsplash.com/s/photos/blue%20sky",
            "/search/photos",
            Some("blue sky"),
        ),
    ] {
        let mut req = request();
        req.config
            .insert("identifier".into(), serde_json::json!(input));
        req.cursor = Some("2".into());
        let built = UnsplashPlugin.build_list_request(&req).unwrap();
        assert_eq!(built.url.path(), path);
        let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
        assert_eq!(pairs.get("query").map(String::as_str), query);
        assert_eq!(pairs["page"], "2");
        assert!(!pairs.contains_key("client_id"));
    }
    for input in [
        "https://unsplash.com/photos/single-picture",
        "https://unsplash.com.evil.test/@ada",
        "https://unsplash.com:8443/@ada",
        "https://unsplash.com/@a%2Fb",
    ] {
        let mut req = request();
        req.config
            .insert("identifier".into(), serde_json::json!(input));
        assert!(UnsplashPlugin.build_list_request(&req).is_err(), "{input}");
    }
}

#[test]
fn random_operation_keeps_its_endpoint_filters_and_non_numeric_cursor() {
    let mut req = request();
    req.query = Some("mountains".into());
    req.cursor = Some("random:42".into());
    let built = UnsplashPlugin.build_random_request(&req).unwrap();
    assert_eq!(built.url.path(), "/photos/random");
    let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
    assert_eq!(pairs["query"], "mountains");
    assert_eq!(pairs["content_filter"], "high");
    assert!(!pairs.contains_key("page"));
    let parsed = UnsplashPlugin
        .parse_random_response(
            &req,
            HostHttpResponse {
                status: 200,
                content_type: None,
                body: include_bytes!("../tests/fixtures/search.json").to_vec(),
            },
        )
        .unwrap();
    assert!(parsed.next_cursor.unwrap().starts_with("random:"));

    req.query = Some("https://unsplash.com/collections/123/nature".into());
    let built = UnsplashPlugin.build_random_request(&req).unwrap();
    let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
    assert_eq!(pairs["collections"], "123");
    assert!(!pairs.contains_key("query"));
}

#[test]
fn parses_photo_and_preserves_download_tracking_url() {
    let body = include_bytes!("../tests/fixtures/search.json");
    let page = UnsplashPlugin
        .parse_list_response(
            &request(),
            HostHttpResponse {
                status: 200,
                content_type: Some("application/json".into()),
                body: body.to_vec(),
            },
        )
        .unwrap();
    assert_eq!(page.next_cursor.as_deref(), Some("2"));
    assert_eq!(page.items[0].author.as_ref().unwrap().name, "Ada");
    assert!(
        page.items[0]
            .metadata
            .contains_key("unsplash.download_location")
    );
}

#[test]
fn handles_empty_search_and_http_error() {
    let empty = UnsplashPlugin
        .parse_list_response(
            &request(),
            HostHttpResponse {
                status: 200,
                content_type: Some("application/json".into()),
                body: br#"{"total_pages":0,"results":[]}"#.to_vec(),
            },
        )
        .unwrap();
    assert!(empty.items.is_empty());
    assert!(matches!(
        UnsplashPlugin.parse_list_response(
            &request(),
            HostHttpResponse {
                status: 403,
                content_type: None,
                body: Vec::new(),
            }
        ),
        Err(PluginError::HttpStatus(403))
    ));
}

#[test]
fn keyless_search_is_rejected_instead_of_substituting_unrelated_photos() {
    let mut req = request();
    req.config.remove("access_key");
    assert!(
        UnsplashPlugin
            .build_list_request(&req)
            .unwrap_err()
            .to_string()
            .contains("requires an Access Key")
    );
    req.config
        .insert("mode".into(), serde_json::json!("latest"));
    req.query = Some("no-such-photo-keyword".into());
    assert!(
        UnsplashPlugin
            .build_search_request(&req)
            .unwrap_err()
            .to_string()
            .contains("does not provide keyword search")
    );
}

#[test]
fn catalogue_pagination_is_stable_when_execution_seed_changes() {
    let mut req = request();
    req.config.clear();
    req.limit = 2;
    let payload: Vec<_> = (0..5)
        .map(|i| {
            serde_json::json!({
                "id":format!("id{i}"),"author":format!("Author{i}"),"width":4000,"height":2400,
                "url":format!("https://unsplash.com/photos/test{i}"),
                "download_url":format!("https://picsum.photos/id/{i}/4000/2400")
            })
        })
        .collect();
    let body = serde_json::to_vec(&payload).unwrap();
    let mut ids = Vec::new();
    for seed in [11, 23, 47] {
        req.context.random_seed = seed;
        let page = UnsplashPlugin
            .parse_list_response(
                &req,
                HostHttpResponse {
                    status: 200,
                    content_type: None,
                    body: body.clone(),
                },
            )
            .unwrap();
        ids.extend(page.items.into_iter().map(|i| i.id));
        req.cursor = page.next_cursor;
    }
    assert_eq!(
        ids,
        vec![
            "picsum:id0",
            "picsum:id1",
            "picsum:id2",
            "picsum:id3",
            "picsum:id4"
        ]
    );
    assert!(req.cursor.is_none());
}
