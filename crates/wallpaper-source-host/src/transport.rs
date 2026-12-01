use std::collections::HashMap;
use std::fmt;
use std::net::IpAddr;
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

use chrono::{DateTime, Utc};
use ureq::config::Config;
use ureq::http::Uri;
use ureq::unversioned::resolver::{DefaultResolver, ResolvedSocketAddrs, Resolver};
use ureq::unversioned::transport::{DefaultConnector, NextTimeout};
use url::Url;
use wallpaper_plugin_sdk::{HostHttpRequest, HttpMethod};

use crate::HostError;
use crate::download::redacted_url;

#[derive(Debug, Clone)]
pub struct TransportResponse {
    pub status: u16,
    pub content_type: Option<String>,
    pub body: Vec<u8>,
    pub retry_after: Option<Duration>,
    pub location: Option<String>,
}

pub trait HttpTransport: Send + Sync {
    fn execute(
        &self,
        request: &HostHttpRequest,
        timeout: Duration,
        proxy: Option<&Url>,
    ) -> Result<TransportResponse, HostError>;
}

const DEFAULT_USER_AGENT: &str =
    "StillWallpaper/0.1.0 (https://github.com/still-app/still; desktop wallpaper client)";
const MAX_PROXIED_AGENTS: usize = 8;

#[derive(Debug, Default)]
pub struct UreqTransport;

impl HttpTransport for UreqTransport {
    fn execute(
        &self,
        request: &HostHttpRequest,
        timeout: Duration,
        proxy: Option<&Url>,
    ) -> Result<TransportResponse, HostError> {
        validate_public_https_url(&request.url)?;

        let agent = match proxy {
            Some(proxy_url) => proxied_agent(proxy_url)?,
            None => direct_agent().clone(),
        };

        let mut response = match request.method {
            HttpMethod::Get => {
                apply_request_options(agent.get(request.url.as_str()), request, timeout).call()
            }
            HttpMethod::Post => {
                apply_request_options(agent.post(request.url.as_str()), request, timeout)
                    .send_form(&request.form_fields)
            }
        }
        .map_err(map_ureq_error)?;

        let status = response.status().as_u16();
        let retry_after = response
            .headers()
            .get("retry-after")
            .and_then(|value| value.to_str().ok())
            .and_then(parse_retry_after);
        let content_type = response
            .headers()
            .get("content-type")
            .and_then(|value| value.to_str().ok())
            .map(str::to_owned);
        let location = response
            .headers()
            .get("location")
            .and_then(|value| value.to_str().ok())
            .map(str::to_owned);
        let body = response
            .body_mut()
            .with_config()
            .limit(request.max_response_bytes)
            .read_to_vec()
            .map_err(map_ureq_error)?;
        Ok(TransportResponse {
            status,
            content_type,
            body,
            retry_after,
            location,
        })
    }
}

fn direct_agent() -> &'static ureq::Agent {
    static DIRECT_AGENT: OnceLock<ureq::Agent> = OnceLock::new();
    DIRECT_AGENT.get_or_init(|| build_agent(None).expect("direct HTTPS agent configuration"))
}

fn proxied_agent(proxy_url: &Url) -> Result<ureq::Agent, HostError> {
    static PROXIED_AGENTS: OnceLock<Mutex<HashMap<String, ureq::Agent>>> = OnceLock::new();
    let cache = PROXIED_AGENTS.get_or_init(|| Mutex::new(HashMap::new()));
    let key = proxy_url.as_str();
    let mut guard = cache
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if let Some(agent) = guard.get(key) {
        return Ok(agent.clone());
    }
    let agent = build_agent(Some(proxy_url))?;
    if guard.len() >= MAX_PROXIED_AGENTS
        && let Some(evict_key) = guard.keys().next().cloned()
    {
        guard.remove(&evict_key);
    }
    guard.insert(key.to_owned(), agent.clone());
    Ok(agent)
}

