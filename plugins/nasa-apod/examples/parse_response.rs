//! Inspect a captured NASA response with the same parser shipped in the plugin.
use std::collections::BTreeMap;
use std::io::Read;

use wallpaper_plugin_nasa_apod::NasaApodPlugin;
use wallpaper_plugin_sdk::{HostHttpResponse, SourcePlugin, SourceRequest};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut body = Vec::new();
    std::io::stdin().read_to_end(&mut body)?;
    let request = SourceRequest {
        context: Default::default(),
        config: BTreeMap::new(),
        query: None,
        cursor: None,
        limit: 25,
    };
    let page = NasaApodPlugin.parse_list_response(
        &request,
        HostHttpResponse {
            status: 200,
            content_type: Some("application/json".into()),
            body,
        },
    )?;
    println!("{}", serde_json::to_string_pretty(&page)?);
    Ok(())
}
