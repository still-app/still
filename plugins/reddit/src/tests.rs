use super::*;
use parser::Post;
use wallpaper_plugin_sdk::request_is_allowed;

#[test]
fn zero_config_uses_arctic_shift_with_default_subreddit_and_allowed_host() {
    let req = SourceRequest {
        context: Default::default(),
        config: BTreeMap::new(),
        query: None,
        cursor: None,
        limit: 10,
    };
    assert!(RedditPlugin.validate_config(&req.config).is_ok());
    let built = RedditPlugin.build_list_request(&req).unwrap();
    assert_eq!(built.url.host_str(), Some("arctic-shift.photon-reddit.com"));
    assert_eq!(built.url.path(), "/api/posts/search");
    assert!(built.credential_injections.is_empty());
    assert!(request_is_allowed(
        &RedditPlugin.manifest(),
        &built,
        &req.config
    ));
    let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
    assert_eq!(pairs["subreddit"], DEFAULT_SUBREDDIT);
    assert_eq!(pairs["sort"], "desc");
}

#[test]
fn parses_arctic_shift_gallery_imgur_upgrade_and_before_cursor() {
    let body = serde_json::to_vec(&serde_json::json!({
        "data": [
            {
                "id": "gal1",
                "title": "Gallery Wallpaper",
                "author": "alice",
                "permalink": "/r/wallpaper/comments/gal1/gallery_wallpaper/",
                "url": "https://www.reddit.com/gallery/gal1",
                "over_18": false,
                "created_utc": 1795529908,
                "gallery_data": { "items": [{ "media_id": "img1" }] },
                "media_metadata": {
                    "img1": {
                        "status": "valid",
                        "e": "Image",
                        "s": { "u": "https://i.redd.it/img1.png", "x": 3840, "y": 2160 }
                    }
                }
            },
            {
                "id": "imp1",
                "title": "Imgur Page",
                "author": "bob",
                "permalink": "/r/wallpaper/comments/imp1/imgur_page/",
                "url": "https://imgur.com/AbCd123",
                "over_18": false,
                "created_utc": 1795520000
            },
            {
                "id": "rem1",
                "title": "Removed",
                "author": "eve",
                "permalink": "/r/wallpaper/comments/rem1/removed/",
                "url": "https://i.redd.it/removed.jpg",
                "over_18": false,
                "removed_by_category": "moderator",
                "created_utc": 1795510000
            }
        ]
    }))
    .unwrap();
    let req = SourceRequest {
        context: Default::default(),
        config: BTreeMap::new(),
        query: None,
        cursor: None,
        limit: 10,
    };
    let page = RedditPlugin
        .parse_list_response(
            &req,
            HostHttpResponse {
                status: 200,
                content_type: Some("application/json".into()),
                body,
            },
        )
        .unwrap();
    assert_eq!(page.items.len(), 2);
    assert_eq!(page.items[0].id, "t3_gal1");
    assert_eq!(
        page.items[0].variants[0].url.as_str(),
        "https://i.redd.it/img1.png"
    );
    assert_eq!(page.items[0].variants[0].width, Some(3840));
    assert_eq!(
        page.items[1].variants[0].url.as_str(),
        "https://i.imgur.com/AbCd123.jpg"
    );
    assert!(page.next_cursor.is_none());

    let mut next_req = req;
    next_req.cursor = Some("before:1795510000".into());
    let next_http = RedditPlugin.build_list_request(&next_req).unwrap();
    let pairs: BTreeMap<_, _> = next_http.url.query_pairs().into_owned().collect();
    assert_eq!(pairs["before"], "1795510000");
}

#[test]
fn imgur_original_is_used_before_a_lower_quality_reddit_preview() {
    let post: Post = serde_json::from_value(serde_json::json!({
        "name": "t3_imgur", "title": "Original", "author": "ada",
        "permalink": "/r/EarthPorn/comments/imgur/original/",
        "url_overridden_by_dest": "https://i.imgur.com/ABC123.jpg",
        "preview": {"images": [{"source": {"url": "https://preview.redd.it/preview.jpg?width=640&amp;auto=webp", "width": 640, "height": 360}}]}
    }))
    .unwrap();
    let item = post.into_item(false).unwrap();
    assert_eq!(
        item.variants[0].url.as_str(),
        "https://i.imgur.com/ABC123.jpg"
    );
    assert_eq!(
        item.variants[0].width, None,
        "preview dimensions do not describe the original image"
    );
    assert!(
        RedditPlugin
            .manifest()
            .allowed_hosts
            .iter()
            .any(|host| host == "i.imgur.com")
    );
}

