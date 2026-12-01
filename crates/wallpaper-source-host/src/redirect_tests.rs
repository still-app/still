use std::collections::{BTreeMap, VecDeque};
use std::io::Cursor;
use std::sync::Mutex;
use std::time::Duration;

use image::{ImageBuffer, ImageFormat, Rgb};
use tempfile::tempdir;
use url::Url;
use wallpaper_plugin_bing::BingPlugin;
use wallpaper_plugin_sdk::{ContentRating, HostHttpRequest, WallpaperItem, WallpaperVariant};

use crate::{HostError, HttpTransport, ImportOptions, NoSecrets, SourceHost, TransportResponse};

struct QueueTransport {
    responses: Mutex<VecDeque<TransportResponse>>,
    requests: Mutex<Vec<HostHttpRequest>>,
}

impl HttpTransport for QueueTransport {
    fn execute(
        &self,
        request: &HostHttpRequest,
        _timeout: Duration,
        _proxy: Option<&Url>,
    ) -> Result<TransportResponse, HostError> {
        self.requests.lock().unwrap().push(request.clone());
        self.responses
            .lock()
            .unwrap()
            .pop_front()
            .ok_or_else(|| HostError::Transport("no fake response".into()))
    }
}

fn sample_png() -> Vec<u8> {
    let mut png = Vec::new();
    image::DynamicImage::ImageRgb8(ImageBuffer::from_pixel(8, 6, Rgb([10, 20, 30])))
        .write_to(&mut Cursor::new(&mut png), ImageFormat::Png)
        .unwrap();
    png
}

fn sample_item(url: &str) -> WallpaperItem {
    WallpaperItem {
        id: "redirect-1".into(),
        title: Some("Redirected Photo".into()),
        description: None,
        author: None,
        source_page_url: Url::parse("https://picsum.photos/id/0").unwrap(),
        license: None,
        attribution: None,
        published_at: None,
        tags: vec![],
        content_rating: ContentRating::Safe,
        location: None,
        variants: vec![WallpaperVariant {
            url: Url::parse(url).unwrap(),
            mime_type: Some("image/png".into()),
            width: Some(8),
            height: Some(6),
            file_size: None,
            checksum: None,
        }],
        metadata: BTreeMap::new(),
    }
}

#[test]
fn follows_public_https_image_redirects_up_to_limit() {
    let host = SourceHost::new_unthrottled(
        QueueTransport {
            responses: Mutex::new(VecDeque::from([
                TransportResponse {
                    status: 302,
                    content_type: None,
                    body: Vec::new(),
                    retry_after: None,
                    location: Some("https://fastly.picsum.photos/id/0/final.png".into()),
                },
                TransportResponse {
                    status: 200,
                    content_type: Some("image/png".into()),
                    body: sample_png(),
                    retry_after: None,
                    location: None,
                },
            ])),
            requests: Mutex::new(Vec::new()),
        },
        NoSecrets,
    );
    let dir = tempdir().unwrap();
    let asset = host
        .import_item(
            &BingPlugin,
            &BTreeMap::new(),
            &sample_item("https://picsum.photos/id/0/5000/3333"),
            &ImportOptions::new(dir.path()),
        )
        .unwrap();
    assert_eq!((asset.width, asset.height), (8, 6));
    let requests = host.transport.requests.lock().unwrap();
    assert_eq!(requests.len(), 2);
    assert_eq!(
        requests[1].url.as_str(),
        "https://fastly.picsum.photos/id/0/final.png"
    );
    assert!(!requests[1].headers.contains_key("Authorization"));
}

#[test]
fn blocks_private_and_insecure_image_redirect_targets() {
    for target in [
        "https://127.0.0.1/private.png",
        "http://example.com/downgrade.png",
    ] {
        let host = SourceHost::new_unthrottled(
            QueueTransport {
                responses: Mutex::new(VecDeque::from([TransportResponse {
                    status: 302,
                    content_type: None,
                    body: Vec::new(),
                    retry_after: None,
                    location: Some(target.into()),
                }])),
                requests: Mutex::new(Vec::new()),
            },
            NoSecrets,
        );
        let dir = tempdir().unwrap();
        let err = host
            .import_item(
                &BingPlugin,
                &BTreeMap::new(),
                &sample_item("https://picsum.photos/id/0/5000/3333"),
                &ImportOptions::new(dir.path()),
            )
            .unwrap_err();
        assert!(
            matches!(
                err,
                HostError::NonPublicAddress(_) | HostError::InvalidDownloadUrl(_)
            ),
            "expected SSRF/scheme rejection for {target}, got {err:?}"
        );
    }
}

#[test]
fn rejects_redirect_loops_beyond_max_hops() {
    let redirects = (0..4).map(|idx| TransportResponse {
        status: 302,
        content_type: None,
        body: Vec::new(),
        retry_after: None,
        location: Some(format!("https://picsum.photos/hop/{idx}")),
    });
    let host = SourceHost::new_unthrottled(
        QueueTransport {
            responses: Mutex::new(redirects.collect()),
            requests: Mutex::new(Vec::new()),
        },
        NoSecrets,
    );
    let dir = tempdir().unwrap();
    let err = host
        .import_item(
            &BingPlugin,
            &BTreeMap::new(),
            &sample_item("https://picsum.photos/hop/start"),
            &ImportOptions::new(dir.path()),
        )
        .unwrap_err();
    assert!(matches!(
        err,
        HostError::DownloadHttpStatus { status: 302, .. }
    ));
}
