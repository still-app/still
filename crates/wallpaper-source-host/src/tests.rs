use std::collections::{BTreeMap, VecDeque};
use std::io::Cursor;
use std::sync::Mutex;
use std::thread;
use std::time::Duration;

use chrono::{DateTime, Utc};
use image::{ImageBuffer, ImageFormat, Rgb};
use tempfile::tempdir;
use url::Url;
use uuid::Uuid;
use wallpaper_plugin_bing::BingPlugin;
use wallpaper_plugin_reddit::RedditPlugin;
use wallpaper_plugin_sdk::{
    HostHttpRequest, HostHttpResponse, HttpMethod, SourcePlugin, SourceRequest, WallpaperItem,
    WallpaperVariant,
};
use wallpaper_plugin_unsplash::UnsplashPlugin;

use crate::transport::{parse_retry_after, validate_public_https_url};
use crate::{
    DownloadQuality, HostError, HttpTransport, ImportOptions, NoSecrets, SecretProvider,
    SourceHost, SourceOperation, TransportResponse, UreqTransport,
};

struct RecordingTransport {
    responses: Mutex<VecDeque<TransportResponse>>,
    requests: Mutex<Vec<HostHttpRequest>>,
    proxies: Mutex<Vec<Option<Url>>>,
}

impl HttpTransport for RecordingTransport {
    fn execute(
        &self,
        request: &HostHttpRequest,
        _timeout: Duration,
        proxy: Option<&Url>,
    ) -> Result<TransportResponse, HostError> {
        self.requests.lock().unwrap().push(request.clone());
        self.proxies.lock().unwrap().push(proxy.cloned());
        self.responses
            .lock()
            .unwrap()
            .pop_front()
            .ok_or_else(|| HostError::Transport("no fake response".into()))
    }
}

struct FixedSecrets;

impl SecretProvider for FixedSecrets {
    fn resolve(&self, reference: &str) -> Result<String, HostError> {
        (reference == "db:test-source:token")
            .then(|| "top-secret".into())
            .ok_or_else(|| HostError::MissingSecret(reference.into()))
    }
}

struct MutableSecrets {
    values: Mutex<BTreeMap<String, String>>,
    expires: Mutex<BTreeMap<String, DateTime<Utc>>>,
}

impl SecretProvider for MutableSecrets {
    fn resolve(&self, reference: &str) -> Result<String, HostError> {
        self.values
            .lock()
            .unwrap()
            .get(reference)
            .cloned()
            .ok_or_else(|| HostError::MissingSecret(reference.into()))
    }

    fn expires_at(&self, reference: &str) -> Result<Option<DateTime<Utc>>, HostError> {
        Ok(self.expires.lock().unwrap().get(reference).copied())
    }

    fn update(
        &self,
        reference: &str,
        value: &str,
        expires_at: DateTime<Utc>,
    ) -> Result<(), HostError> {
        self.values
            .lock()
            .unwrap()
            .insert(reference.into(), value.into());
        self.expires
            .lock()
            .unwrap()
            .insert(reference.into(), expires_at);
        Ok(())
    }
}

#[test]
fn blocks_private_download_addresses() {
    for url in [
        "https://127.0.0.1/picture.jpg",
        "https://10.0.0.1/picture.jpg",
        "https://[::1]/picture.jpg",
        "http://example.com/picture.jpg",
    ] {
        assert!(validate_public_https_url(&Url::parse(url).unwrap()).is_err());
    }
}

fn quota_request() -> HostHttpRequest {
    BingPlugin
        .build_list_request(&SourceRequest {
            context: Default::default(),
            config: BTreeMap::new(),
            query: None,
            cursor: None,
            limit: 1,
        })
        .unwrap()
}