fn build_agent(proxy_url: Option<&Url>) -> Result<ureq::Agent, HostError> {
    let proxy = proxy_url
        .map(|url| ureq::Proxy::new(url.as_str()))
        .transpose()
        .map_err(|error| HostError::InvalidProxy(error.to_string()))?;
    let config = ureq::Agent::config_builder()
        .https_only(true)
        .max_redirects(0)
        .http_status_as_error(false)
        .proxy(proxy)
        .build();
    let resolver = PublicIpResolver::new(proxy_url);
    Ok(ureq::Agent::with_parts(
        config,
        DefaultConnector::default(),
        resolver,
    ))
}

fn apply_request_options<B>(
    mut builder: ureq::RequestBuilder<B>,
    request: &HostHttpRequest,
    timeout: Duration,
) -> ureq::RequestBuilder<B> {
    builder = builder.config().timeout_global(Some(timeout)).build();
    if !request
        .headers
        .keys()
        .any(|name| name.eq_ignore_ascii_case("user-agent"))
    {
        builder = builder.header("User-Agent", DEFAULT_USER_AGENT);
    }
    for (name, value) in &request.headers {
        builder = builder.header(name, value);
    }
    builder
}

fn map_ureq_error(error: ureq::Error) -> HostError {
    if let ureq::Error::Other(inner) = &error
        && let Some(non_public) = inner.downcast_ref::<NonPublicAddressError>()
    {
        return HostError::NonPublicAddress(non_public.0);
    }
    HostError::Transport(error.to_string())
}

#[derive(Debug)]
struct NonPublicAddressError(IpAddr);

impl fmt::Display for NonPublicAddressError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "resolved to non-public address: {}", self.0)
    }
}

impl std::error::Error for NonPublicAddressError {}

#[derive(Debug, Clone)]
struct ProxyEndpoint {
    scheme: String,
    host: String,
    port: Option<u16>,
}

impl ProxyEndpoint {
    fn from_url(url: &Url) -> Option<Self> {
        Some(Self {
            scheme: url.scheme().to_ascii_lowercase(),
            host: url.host_str()?.to_ascii_lowercase(),
            port: url.port_or_known_default(),
        })
    }

    fn matches(&self, uri: &Uri) -> bool {
        let Some(scheme) = uri.scheme_str() else {
            return false;
        };
        let Some(host) = uri.host() else {
            return false;
        };
        let port = uri
            .port_u16()
            .or_else(|| match scheme.to_ascii_lowercase().as_str() {
                "http" => Some(80),
                "https" => Some(443),
                "socks4" | "socks4a" | "socks5" | "socks5h" => Some(1080),
                _ => None,
            });
        scheme.eq_ignore_ascii_case(&self.scheme)
            && host.eq_ignore_ascii_case(&self.host)
            && port == self.port
    }
}

#[derive(Debug)]
struct PublicIpResolver {
    inner: DefaultResolver,
    allowed_proxy: Option<ProxyEndpoint>,
}

impl PublicIpResolver {
    fn new(proxy_url: Option<&Url>) -> Self {
        Self {
            inner: DefaultResolver::default(),
            allowed_proxy: proxy_url.and_then(ProxyEndpoint::from_url),
        }
    }
}

impl Resolver for PublicIpResolver {
    fn resolve(
        &self,
        uri: &Uri,
        config: &Config,
        timeout: NextTimeout,
    ) -> Result<ResolvedSocketAddrs, ureq::Error> {
        let addrs = self.inner.resolve(uri, config, timeout)?;
        if self
            .allowed_proxy
            .as_ref()
            .is_some_and(|proxy| proxy.matches(uri))
        {
            return Ok(addrs);
        }
        if let Some(address) = addrs.iter().find(|address| !is_public_ip(address.ip())) {
            return Err(ureq::Error::Other(Box::new(NonPublicAddressError(
                address.ip(),
            ))));
        }
        Ok(addrs)
    }
}

pub(crate) fn parse_retry_after(value: &str) -> Option<Duration> {
    if let Ok(seconds) = value.trim().parse() {
        return Some(Duration::from_secs(seconds));
    }
    DateTime::parse_from_rfc2822(value).ok().map(|date| {
        (date.with_timezone(&Utc) - Utc::now())
            .to_std()
            .unwrap_or_default()
    })
}

pub(crate) fn request_deferred(delay: Duration) -> HostError {
    HostError::RequestDeferred {
        retry_after_ms: u64::try_from(delay.as_millis()).unwrap_or(u64::MAX).max(1),
    }
}

