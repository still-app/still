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
fn direct_official_api_config_requires_access_key_and_targets_unsplash() {
    let manifest = UnsplashPlugin.manifest();
    assert!(
        !manifest
            .allowed_hosts
            .iter()
            .any(|host| host == "still.numolen.com")
    );
    assert!(
        manifest
            .allowed_hosts
            .iter()
            .any(|host| host == "api.unsplash.com")
    );

    let schema = UnsplashPlugin.config_schema();
    let access_key_field = schema
        .fields
        .iter()
        .find(|field| field.key == "access_key")
        .expect("access_key field expected");
    assert!(access_key_field.required);
    assert!(access_key_field.sensitive);

    let guide = UnsplashPlugin
        .setup_guide()
        .expect("Unsplash setup guide expected");
    assert_eq!(guide.credential_groups, vec![vec!["access_key".to_owned()]]);

    let req = SourceRequest {
        context: Default::default(),
        config: BTreeMap::new(),
        query: None,
        cursor: None,
        limit: 20,
    };
    assert!(UnsplashPlugin.validate_config(&req.config).is_ok());
    let built = UnsplashPlugin.build_list_request(&req).unwrap();
    assert_eq!(built.url.host_str(), Some("api.unsplash.com"));
    assert_eq!(built.url.path(), "/topics/wallpapers/photos");
    assert_eq!(
        built.headers.get("Accept-Version").map(String::as_str),
        Some("v1")
    );
    let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
    assert_eq!(pairs["page"], "1");
    assert_eq!(pairs["per_page"], "20");
    assert_eq!(pairs["order_by"], "popular");
    assert_eq!(pairs["orientation"], "landscape");
    assert_eq!(built.credential_injections.len(), 1);
    assert_eq!(built.credential_injections[0].config_key, "access_key");
    assert!(built.credential_injections[0].required);
    assert!(request_is_allowed(&manifest, &built, &req.config));

    let body = include_bytes!("../tests/fixtures/search.json");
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
    assert!(!page.items.is_empty());
    let author_url = page.items[0].author.as_ref().unwrap().url.as_ref().unwrap();
    assert!(author_url.as_str().contains("utm_source=Still"));
    assert!(
        page.items[0]
            .source_page_url
            .as_str()
            .contains("utm_source=Still")
    );

    let dl = UnsplashPlugin
        .build_download_event_request(&page.items[0], &req.config)
        .unwrap()
        .expect("direct download tracking request expected");
    assert_eq!(dl.url.host_str(), Some("api.unsplash.com"));
    assert_eq!(
        dl.headers.get("Accept-Version").map(String::as_str),
        Some("v1")
    );
    assert_eq!(dl.credential_injections.len(), 1);
    assert!(dl.credential_injections[0].required);
    assert!(request_is_allowed(&manifest, &dl, &req.config));
}