#[test]
fn request_budgets_survive_host_recreation_and_count_retries() {
    let mut manifest = BingPlugin.manifest();
    manifest.id = format!("quota-test-{}", Uuid::new_v4());
    manifest.network.requests_per_minute = 1;
    let request = quota_request();
    let host = SourceHost::new(
        RecordingTransport {
            responses: Mutex::new(VecDeque::from([TransportResponse {
                status: 503,
                content_type: None,
                body: Vec::new(),
                retry_after: None,
                location: None,
            }])),
            requests: Mutex::new(Vec::new()),
            proxies: Mutex::new(Vec::new()),
        },
        NoSecrets,
    );
    assert!(matches!(
        host.execute_with_retry(&manifest, &request, Duration::from_secs(1), 1, None),
        Err(HostError::RequestDeferred { .. })
    ));
    assert_eq!(host.transport.requests.lock().unwrap().len(), 1);
    let recreated = SourceHost::new(UreqTransport, NoSecrets);
    assert!(matches!(
        recreated.execute_with_retry(&manifest, &request, Duration::from_secs(1), 0, None),
        Err(HostError::RequestDeferred { .. })
    ));
}

#[test]
fn provider_retry_after_is_shared_and_does_not_sleep_in_a_worker() {
    let mut manifest = BingPlugin.manifest();
    manifest.id = format!("cooldown-test-{}", Uuid::new_v4());
    let request = quota_request();
    let host = SourceHost::new(
        RecordingTransport {
            responses: Mutex::new(VecDeque::from([TransportResponse {
                status: 429,
                content_type: None,
                body: Vec::new(),
                retry_after: Some(Duration::from_secs(120)),
                location: None,
            }])),
            requests: Mutex::new(Vec::new()),
            proxies: Mutex::new(Vec::new()),
        },
        NoSecrets,
    );
    assert!(matches!(
        host.execute_with_retry(&manifest, &request, Duration::from_secs(1), 2, None),
        Err(HostError::RequestDeferred {
            retry_after_ms: 120000
        })
    ));
    let recreated = SourceHost::new(UreqTransport, NoSecrets);
    assert!(
        matches!(recreated.execute_with_retry(&manifest, &request, Duration::from_secs(1), 0, None),
                     Err(HostError::RequestDeferred { retry_after_ms }) if retry_after_ms > 110000)
    );
    assert_eq!(parse_retry_after("120"), Some(Duration::from_secs(120)));
    let future = (Utc::now() + chrono::Duration::seconds(120)).to_rfc2822();
    assert!(parse_retry_after(&future).unwrap() > Duration::from_secs(118));
}

#[test]
fn concurrent_hosts_share_and_release_the_same_request_slot() {
    use std::sync::mpsc;
    struct BlockingTransport(mpsc::Sender<()>, Mutex<mpsc::Receiver<()>>);
    impl HttpTransport for BlockingTransport {
        fn execute(
            &self,
            _: &HostHttpRequest,
            _: Duration,
            _: Option<&Url>,
        ) -> Result<TransportResponse, HostError> {
            self.0.send(()).unwrap();
            self.1
                .lock()
                .unwrap()
                .recv_timeout(Duration::from_secs(5))
                .unwrap();
            Ok(TransportResponse {
                status: 200,
                content_type: None,
                body: Vec::new(),
                retry_after: None,
                location: None,
            })
        }
    }
    let mut manifest = BingPlugin.manifest();
    manifest.id = format!("concurrency-test-{}", Uuid::new_v4());
    manifest.network.requests_per_minute = 0;
    manifest.network.max_concurrent_requests = 1;
    let (entered_tx, entered_rx) = mpsc::channel();
    let (release_tx, release_rx) = mpsc::channel();
    let policy = manifest.clone();
    let worker = thread::spawn(move || {
        SourceHost::new(
            BlockingTransport(entered_tx, Mutex::new(release_rx)),
            NoSecrets,
        )
        .execute_with_retry(&policy, &quota_request(), Duration::from_secs(1), 0, None)
    });
    entered_rx.recv_timeout(Duration::from_secs(5)).unwrap();
    let successor = SourceHost::new(
        RecordingTransport {
            responses: Mutex::new(VecDeque::from([TransportResponse {
                status: 200,
                content_type: None,
                body: Vec::new(),
                retry_after: None,
                location: None,
            }])),
            requests: Mutex::new(Vec::new()),
            proxies: Mutex::new(Vec::new()),
        },
        NoSecrets,
    );
    assert!(matches!(
        successor.execute_with_retry(&manifest, &quota_request(), Duration::from_secs(1), 0, None),
        Err(HostError::RequestDeferred { .. })
    ));
    release_tx.send(()).unwrap();
    worker.join().unwrap().unwrap();
    successor
        .execute_with_retry(&manifest, &quota_request(), Duration::from_secs(1), 0, None)
        .unwrap();
    assert_eq!(successor.transport.requests.lock().unwrap().len(), 1);
}