pub(crate) fn validate_public_https_url(url: &Url) -> Result<(), HostError> {
    if url.scheme() != "https" || url.username() != "" || url.password().is_some() {
        return Err(HostError::InvalidDownloadUrl(redacted_url(url)));
    }
    let host = url
        .host_str()
        .ok_or_else(|| HostError::InvalidDownloadUrl(redacted_url(url)))?;
    if host.eq_ignore_ascii_case("localhost") || host.ends_with(".localhost") {
        return Err(HostError::InvalidDownloadUrl(host.into()));
    }
    if let Ok(ip) = host.trim_matches(['[', ']']).parse::<IpAddr>()
        && !is_public_ip(ip)
    {
        return Err(HostError::NonPublicAddress(ip));
    }
    Ok(())
}

fn is_public_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => {
            let [a, b, _, _] = ip.octets();
            !(ip.is_private()
                || ip.is_loopback()
                || ip.is_link_local()
                || ip.is_broadcast()
                || ip.is_documentation()
                || ip.is_unspecified()
                || ip.is_multicast()
                || a == 0
                || (a == 100 && (64..=127).contains(&b))
                || a >= 240)
        }
        IpAddr::V6(ip) => {
            let first = ip.segments()[0];
            !(ip.is_loopback()
                || ip.is_unspecified()
                || ip.is_multicast()
                || (first & 0xfe00) == 0xfc00
                || (first & 0xffc0) == 0xfe80
                || ip
                    .to_ipv4_mapped()
                    .is_some_and(|mapped| !is_public_ip(mapped.into())))
        }
    }
}

pub(crate) fn is_transient_status(status: u16) -> bool {
    matches!(status, 429 | 500 | 502 | 503 | 504)
}

#[cfg(test)]
mod tests {
    use std::net::{IpAddr, Ipv4Addr};

    use ureq::unversioned::transport::time::Duration as UreqDuration;

    use super::*;

    #[test]
    fn rejected_url_credentials_and_query_are_redacted() {
        let url = Url::parse(
            "https://private-user:private-password@example.com/path?token=private-token#private-fragment",
        )
        .unwrap();
        let error = validate_public_https_url(&url).unwrap_err();
        assert_eq!(
            error.to_string(),
            "download URL is not allowed: https://example.com/path"
        );
    }

    #[test]
    fn public_ip_resolver_rejects_loopback_and_maps_to_non_public_host_error() {
        let resolver = PublicIpResolver::new(None);
        let uri: Uri = "https://127.0.0.1:443/secret.png".parse().unwrap();
        let config = Config::default();
        let timeout = NextTimeout {
            after: UreqDuration::NotHappening,
            reason: ureq::Timeout::Global,
        };
        let err = resolver.resolve(&uri, &config, timeout).unwrap_err();
        assert!(matches!(
            map_ureq_error(err),
            HostError::NonPublicAddress(IpAddr::V4(ip)) if ip == Ipv4Addr::LOCALHOST
        ));
    }

    #[test]
    fn public_ip_resolver_allows_only_the_configured_local_proxy_endpoint() {
        let proxy_url = Url::parse("http://127.0.0.1:7890").unwrap();
        let resolver = PublicIpResolver::new(Some(&proxy_url));
        let config = Config::default();
        let timeout = NextTimeout {
            after: UreqDuration::NotHappening,
            reason: ureq::Timeout::Global,
        };

        let proxy_uri: Uri = "http://127.0.0.1:7890".parse().unwrap();
        let resolved = resolver.resolve(&proxy_uri, &config, timeout).unwrap();
        assert_eq!(resolved[0].ip(), IpAddr::V4(Ipv4Addr::LOCALHOST));

        // Non-proxy target on loopback is still rejected.
        let target_uri: Uri = "https://127.0.0.1:443/internal".parse().unwrap();
        let err = resolver.resolve(&target_uri, &config, timeout).unwrap_err();
        assert!(matches!(
            map_ureq_error(err),
            HostError::NonPublicAddress(IpAddr::V4(ip)) if ip == Ipv4Addr::LOCALHOST
        ));
    }
}