#[test]
fn user_listing_sends_sort_and_time_range() {
    let req = SourceRequest {
        context: Default::default(),
        config: BTreeMap::from([
            ("source_type".into(), serde_json::json!("user")),
            ("name".into(), serde_json::json!("ada")),
            ("sort".into(), serde_json::json!("top")),
            ("period".into(), serde_json::json!("year")),
            ("oauth_token".into(), serde_json::json!("secret:reddit")),
        ]),
        query: None,
        cursor: Some("t3_next".into()),
        limit: 20,
    };
    let built = RedditPlugin.build_list_request(&req).unwrap();
    assert_eq!(built.url.host_str(), Some("oauth.reddit.com"));
    assert_eq!(built.url.path(), "/user/ada/submitted");
    let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
    assert_eq!(pairs["sort"], "top");
    assert_eq!(pairs["t"], "year");
    assert_eq!(pairs["after"], "t3_next");
}

#[test]
fn filters_nsfw_and_non_image_posts_and_keeps_cursor() {
    let body = include_bytes!("../tests/fixtures/list.json");
    let request = SourceRequest {
        context: Default::default(),
        config: BTreeMap::from([
            ("allow_nsfw".into(), serde_json::json!(false)),
            ("oauth_token".into(), serde_json::json!("secret:reddit")),
        ]),
        query: None,
        cursor: None,
        limit: 20,
    };
    let page = RedditPlugin
        .parse_list_response(
            &request,
            HostHttpResponse {
                status: 200,
                content_type: Some("application/json".into()),
                body: body.to_vec(),
            },
        )
        .unwrap();
    assert_eq!(page.items.len(), 1);
    assert_eq!(page.next_cursor.as_deref(), Some("t3_next"));
}

#[test]
fn handles_empty_listing_and_http_error() {
    let request = SourceRequest {
        context: Default::default(),
        config: BTreeMap::from([("oauth_token".into(), serde_json::json!("secret:reddit"))]),
        query: None,
        cursor: None,
        limit: 20,
    };
    let empty = RedditPlugin
        .parse_list_response(
            &request,
            HostHttpResponse {
                status: 200,
                content_type: Some("application/json".into()),
                body: br#"{"data":{"after":null,"children":[]}}"#.to_vec(),
            },
        )
        .unwrap();
    assert!(empty.items.is_empty());
    assert!(matches!(
        RedditPlugin.parse_list_response(
            &request,
            HostHttpResponse {
                status: 401,
                content_type: None,
                body: Vec::new(),
            }
        ),
        Err(PluginError::HttpStatus(401))
    ));
}

#[test]
fn archive_preserves_all_posts_across_small_pages_and_does_not_reorder_by_score() {
    let mut req = SourceRequest {
        context: wallpaper_plugin_sdk::SourceExecutionContext {
            requested_at: chrono::DateTime::from_timestamp(2000, 0).unwrap(),
            random_seed: 99,
        },
        config: BTreeMap::new(),
        query: None,
        cursor: None,
        limit: 2,
    };
    let posts: Vec<_> = (0..100)
        .map(|i| {
            serde_json::json!({
                "id":format!("p{i}"),"title":format!("Photo {i}"),"author":"Author",
                "permalink":format!("/r/EarthPorn/comments/p{i}/photo/"),
                "url":format!("https://i.redd.it/p{i}.jpg"),"created_utc":1000-i,"score":i,
            })
        })
        .collect();
    let body = serde_json::to_vec(&serde_json::json!({"data":posts})).unwrap();
    let mut ids = Vec::new();
    for _ in 0..50 {
        let built = RedditPlugin.build_list_request(&req).unwrap();
        let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
        assert_eq!(pairs["before"], "2000");
        let page = RedditPlugin
            .parse_list_response(
                &req,
                HostHttpResponse {
                    status: 200,
                    content_type: None,
                    body: body.clone(),
                },
            )
            .unwrap();
        assert_eq!(page.items[0].metadata["reddit.provider"], "arctic_shift");
        ids.extend(page.items.into_iter().map(|i| i.id));
        req.cursor = page.next_cursor;
        req.context.random_seed += 1;
    }
    assert_eq!(
        ids,
        (0..100).map(|i| format!("t3_p{i}")).collect::<Vec<_>>()
    );
    assert_eq!(req.cursor.as_deref(), Some("archive:901:0"));
}