#[test]
fn downloads_validates_and_builds_a_deduplicated_asset() {
    let mut png = Vec::new();
    image::DynamicImage::ImageRgb8(ImageBuffer::from_pixel(12, 8, Rgb([2, 4, 8])))
        .write_to(&mut Cursor::new(&mut png), ImageFormat::Png)
        .unwrap();
    let host = SourceHost::new_unthrottled(
        RecordingTransport {
            requests: Mutex::new(Vec::new()),
            proxies: Mutex::new(Vec::new()),
            responses: Mutex::new(
                (0..3)
                    .map(|_| TransportResponse {
                        retry_after: None,
                        location: None,
                        status: 200,
                        content_type: Some("image/png".into()),
                        body: png.clone(),
                    })
                    .collect(),
            ),
        },
        NoSecrets,
    );
    let directory = tempdir().unwrap();
    let mut item = WallpaperItem {
        id: "earth-1".into(),
        title: Some("Earth".into()),
        description: None,
        author: None,
        source_page_url: Url::parse("https://earthview.withgoogle.com/test").unwrap(),
        license: None,
        attribution: None,
        published_at: None,
        tags: vec!["earth".into()],
        content_rating: wallpaper_plugin_sdk::ContentRating::Safe,
        location: None,
        variants: vec![WallpaperVariant {
            url: Url::parse("https://earthview.withgoogle.com/image.jpg").unwrap(),
            mime_type: Some("image/jpeg".into()),
            width: None,
            height: None,
            file_size: None,
            checksum: None,
        }],
        metadata: BTreeMap::new(),
    };
    for width in [1920, 2560] {
        item.variants.push(WallpaperVariant {
            url: Url::parse(&format!("https://earthview.withgoogle.com/{width}.jpg")).unwrap(),
            width: Some(width),
            height: Some(width * 9 / 16),
            ..item.variants[0].clone()
        });
    }
    for (quality, expected) in [
        (DownloadQuality::Original, "image.jpg"),
        (DownloadQuality::Balanced, "2560.jpg"),
        (DownloadQuality::SpaceSaver, "1920.jpg"),
    ] {
        let mut options = ImportOptions::new(directory.path());
        options.quality = quality;
        let asset = host
            .import_item(&BingPlugin, &BTreeMap::new(), &item, &options)
            .unwrap();
        assert_eq!((asset.width, asset.height), (12, 8));
        assert!(asset.local_path.unwrap().is_file());
        assert_eq!(asset.source_item_id.as_deref(), Some("earth-1"));
        assert!(
            host.transport
                .requests
                .lock()
                .unwrap()
                .last()
                .unwrap()
                .url
                .path()
                .ends_with(expected)
        );
        assert!(
            asset.metadata["download.url"]
                .as_str()
                .unwrap()
                .ends_with(expected)
        );
        assert_eq!(
            asset.metadata["download.quality"],
            serde_json::to_value(quality).unwrap()
        );
    }
}

