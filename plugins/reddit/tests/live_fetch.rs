use std::collections::BTreeMap;
use std::process::Command;

use wallpaper_plugin_reddit::RedditPlugin;
use wallpaper_plugin_sdk::{
    HostHttpRequest, HostHttpResponse, SourcePlugin, SourceRequest, request_is_allowed,
};

fn fetch_live(req: &HostHttpRequest) -> HostHttpResponse {
    let mut cmd = Command::new("curl.exe");
    cmd.args(["-sS", "-L", "--max-time", "20", "-w", "\n%{http_code}"]);
    for (k, v) in &req.headers {
        cmd.args(["-H", &format!("{k}: {v}")]);
    }
    cmd.arg(req.url.as_str());
    let output = cmd.output().expect("curl.exe should be available");
    assert!(output.status.success(), "curl failed: {:?}", output.stderr);
    let raw = output.stdout;
    let split = raw
        .iter()
        .rposition(|&b| b == b'\n')
        .expect("status separator");
    let status: u16 = std::str::from_utf8(&raw[split + 1..])
        .unwrap()
        .trim()
        .parse()
        .unwrap();
    HostHttpResponse {
        status,
        content_type: Some("application/json".into()),
        body: raw[..split].to_vec(),
    }
}

fn verify_image_reachable(url: &str) {
    let output = Command::new("curl.exe")
        .args([
            "-sS",
            "-L",
            "-I",
            "--max-time",
            "20",
            "-H",
            "User-Agent: Still/0.2.0",
            "-o",
            "NUL",
            "-w",
            "%{http_code} %{content_type}",
            url,
        ])
        .output()
        .expect("curl HEAD");
    assert!(output.status.success());
    let text = String::from_utf8_lossy(&output.stdout);
    let mut parts = text.split_whitespace();
    let code: u16 = parts.next().unwrap_or("0").parse().unwrap_or(0);
    let content_type = parts.next().unwrap_or("");
    assert!(
        (200..300).contains(&code),
        "image URL {url} returned HTTP {code} ({text})"
    );
    assert!(
        content_type.starts_with("image/"),
        "image URL {url} returned non-image content-type: {content_type}"
    );
}

#[test]
#[ignore = "hits live Arctic Shift API and Reddit image CDN"]
fn live_zero_config_reddit_returns_reachable_wallpapers() {
    let plugin = RedditPlugin;
    let req = SourceRequest {
        context: Default::default(),
        config: BTreeMap::new(),
        query: None,
        cursor: None,
        limit: 10,
    };
    let http = plugin.build_list_request(&req).unwrap();
    assert!(request_is_allowed(&plugin.manifest(), &http, &req.config));
    let response = fetch_live(&http);
    assert_eq!(response.status, 200);
    let page = plugin.parse_list_response(&req, response).unwrap();
    assert!(
        !page.items.is_empty(),
        "expected non-empty Reddit items from Arctic Shift"
    );
    assert!(page.next_cursor.is_some());
    let first = &page.items[0];
    let img_url = first.variants[0].url.as_str();
    assert!(img_url.starts_with("https://"));
    verify_image_reachable(img_url);
    println!(
        "REDDIT_LIVE_OK count={} cursor={:?} sample_url={}",
        page.items.len(),
        page.next_cursor,
        img_url
    );
}