#[test]
fn search_routes_directly_to_api_unsplash_with_required_access_key() {
    let mut req = SourceRequest {
        context: Default::default(),
        config: BTreeMap::from([
            ("mode".into(), serde_json::json!("search")),
            ("identifier".into(), serde_json::json!("alpine mountains")),
        ]),
        query: None,
        cursor: None,
        limit: 12,
    };
    let built = UnsplashPlugin.build_list_request(&req).unwrap();
    assert_eq!(built.url.host_str(), Some("api.unsplash.com"));
    assert_eq!(built.url.path(), "/search/photos");
    let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
    assert_eq!(pairs["query"], "alpine mountains");
    assert_eq!(pairs["orientation"], "landscape");
    assert_eq!(built.credential_injections.len(), 1);
    assert!(built.credential_injections[0].required);

    req.query = Some("forest".into());
    let search_req = UnsplashPlugin.build_search_request(&req).unwrap();
    let search_pairs: BTreeMap<_, _> = search_req.url.query_pairs().into_owned().collect();
    assert_eq!(search_pairs["query"], "forest");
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
        assert_eq!(built.url.host_str(), Some("api.unsplash.com"));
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
    let direct_dl = UnsplashPlugin
        .build_download_event_request(&page.items[0], &request().config)
        .unwrap()
        .expect("direct download tracking expected when access_key set");
    assert_eq!(direct_dl.url.host_str(), Some("api.unsplash.com"));
    assert_eq!(direct_dl.credential_injections.len(), 1);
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
fn user_facing_metadata_does_not_expose_internal_endpoints() {
    let manifest = UnsplashPlugin.manifest();
    let guide = UnsplashPlugin
        .setup_guide()
        .expect("Unsplash setup guide expected");
    let schema = UnsplashPlugin.config_schema();

    let mut texts = vec![manifest.description];
    texts.extend(guide.title.into_values());
    for step in guide.steps {
        texts.extend(step.into_values());
    }
    for link in &guide.links {
        texts.extend(link.label.clone().into_values());
        texts.push(link.url.to_string());
    }
    for field in schema.fields {
        texts.push(field.label);
        if let Some(desc) = field.description {
            texts.push(desc);
        }
    }

    for text in texts {
        let lower = text.to_lowercase();
        assert!(!lower.contains("relay"), "unexpected relay copy: {text}");
        assert!(
            !lower.contains("/v1/public/unsplash"),
            "unexpected internal endpoint in UI copy: {text}"
        );
    }

    assert!(
        guide
            .links
            .iter()
            .any(|link| link.url.as_str() == "https://unsplash.com/oauth/applications")
    );
    assert!(guide.links.iter().any(|link| {
        link.url.as_str() == "https://still.numolen.com/docs/guides/source-credentials/#unsplash"
    }));
}

#[test]
fn emits_2560_and_1920_variants_for_high_res_unsplash_photos() {
    let body = serde_json::json!([{
        "id": "hi-res-1",
        "description": "High res landscape",
        "width": 6000,
        "height": 4000,
        "urls": {
            "raw": "https://images.unsplash.com/photo-12345?ixid=abc",
            "full": "https://images.unsplash.com/photo-12345?ixid=abc&q=85",
            "regular": "https://images.unsplash.com/photo-12345?ixid=abc&q=80&w=1080"
        },
        "links": {
            "html": "https://unsplash.com/photos/hi-res-1",
            "download_location": "https://api.unsplash.com/photos/hi-res-1/download"
        },
        "user": {
            "name": "Ada",
            "links": { "html": "https://unsplash.com/@ada" }
        }
    }]);
    let page = UnsplashPlugin
        .parse_list_response(
            &request(),
            HostHttpResponse {
                status: 200,
                content_type: Some("application/json".into()),
                body: serde_json::to_vec(&body).unwrap(),
            },
        )
        .unwrap();
    let variants = &page.items[0].variants;
    assert_eq!(variants.len(), 5);
    assert_eq!(variants[2].width, Some(2560));
    assert_eq!(variants[2].height, Some(1707));
    assert!(variants[2].url.as_str().contains("w=2560"));
    assert!(variants[2].url.as_str().contains("fit=max"));
    assert_eq!(variants[3].width, Some(1920));
    assert_eq!(variants[3].height, Some(1280));
    assert!(variants[3].url.as_str().contains("w=1920"));
    assert_eq!(variants[4].width, Some(1080));
    assert_eq!(variants[4].height, Some(720));
}

#[test]
fn filters_fits_metadata_dump_and_avoids_duplicate_title_description() {
    let body = serde_json::json!([
        {
            "id": "fits-1",
            "description": "SIMPLE = T / file does conform to FITS standard BITPIX = -32 / number of bits NAXIS = 3 NAXIS1 = 6166 TELESCOP = 'ZWO AM3' INSTRUME = 'ZWO ASI2600MC'",
            "alt_description": "The Lagoon Nebula glowing in deep space",
            "width": 4000,
            "height": 3000,
            "urls": {
                "raw": "https://images.unsplash.com/photo-fits",
                "full": "https://images.unsplash.com/photo-fits?q=85",
                "regular": "https://images.unsplash.com/photo-fits?w=1080"
            },
            "links": {
                "html": "https://unsplash.com/photos/fits-1",
                "download_location": "https://api.unsplash.com/photos/fits-1/download"
            },
            "user": {
                "name": "Wallace",
                "links": { "html": "https://unsplash.com/@wallace" }
            }
        },
        {
            "id": "short-1",
            "description": "Misty fjord at dawn",
            "alt_description": "Misty fjord at dawn",
            "width": 3000,
            "height": 2000,
            "urls": {
                "raw": "https://images.unsplash.com/photo-short",
                "full": "https://images.unsplash.com/photo-short?q=85",
                "regular": "https://images.unsplash.com/photo-short?w=1080"
            },
            "links": {
                "html": "https://unsplash.com/photos/short-1",
                "download_location": "https://api.unsplash.com/photos/short-1/download"
            },
            "user": {
                "name": "Ada",
                "links": { "html": "https://unsplash.com/@ada" }
            }
        }
    ]);
    let page = UnsplashPlugin
        .parse_list_response(
            &request(),
            HostHttpResponse {
                status: 200,
                content_type: Some("application/json".into()),
                body: serde_json::to_vec(&body).unwrap(),
            },
        )
        .unwrap();
    assert_eq!(
        page.items[0].title.as_deref(),
        Some("The Lagoon Nebula glowing in deep space")
    );
    assert_eq!(page.items[0].description, None);
    assert_eq!(page.items[1].title.as_deref(), Some("Misty fjord at dawn"));
    assert_eq!(page.items[1].description, None);
}

#[test]
fn respects_explicit_order_by_and_migrates_v1_config_to_popular() {
    let mut req = SourceRequest {
        context: Default::default(),
        config: BTreeMap::from([
            ("mode".into(), serde_json::json!("topic")),
            ("identifier".into(), serde_json::json!("wallpapers")),
            ("order_by".into(), serde_json::json!("latest")),
        ]),
        query: None,
        cursor: None,
        limit: 10,
    };
    let built = UnsplashPlugin.build_list_request(&req).unwrap();
    let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
    assert_eq!(pairs["order_by"], "latest");

    // Search/collection/user endpoints do not accept Unsplash order_by=popular.
    req.config
        .insert("mode".into(), serde_json::json!("collection"));
    req.config
        .insert("identifier".into(), serde_json::json!("123"));
    let col_req = UnsplashPlugin.build_list_request(&req).unwrap();
    let col_pairs: BTreeMap<_, _> = col_req.url.query_pairs().into_owned().collect();
    assert!(!col_pairs.contains_key("order_by"));

    let migrated = UnsplashPlugin
        .migrate_config(
            1,
            BTreeMap::from([
                ("mode".into(), serde_json::json!("topic")),
                ("identifier".into(), serde_json::json!("wallpapers")),
            ]),
        )
        .unwrap();
    assert_eq!(migrated["order_by"], serde_json::json!("popular"));

    let latest_req = SourceRequest {
        context: Default::default(),
        config: BTreeMap::from([("mode".into(), serde_json::json!("latest"))]),
        query: None,
        cursor: None,
        limit: 10,
    };
    let latest_built = UnsplashPlugin.build_list_request(&latest_req).unwrap();
    let latest_pairs: BTreeMap<_, _> = latest_built.url.query_pairs().into_owned().collect();
    assert_eq!(latest_pairs["order_by"], "latest");
}

#[test]
fn excludes_sponsored_and_plus_photos_in_random_mode_without_bucket_param() {
    let mut fixture: serde_json::Value =
        serde_json::from_slice(include_bytes!("../tests/fixtures/search.json")).unwrap();
    let mut sponsored = fixture["results"][0].clone();
    sponsored["id"] = serde_json::json!("sponsored-ad");
    sponsored["sponsorship"] = serde_json::json!({"tagline": "Promoted product"});
    fixture["results"].as_array_mut().unwrap().push(sponsored);

    let mut plus = fixture["results"][0].clone();
    plus["id"] = serde_json::json!("plus-watermarked");
    plus["urls"]["full"] = serde_json::json!("https://plus.unsplash.com/premium_photo-123");
    fixture["results"].as_array_mut().unwrap().push(plus);

    let req = SourceRequest {
        context: Default::default(),
        config: BTreeMap::from([("mode".into(), serde_json::json!("random"))]),
        query: None,
        cursor: None,
        limit: 12,
    };
    let built = UnsplashPlugin.build_list_request(&req).unwrap();
    assert_eq!(built.url.host_str(), Some("api.unsplash.com"));
    assert_eq!(built.url.path(), "/photos/random");
    let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
    assert!(!pairs.contains_key("bucket"));

    let page = UnsplashPlugin
        .parse_list_response(
            &req,
            HostHttpResponse {
                status: 200,
                content_type: Some("application/json".into()),
                body: serde_json::to_vec(&fixture).unwrap(),
            },
        )
        .unwrap();
    assert!(!page.items.iter().any(|item| item.id == "sponsored-ad"));
    assert!(!page.items.iter().any(|item| item.id == "plus-watermarked"));
    assert!(
        page.next_cursor
            .as_deref()
            .is_some_and(|cursor| cursor.starts_with("random:"))
    );
}