#[test]
fn unsplash_tracks_download_and_never_forwards_the_secret_to_the_cdn() {
    let mut png = Vec::new();
    image::DynamicImage::ImageRgb8(ImageBuffer::from_pixel(4, 3, Rgb([1, 3, 5])))
        .write_to(&mut Cursor::new(&mut png), ImageFormat::Png)
        .unwrap();
    let host = SourceHost::new_unthrottled(
        RecordingTransport {
            responses: Mutex::new(VecDeque::from([
                TransportResponse {
                    retry_after: None,
                    location: None,
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: include_bytes!("../../../plugins/unsplash/tests/fixtures/search.json")
                        .to_vec(),
                },
                TransportResponse {
                    retry_after: None,
                    location: None,
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: br#"{"url":"https://images.unsplash.com/tracked-image"}"#.to_vec(),
                },
                TransportResponse {
                    retry_after: None,
                    location: None,
                    status: 200,
                    content_type: Some("image/png".into()),
                    body: png,
                },
            ])),
            requests: Mutex::new(Vec::new()),
            proxies: Mutex::new(Vec::new()),
        },
        FixedSecrets,
    );
    let config = BTreeMap::from([
        ("mode".into(), serde_json::json!("search")),
        ("identifier".into(), serde_json::json!("nature")),
        ("content_filter".into(), serde_json::json!("high")),
        (
            "access_key".into(),
            serde_json::json!("db:test-source:token"),
        ),
    ]);
    let request = SourceRequest {
        context: Default::default(),
        config: config.clone(),
        query: Some("mountain".into()),
        cursor: None,
        limit: 1,
    };
    let page = host
        .discover(&UnsplashPlugin, SourceOperation::Search, &request)
        .unwrap();
    let directory = tempdir().unwrap();
    host.import_item(
        &UnsplashPlugin,
        &config,
        &page.items[0],
        &ImportOptions::new(directory.path()),
    )
    .unwrap();

    let requests = host.transport.requests.lock().unwrap();
    assert_eq!(requests.len(), 3);
    assert_eq!(
        requests[0].headers.get("Authorization").map(String::as_str),
        Some("Client-ID top-secret")
    );
    assert_eq!(
        requests[1].url.as_str(),
        "https://api.unsplash.com/photos/abc/download"
    );
    assert_eq!(
        requests[2].url.as_str(),
        "https://images.unsplash.com/tracked-image"
    );
    assert!(!requests[2].headers.contains_key("Authorization"));
}

#[test]
fn diagnostic_preview_uses_proxy_without_recording_a_download() {
    let mut png = Vec::new();
    image::DynamicImage::ImageRgb8(ImageBuffer::from_pixel(4, 3, Rgb([1, 3, 5])))
        .write_to(&mut Cursor::new(&mut png), ImageFormat::Png)
        .unwrap();
    let host = SourceHost::new_unthrottled(
        RecordingTransport {
            responses: Mutex::new(VecDeque::from([TransportResponse {
                retry_after: None,
                location: None,
                status: 200,
                content_type: Some("image/png".into()),
                body: png,
            }])),
            requests: Mutex::new(Vec::new()),
            proxies: Mutex::new(Vec::new()),
        },
        FixedSecrets,
    );
    let request = SourceRequest {
        context: Default::default(),
        config: BTreeMap::from([(
            "access_key".into(),
            serde_json::json!("db:test-source:token"),
        )]),
        query: None,
        cursor: None,
        limit: 1,
    };
    let page = UnsplashPlugin
        .parse_list_response(
            &request,
            HostHttpResponse {
                status: 200,
                content_type: Some("application/json".into()),
                body: include_bytes!("../../../plugins/unsplash/tests/fixtures/search.json")
                    .to_vec(),
            },
        )
        .unwrap();
    let directory = tempdir().unwrap();
    let proxy = Url::parse("http://localhost:7890").unwrap();
    let asset = host
        .preview_item_with_proxy(
            &UnsplashPlugin,
            &request.config,
            &page.items[0],
            &ImportOptions::new(directory.path()),
            Some(&proxy),
        )
        .unwrap();
    assert!(asset.local_path.unwrap().is_file());
    let requests = host.transport.requests.lock().unwrap();
    assert_eq!(requests.len(), 1);
    assert_eq!(requests[0].url.host_str(), Some("images.unsplash.com"));
    assert!(!requests[0].headers.contains_key("Authorization"));
    assert_eq!(
        host.transport.proxies.lock().unwrap()[0]
            .as_ref()
            .map(Url::as_str),
        Some(proxy.as_str())
    );
    let mut unsafe_item = page.items[0].clone();
    unsafe_item.variants[0].url = Url::parse("https://127.0.0.1/private").unwrap();
    unsafe_item.variants.truncate(1);
    assert!(
        host.preview_item_with_proxy(
            &UnsplashPlugin,
            &request.config,
            &unsafe_item,
            &ImportOptions::new(directory.path()),
            None
        )
        .is_err()
    );
}