#[test]
fn archive_sort_limits_and_service_outage_are_explicit() {
    let mut req = SourceRequest {
        context: Default::default(),
        config: BTreeMap::new(),
        query: None,
        cursor: None,
        limit: 2,
    };
    req.config.insert("sort".into(), serde_json::json!("top"));
    assert!(
        RedditPlugin
            .build_list_request(&req)
            .unwrap_err()
            .to_string()
            .contains("chronological new")
    );
    req.config
        .insert("oauth_token".into(), serde_json::json!("secret:reddit"));
    assert_eq!(
        RedditPlugin
            .build_list_request(&req)
            .unwrap()
            .url
            .host_str(),
        Some("oauth.reddit.com")
    );
    req.config.clear();
    for status in [503, 530] {
        let error = RedditPlugin
            .parse_list_response(
                &req,
                HostHttpResponse {
                    status,
                    content_type: None,
                    body: Vec::new(),
                },
            )
            .unwrap_err()
            .to_string();
        assert!(error.contains("Arctic Shift third-party archive is temporarily unavailable"));
        assert!(!error.contains("access token is required"));
    }
    req.config
        .insert("name".into(), serde_json::json!("EarthPorn+wallpapers"));
    assert!(
        RedditPlugin
            .build_list_request(&req)
            .unwrap_err()
            .to_string()
            .contains("one subreddit")
    );
}

#[test]
fn official_application_configuration_is_valid_before_token_exchange_without_archive_fallback() {
    let req = SourceRequest {
        context: Default::default(),
        query: None,
        cursor: None,
        limit: 2,
        config: BTreeMap::from([
            ("client_id".into(), serde_json::json!("approved-app")),
            ("client_secret".into(), serde_json::json!("secret:app")),
            ("sort".into(), serde_json::json!("top")),
        ]),
    };
    assert!(RedditPlugin.validate_config(&req.config).is_ok());
    assert!(
        RedditPlugin
            .build_authorization_refresh_request(&req.config)
            .unwrap()
            .is_some()
    );
    assert!(
        RedditPlugin
            .build_list_request(&req)
            .unwrap_err()
            .to_string()
            .contains("archive was not substituted")
    );
}

#[test]
fn filters_out_promoted_stickied_and_video_posts() {
    let body = serde_json::json!({
        "data": {
            "after": null,
            "children": [
                {"data": {
                    "id": "ad1", "title": "Sponsored ad", "author": "Brand",
                    "permalink": "/r/EarthPorn/comments/ad1/ad/",
                    "url": "https://i.redd.it/ad1.jpg", "promoted": true
                }},
                {"data": {
                    "id": "ad2", "title": "Promoted v2", "author": "Brand2",
                    "permalink": "/r/EarthPorn/comments/ad2/ad2/",
                    "url": "https://i.redd.it/ad2.jpg", "is_promoted": true
                }},
                {"data": {
                    "id": "mod1", "title": "Subreddit rules", "author": "AutoModerator",
                    "permalink": "/r/EarthPorn/comments/mod1/rules/",
                    "url": "https://i.redd.it/mod1.jpg", "stickied": true
                }},
                {"data": {
                    "id": "vid1", "title": "Timelapse clip", "author": "User",
                    "permalink": "/r/EarthPorn/comments/vid1/vid/",
                    "url": "https://i.redd.it/vid1.jpg", "is_video": true
                }},
                {"data": {
                    "id": "ok1", "title": "Alpine Dawn", "author": "Photographer",
                    "permalink": "/r/EarthPorn/comments/ok1/alpine_dawn/",
                    "url": "https://i.redd.it/ok1.jpg"
                }}
            ]
        }
    });
    let page = RedditPlugin
        .parse_list_response(
            &SourceRequest {
                context: Default::default(),
                config: BTreeMap::from([(
                    "oauth_token".into(),
                    serde_json::json!("secret:reddit"),
                )]),
                query: None,
                cursor: None,
                limit: 10,
            },
            HostHttpResponse {
                status: 200,
                content_type: Some("application/json".into()),
                body: serde_json::to_vec(&body).unwrap(),
            },
        )
        .unwrap();
    assert_eq!(page.items.len(), 1);
    assert_eq!(page.items[0].id, "t3_ok1");
}