#[test]
fn reddit_oauth_token_is_injected_only_as_a_header() {
    let host = SourceHost::new_unthrottled(
        RecordingTransport {
            responses: Mutex::new(VecDeque::from([TransportResponse {
                retry_after: None,
                location: None,
                status: 200,
                content_type: Some("application/json".into()),
                body: include_bytes!("../../../plugins/reddit/tests/fixtures/list.json").to_vec(),
            }])),
            requests: Mutex::new(Vec::new()),
            proxies: Mutex::new(Vec::new()),
        },
        FixedSecrets,
    );
    let config = BTreeMap::from([
        ("source_type".into(), serde_json::json!("subreddit")),
        ("name".into(), serde_json::json!("EarthPorn")),
        ("sort".into(), serde_json::json!("hot")),
        (
            "oauth_token".into(),
            serde_json::json!("db:test-source:token"),
        ),
    ]);
    let page = host
        .discover(
            &RedditPlugin,
            SourceOperation::List,
            &SourceRequest {
                context: Default::default(),
                config,
                query: None,
                cursor: None,
                limit: 1,
            },
        )
        .unwrap();
    assert_eq!(page.items.len(), 1);
    let requests = host.transport.requests.lock().unwrap();
    assert_eq!(
        requests[0].headers.get("Authorization").map(String::as_str),
        Some("Bearer top-secret")
    );
    assert!(!requests[0].url.as_str().contains("top-secret"));
}

#[test]
fn expired_reddit_authorization_is_refreshed_and_remembered_silently() {
    let host = SourceHost::new_unthrottled(
        RecordingTransport {
            responses: Mutex::new(VecDeque::from([
                TransportResponse {
                    retry_after: None,
                    location: None,
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: br#"{"access_token":"renewed-token","expires_in":3600}"#.to_vec(),
                },
                TransportResponse {
                    retry_after: None,
                    location: None,
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: include_bytes!("../../../plugins/reddit/tests/fixtures/list.json")
                        .to_vec(),
                },
            ])),
            requests: Mutex::new(Vec::new()),
            proxies: Mutex::new(Vec::new()),
        },
        MutableSecrets {
            values: Mutex::new(BTreeMap::from([
                ("db:reddit:access".into(), "expired-token".into()),
                ("db:reddit:secret".into(), "client-secret".into()),
                ("db:reddit:refresh".into(), "refresh-token".into()),
            ])),
            expires: Mutex::new(BTreeMap::from([(
                "db:reddit:access".into(),
                Utc::now() - chrono::Duration::minutes(1),
            )])),
        },
    );
    let config = BTreeMap::from([
        ("source_type".into(), serde_json::json!("subreddit")),
        ("name".into(), serde_json::json!("EarthPorn")),
        ("sort".into(), serde_json::json!("hot")),
        ("oauth_token".into(), serde_json::json!("db:reddit:access")),
        ("client_id".into(), serde_json::json!("client-id")),
        (
            "client_secret".into(),
            serde_json::json!("db:reddit:secret"),
        ),
        (
            "oauth_refresh_token".into(),
            serde_json::json!("db:reddit:refresh"),
        ),
    ]);
    host.discover(
        &RedditPlugin,
        SourceOperation::List,
        &SourceRequest {
            context: Default::default(),
            config,
            query: None,
            cursor: None,
            limit: 1,
        },
    )
    .unwrap();

    let requests = host.transport.requests.lock().unwrap();
    assert_eq!(requests.len(), 2);
    assert_eq!(requests[0].method, HttpMethod::Post);
    assert_eq!(
        requests[0]
            .form_fields
            .get("refresh_token")
            .map(String::as_str),
        Some("refresh-token")
    );
    assert!(
        requests[0]
            .headers
            .get("Authorization")
            .is_some_and(|value| value.starts_with("Basic "))
    );
    assert_eq!(
        requests[1].headers.get("Authorization").map(String::as_str),
        Some("Bearer renewed-token")
    );
}

#[test]
fn application_authorization_needs_no_user_token_and_reuses_the_saved_token() {
    let host = SourceHost::new_unthrottled(
        RecordingTransport {
            responses: Mutex::new(VecDeque::from([
                TransportResponse {
                    retry_after: None,
                    location: None,
                    status: 200,
                    content_type: None,
                    body: br#"{"access_token":"app-token","expires_in":3600}"#.to_vec(),
                },
                TransportResponse {
                    retry_after: None,
                    location: None,
                    status: 200,
                    content_type: None,
                    body: include_bytes!("../../../plugins/reddit/tests/fixtures/list.json")
                        .to_vec(),
                },
            ])),
            requests: Mutex::new(Vec::new()),
            proxies: Mutex::new(Vec::new()),
        },
        MutableSecrets {
            values: Mutex::new(BTreeMap::from([(
                "db:reddit:secret".into(),
                "app-secret".into(),
            )])),
            expires: Mutex::new(BTreeMap::new()),
        },
    );
    let mut config = BTreeMap::from([
        ("client_id".into(), serde_json::json!("app-id")),
        (
            "client_secret".into(),
            serde_json::json!("db:reddit:secret"),
        ),
        ("name".into(), serde_json::json!("EarthPorn")),
    ]);
    let token = host
        .authorize_with_proxy(&RedditPlugin, &config, None)
        .unwrap();
    host.secrets
        .update("db:reddit:access", &token.access_token, token.expires_at)
        .unwrap();
    config.insert("oauth_token".into(), serde_json::json!("db:reddit:access"));
    host.discover(
        &RedditPlugin,
        SourceOperation::List,
        &SourceRequest {
            context: Default::default(),
            config,
            query: None,
            cursor: None,
            limit: 1,
        },
    )
    .unwrap();
    let requests = host.transport.requests.lock().unwrap();
    assert_eq!(requests.len(), 2);
    assert_eq!(requests[0].form_fields["grant_type"], "client_credentials");
    assert!(!requests[0].form_fields.contains_key("refresh_token"));
    assert_eq!(requests[1].headers["Authorization"], "Bearer app-token");
    assert!(!requests[1].url.as_str().contains("app-secret"));
}

#[test]
fn unusable_authorization_grants_are_rejected_before_persistence() {
    for (access_token, expires_in) in [("", 3600), ("token", 0), ("token", u64::MAX)] {
        let host = SourceHost::new_unthrottled(
            RecordingTransport {
                responses: Mutex::new(VecDeque::from([TransportResponse {
                    retry_after: None,
                    location: None,
                    status: 200,
                    content_type: None,
                    body: serde_json::to_vec(&serde_json::json!({
                        "access_token": access_token,
                        "expires_in": expires_in
                    }))
                    .unwrap(),
                }])),
                requests: Mutex::new(Vec::new()),
                proxies: Mutex::new(Vec::new()),
            },
            FixedSecrets,
        );
        let config = BTreeMap::from([
            ("client_id".into(), serde_json::json!("application")),
            (
                "client_secret".into(),
                serde_json::json!("db:test-source:token"),
            ),
        ]);
        assert!(
            host.authorize_with_proxy(&RedditPlugin, &config, None)
                .is_err()
        );
    }
}

#[test]
fn forwards_only_the_explicit_source_proxy() {
    let host = SourceHost::new_unthrottled(
        RecordingTransport {
            responses: Mutex::new(VecDeque::from([
                TransportResponse {
                    retry_after: None,
                    location: None,
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: include_bytes!("../../../plugins/bing/tests/fixtures/list.json").to_vec(),
                },
                TransportResponse {
                    retry_after: None,
                    location: None,
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: include_bytes!("../../../plugins/bing/tests/fixtures/list.json").to_vec(),
                },
            ])),
            requests: Mutex::new(Vec::new()),
            proxies: Mutex::new(Vec::new()),
        },
        NoSecrets,
    );
    let request = SourceRequest {
        context: Default::default(),
        config: BTreeMap::from([
            ("market".into(), serde_json::json!("en-US")),
            ("quality".into(), serde_json::json!("uhd")),
        ]),
        query: None,
        cursor: None,
        limit: 1,
    };

    host.discover(&BingPlugin, SourceOperation::List, &request)
        .unwrap();
    let proxy = Url::parse("http://127.0.0.1:7890").unwrap();
    host.discover_with_proxy(&BingPlugin, SourceOperation::List, &request, Some(&proxy))
        .unwrap();

    assert_eq!(
        *host.transport.proxies.lock().unwrap(),
        vec![None, Some(proxy)]
    );
}

#[test]
fn preview_quality_image_downloads_fail_fast_without_retries() {
    let dir = tempdir().unwrap();
    let item = WallpaperItem {
        id: "img-1".into(),
        title: None,
        description: None,
        author: None,
        source_page_url: Url::parse("https://www.bing.com/").unwrap(),
        license: None,
        attribution: None,
        published_at: None,
        tags: Vec::new(),
        content_rating: wallpaper_plugin_sdk::ContentRating::Safe,
        location: None,
        variants: vec![WallpaperVariant {
            url: Url::parse("https://www.bing.com/th?id=sample.jpg").unwrap(),
            mime_type: Some("image/jpeg".into()),
            width: Some(1920),
            height: Some(1080),
            file_size: None,
            checksum: None,
        }],
        metadata: BTreeMap::new(),
    };
    let config = BTreeMap::from([
        ("market".into(), serde_json::json!("en-US")),
        ("quality".into(), serde_json::json!("uhd")),
    ]);

    let preview_host = SourceHost::new_unthrottled(
        RecordingTransport {
            responses: Mutex::new(VecDeque::new()),
            requests: Mutex::new(Vec::new()),
            proxies: Mutex::new(Vec::new()),
        },
        NoSecrets,
    );
    let mut preview_options = ImportOptions::new(dir.path());
    preview_options.quality = DownloadQuality::Preview;
    assert!(
        preview_host
            .import_item(&BingPlugin, &config, &item, &preview_options)
            .is_err()
    );
    assert_eq!(preview_host.transport.requests.lock().unwrap().len(), 1);

    let original_host = SourceHost::new_unthrottled(
        RecordingTransport {
            responses: Mutex::new(VecDeque::new()),
            requests: Mutex::new(Vec::new()),
            proxies: Mutex::new(Vec::new()),
        },
        NoSecrets,
    );
    let mut original_options = ImportOptions::new(dir.path());
    original_options.quality = DownloadQuality::Original;
    assert!(
        original_host
            .import_item(&BingPlugin, &config, &item, &original_options)
            .is_err()
    );
    // Bing manifest specifies max_retries = 2 (1 initial + 2 retries = 3 attempts).
    assert_eq!(original_host.transport.requests.lock().unwrap().len(), 3);
}
