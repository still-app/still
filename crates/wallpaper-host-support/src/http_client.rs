//! Shared blocking HTTP client over `ureq 3.3` with cooperative cancellation
//! and host-to-address pinning, eliminating async runtime and HTTP stack bloat.

use std::fmt;
use std::io::{Read, Write};
use std::net::SocketAddr;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use sha2::{Digest, Sha256};
use ureq::Agent;
use ureq::config::Config;
use ureq::http::Uri;
use ureq::unversioned::resolver::{DefaultResolver, ResolvedSocketAddrs, Resolver};
use ureq::unversioned::transport::{
    Buffers, ConnectProxyConnector, ConnectionDetails, Connector, NextTimeout, RustlsConnector,
    TcpConnector, Transport,
};
use url::Url;

const CANCEL_POLL_INTERVAL: Duration = Duration::from_millis(250);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Method {
    Get,
    Post,
}

#[derive(Debug)]
pub struct CancelledError;

impl fmt::Display for CancelledError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("operation cancelled")
    }
}

impl std::error::Error for CancelledError {}

#[derive(Debug)]
struct CancellableTcpConnector {
    inner: TcpConnector,
    cancels: Vec<Arc<AtomicBool>>,
}

fn any_cancelled(cancels: &[Arc<AtomicBool>]) -> bool {
    cancels.iter().any(|c| c.load(Ordering::Relaxed))
}

impl<In: Transport> Connector<In> for CancellableTcpConnector {
    type Out = CancellableTransport<<TcpConnector as Connector<In>>::Out>;

    fn connect(
        &self,
        details: &ConnectionDetails,
        chained: Option<In>,
    ) -> Result<Option<Self::Out>, ureq::Error> {
        if any_cancelled(&self.cancels) {
            return Err(ureq::Error::Other(Box::new(CancelledError)));
        }
        Ok(self
            .inner
            .connect(details, chained)?
            .map(|inner| CancellableTransport {
                inner,
                cancels: self.cancels.clone(),
            }))
    }
}

#[derive(Debug)]
struct CancellableTransport<T: Transport> {
    inner: T,
    cancels: Vec<Arc<AtomicBool>>,
}

impl<T: Transport> Transport for CancellableTransport<T> {
    fn buffers(&mut self) -> &mut dyn Buffers {
        self.inner.buffers()
    }

    fn transmit_output(&mut self, amount: usize, timeout: NextTimeout) -> Result<(), ureq::Error> {
        if any_cancelled(&self.cancels) {
            return Err(ureq::Error::Other(Box::new(CancelledError)));
        }
        self.inner.transmit_output(amount, timeout)
    }

    fn await_input(&mut self, timeout: NextTimeout) -> Result<bool, ureq::Error> {
        if self.cancels.is_empty() {
            return self.inner.await_input(timeout);
        }
        let deadline = timeout.not_zero().map(|d| Instant::now() + *d);
        loop {
            if any_cancelled(&self.cancels) {
                return Err(ureq::Error::Other(Box::new(CancelledError)));
            }
            let slice = match deadline {
                Some(dl) => {
                    let rem = dl.saturating_duration_since(Instant::now());
                    if rem.is_zero() {
                        return Err(ureq::Error::Timeout(timeout.reason));
                    }
                    rem.min(CANCEL_POLL_INTERVAL)
                }
                None => CANCEL_POLL_INTERVAL,
            };
            let sliced = NextTimeout {
                after: slice.into(),
                reason: timeout.reason,
            };
            match self.inner.await_input(sliced) {
                Err(ureq::Error::Timeout(_)) => {
                    if any_cancelled(&self.cancels) {
                        return Err(ureq::Error::Other(Box::new(CancelledError)));
                    }
                    if let Some(dl) = deadline
                        && Instant::now() >= dl
                    {
                        return Err(ureq::Error::Timeout(timeout.reason));
                    }
                }
                other => return other,
            }
        }
    }

    fn is_open(&mut self) -> bool {
        self.inner.is_open()
    }

    fn is_tls(&self) -> bool {
        self.inner.is_tls()
    }
}

#[derive(Debug)]
struct PinnedResolver {
    host: String,
    addrs: Vec<SocketAddr>,
    fallback: DefaultResolver,
}

impl Resolver for PinnedResolver {
    fn resolve(
        &self,
        uri: &Uri,
        config: &Config,
        timeout: NextTimeout,
    ) -> Result<ResolvedSocketAddrs, ureq::Error> {
        if let Some(host) = uri.host()
            && host
                .trim_matches(['[', ']'])
                .eq_ignore_ascii_case(&self.host)
        {
            let port = uri.port_u16().unwrap_or(match uri.scheme_str() {
                Some("https") => 443,
                _ => 80,
            });
            let mut out = self.empty();
            for addr in &self.addrs {
                if out.len() < 16 {
                    let mut bound = *addr;
                    if bound.port() == 0 {
                        bound.set_port(port);
                    }
                    out.push(bound);
                }
            }
            if !out.is_empty() {
                return Ok(out);
            }
        }
        self.fallback.resolve(uri, config, timeout)
    }
}

pub struct ResponseMeta {
    pub status: u16,
    pub location: Option<String>,
}

pub enum HttpError {
    Cancelled,
    Transport(String),
}

pub fn is_cancelled(error: &ureq::Error) -> bool {
    matches!(error, ureq::Error::Other(inner) if inner.downcast_ref::<CancelledError>().is_some())
}

pub fn build_agent(
    connect_timeout: Duration,
    total_timeout: Duration,
    use_proxy: bool,
    pinned: Option<(&str, Vec<SocketAddr>)>,
    cancel: Option<Arc<AtomicBool>>,
) -> Agent {
    build_agent_with_cancels(
        connect_timeout,
        total_timeout,
        use_proxy,
        pinned,
        cancel.into_iter().collect(),
    )
}

pub fn build_agent_with_cancels(
    connect_timeout: Duration,
    total_timeout: Duration,
    use_proxy: bool,
    pinned: Option<(&str, Vec<SocketAddr>)>,
    cancels: Vec<Arc<AtomicBool>>,
) -> Agent {
    let mut cfg = Config::builder()
        .max_redirects(0)
        .http_status_as_error(false)
        .timeout_connect(Some(connect_timeout))
        .timeout_global(Some(total_timeout));
    if !use_proxy {
        cfg = cfg.proxy(None);
    } else if let Some(proxy) = ureq::Proxy::try_from_env() {
        cfg = cfg.proxy(Some(proxy));
    } else if let Some(proxy) = detect_system_proxy() {
        cfg = cfg.proxy(Some(proxy));
    }
    let config = cfg.build();
    let connector = ()
        .chain(CancellableTcpConnector {
            inner: TcpConnector::default(),
            cancels,
        })
        .chain(ConnectProxyConnector::default())
        .chain(RustlsConnector::default());
    match pinned {
        Some((host, addrs)) => Agent::with_parts(
            config,
            connector,
            PinnedResolver {
                host: host.to_owned(),
                addrs,
                fallback: DefaultResolver::default(),
            },
        ),
        None => Agent::with_parts(config, connector, DefaultResolver::default()),
    }
}

type OpenedResponse = (ResponseMeta, Option<u64>, Box<dyn Read + Send>);

#[allow(clippy::too_many_arguments)]
fn send_request(
    agent: &Agent,
    method: Method,
    url: &Url,
    user_agent: &str,
    headers: &[(&str, &str)],
    body: Option<&[u8]>,
    content_type: Option<&str>,
    cancel: Option<&AtomicBool>,
) -> Result<OpenedResponse, HttpError> {
    if cancel.is_some_and(|c| c.load(Ordering::Relaxed)) {
        return Err(HttpError::Cancelled);
    }

    let response = match method {
        Method::Get => {
            let mut req = agent.get(url.as_str()).header("User-Agent", user_agent);
            for (k, v) in headers {
                req = req.header(*k, *v);
            }
            req.call()
        }
        Method::Post => {
            let mut req = agent.post(url.as_str()).header("User-Agent", user_agent);
            for (k, v) in headers {
                req = req.header(*k, *v);
            }
            if let Some(ct) = content_type {
                req = req.content_type(ct);
            }
            match body {
                Some(bytes) => req.send(bytes),
                None => req.send_empty(),
            }
        }
    }
    .map_err(|err| {
        if is_cancelled(&err) {
            HttpError::Cancelled
        } else {
            HttpError::Transport(err.to_string())
        }
    })?;

    if cancel.is_some_and(|c| c.load(Ordering::Relaxed)) {
        return Err(HttpError::Cancelled);
    }

    let status = response.status().as_u16();
    let location = response
        .headers()
        .get("location")
        .and_then(|v| v.to_str().ok())
        .map(str::to_owned);
    let content_length = response
        .headers()
        .get("content-length")
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.trim().parse::<u64>().ok());

    let meta = ResponseMeta { status, location };
    let reader = Box::new(response.into_body().into_reader());
    Ok((meta, content_length, reader))
}

#[allow(clippy::too_many_arguments)]
pub fn send_and_read(
    agent: &Agent,
    method: Method,
    url: &Url,
    user_agent: &str,
    headers: &[(&str, &str)],
    body: Option<&[u8]>,
    content_type: Option<&str>,
    max_bytes: usize,
    cancel: Option<&AtomicBool>,
    mut on_chunk: impl FnMut(usize, Option<u64>) -> Result<(), String>,
) -> Result<(ResponseMeta, Vec<u8>), HttpError> {
    let (meta, content_length, mut reader) = send_request(
        agent,
        method,
        url,
        user_agent,
        headers,
        body,
        content_type,
        cancel,
    )?;

    if !(200..300).contains(&meta.status) {
        return Ok((meta, Vec::new()));
    }
    if content_length.is_some_and(|len| len > max_bytes as u64) {
        return Err(HttpError::Transport(
            "Response exceeds the size limit".into(),
        ));
    }

    let mut bytes = Vec::new();
    let mut buf = [0u8; 32 * 1024];
    loop {
        if cancel.is_some_and(|c| c.load(Ordering::Relaxed)) {
            return Err(HttpError::Cancelled);
        }
        let n = reader.read(&mut buf).map_err(|err| {
            if let Some(ue) = err.get_ref().and_then(|e| e.downcast_ref::<ureq::Error>())
                && is_cancelled(ue)
            {
                return HttpError::Cancelled;
            }
            HttpError::Transport(err.to_string())
        })?;
        if n == 0 {
            break;
        }
        if bytes.len().saturating_add(n) > max_bytes {
            return Err(HttpError::Transport(
                "Response exceeds the size limit".into(),
            ));
        }
        bytes.extend_from_slice(&buf[..n]);
        on_chunk(bytes.len(), content_length).map_err(|msg| {
            if cancel.is_some_and(|c| c.load(Ordering::Relaxed)) {
                HttpError::Cancelled
            } else {
                HttpError::Transport(msg)
            }
        })?;
    }
    Ok((meta, bytes))
}

/// Streams a GET response directly into a writable sink while computing SHA-256.
#[allow(clippy::too_many_arguments)]
pub fn send_to_file(
    agent: &Agent,
    url: &Url,
    user_agent: &str,
    headers: &[(&str, &str)],
    sink: &mut dyn Write,
    max_bytes: u64,
    cancel: Option<&AtomicBool>,
    mut on_chunk: impl FnMut(u64, Option<u64>) -> Result<(), String>,
) -> Result<(ResponseMeta, u64, String), HttpError> {
    let (meta, content_length, mut reader) = send_request(
        agent,
        Method::Get,
        url,
        user_agent,
        headers,
        None,
        None,
        cancel,
    )?;

    if !(200..300).contains(&meta.status) {
        return Ok((meta, 0, String::new()));
    }
    if content_length.is_some_and(|len| len > max_bytes) {
        return Err(HttpError::Transport(
            "Response exceeds the size limit".into(),
        ));
    }

    let mut received: u64 = 0;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 128 * 1024];
    loop {
        if cancel.is_some_and(|c| c.load(Ordering::Relaxed)) {
            return Err(HttpError::Cancelled);
        }
        let n = reader.read(&mut buf).map_err(|err| {
            if let Some(ue) = err.get_ref().and_then(|e| e.downcast_ref::<ureq::Error>())
                && is_cancelled(ue)
            {
                return HttpError::Cancelled;
            }
            HttpError::Transport(err.to_string())
        })?;
        if n == 0 {
            break;
        }
        let next_total = received.saturating_add(n as u64);
        if next_total > max_bytes {
            return Err(HttpError::Transport(
                "Response exceeds the size limit".into(),
            ));
        }
        sink.write_all(&buf[..n])
            .map_err(|e| HttpError::Transport(e.to_string()))?;
        hasher.update(&buf[..n]);
        received = next_total;
        on_chunk(received, content_length).map_err(|msg| {
            if cancel.is_some_and(|c| c.load(Ordering::Relaxed)) {
                HttpError::Cancelled
            } else {
                HttpError::Transport(msg)
            }
        })?;
    }
    sink.flush()
        .map_err(|e| HttpError::Transport(e.to_string()))?;
    let sha256 = format!("{:x}", hasher.finalize());
    Ok((meta, received, sha256))
}

#[derive(Debug, Clone)]
pub struct RangeProbeResult {
    pub status: u16,
    pub location: Option<String>,
    pub content_length: Option<u64>,
    pub total_length: Option<u64>,
    pub accept_ranges: bool,
    pub bytes_read: u64,
    pub elapsed: Duration,
}

/// Parses the total object size from an HTTP `Content-Range` header (e.g. `bytes 0-1023/2048`).
pub fn parse_content_range_total(header: &str) -> Option<u64> {
    let (_, rest) = header.trim().split_once(' ')?;
    let (_, total_part) = rest.trim().split_once('/')?;
    let total_str = total_part.trim();
    if total_str == "*" {
        return None;
    }
    total_str.parse::<u64>().ok()
}

/// Probes an HTTP endpoint with a bounded `Range` request to measure throughput
/// and detect HTTP `206` byte-range support.
pub fn fetch_range_probe(
    agent: &Agent,
    url: &Url,
    user_agent: &str,
    probe_bytes: u64,
    cancel: Option<&AtomicBool>,
) -> Result<RangeProbeResult, HttpError> {
    if cancel.is_some_and(|c| c.load(Ordering::Relaxed)) {
        return Err(HttpError::Cancelled);
    }
    let started = Instant::now();
    let range_end = probe_bytes.saturating_sub(1);
    let range_header = format!("bytes=0-{range_end}");
    let response = agent
        .get(url.as_str())
        .header("User-Agent", user_agent)
        .header("Range", &range_header)
        .call()
        .map_err(|err| {
            if is_cancelled(&err) {
                HttpError::Cancelled
            } else {
                HttpError::Transport(err.to_string())
            }
        })?;

    if cancel.is_some_and(|c| c.load(Ordering::Relaxed)) {
        return Err(HttpError::Cancelled);
    }

    let status = response.status().as_u16();
    let location = response
        .headers()
        .get("location")
        .and_then(|v| v.to_str().ok())
        .map(str::to_owned);
    let content_length = response
        .headers()
        .get("content-length")
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.trim().parse::<u64>().ok());
    let content_range_total = response
        .headers()
        .get("content-range")
        .and_then(|v| v.to_str().ok())
        .and_then(parse_content_range_total);
    let accept_ranges_header = response
        .headers()
        .get("accept-ranges")
        .and_then(|v| v.to_str().ok())
        .is_some_and(|s| s.trim().eq_ignore_ascii_case("bytes"));

    if !(200..300).contains(&status) {
        return Ok(RangeProbeResult {
            status,
            location,
            content_length,
            total_length: content_range_total,
            accept_ranges: false,
            bytes_read: 0,
            elapsed: started.elapsed(),
        });
    }

    let mut reader = response.into_body().into_reader();
    let mut buf = [0u8; 64 * 1024];
    let mut bytes_read: u64 = 0;
    while bytes_read < probe_bytes {
        if cancel.is_some_and(|c| c.load(Ordering::Relaxed)) {
            return Err(HttpError::Cancelled);
        }
        let max_read = ((probe_bytes - bytes_read) as usize).min(buf.len());
        let n = reader.read(&mut buf[..max_read]).map_err(|err| {
            if let Some(ue) = err.get_ref().and_then(|e| e.downcast_ref::<ureq::Error>())
                && is_cancelled(ue)
            {
                return HttpError::Cancelled;
            }
            HttpError::Transport(err.to_string())
        })?;
        if n == 0 {
            break;
        }
        bytes_read = bytes_read.saturating_add(n as u64);
    }

    let total_length = if status == 206 {
        content_range_total
    } else {
        content_length
    };
    let accept_ranges = (status == 206 && content_range_total.is_some()) || accept_ranges_header;

    Ok(RangeProbeResult {
        status,
        location,
        content_length,
        total_length,
        accept_ranges,
        bytes_read,
        elapsed: started.elapsed(),
    })
}

/// Parses a Windows WinINET `ProxyServer` registry value into a proxy URI.
pub fn parse_windows_proxy_server(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let with_scheme = |value: &str, default_scheme: &str| -> Option<String> {
        let candidate = value.trim();
        if candidate.is_empty() {
            return None;
        }
        if candidate.contains("://") {
            Some(candidate.to_owned())
        } else {
            Some(format!("{default_scheme}://{candidate}"))
        }
    };

    if trimmed.contains('=') {
        let mut https_proxy = None;
        let mut http_proxy = None;
        let mut socks_proxy = None;
        let mut first_proxy = None;
        for entry in trimmed.split(';').map(str::trim).filter(|s| !s.is_empty()) {
            let Some((scheme, target)) = entry.split_once('=') else {
                continue;
            };
            let scheme = scheme.trim().to_ascii_lowercase();
            let target = target.trim();
            if target.is_empty() {
                continue;
            }
            match scheme.as_str() {
                "https" if https_proxy.is_none() => {
                    https_proxy = with_scheme(target, "http");
                }
                "http" if http_proxy.is_none() => {
                    http_proxy = with_scheme(target, "http");
                }
                "socks" | "socks5" | "socks4" if socks_proxy.is_none() => {
                    socks_proxy = with_scheme(target, "socks5");
                }
                _ => {}
            }
            if first_proxy.is_none() {
                first_proxy = with_scheme(target, "http");
            }
        }
        https_proxy.or(http_proxy).or(socks_proxy).or(first_proxy)
    } else {
        with_scheme(trimmed, "http")
    }
}

fn detect_system_proxy() -> Option<ureq::Proxy> {
    #[cfg(target_os = "windows")]
    {
        let uri = windows_proxy::read_wininet_proxy()?;
        ureq::Proxy::new(&uri).ok()
    }
    #[cfg(not(target_os = "windows"))]
    {
        None
    }
}

#[cfg(target_os = "windows")]
mod windows_proxy {
    use super::parse_windows_proxy_server;
    use std::ffi::OsString;
    use std::os::windows::ffi::{OsStrExt, OsStringExt};

    const HKEY_CURRENT_USER: isize = 0x8000_0001_u32 as i32 as isize;
    const RRF_RT_REG_SZ: u32 = 0x0000_0002;
    const RRF_RT_REG_DWORD: u32 = 0x0000_0010;
    const ERROR_SUCCESS: i32 = 0;

    #[link(name = "advapi32")]
    unsafe extern "system" {
        fn RegGetValueW(
            hkey: isize,
            lp_sub_key: *const u16,
            lp_value: *const u16,
            dw_flags: u32,
            pdw_type: *mut u32,
            pv_data: *mut core::ffi::c_void,
            pcb_data: *mut u32,
        ) -> i32;
    }

    fn to_wide(value: &str) -> Vec<u16> {
        OsString::from(value)
            .encode_wide()
            .chain(std::iter::once(0))
            .collect()
    }

    pub(super) fn read_wininet_proxy() -> Option<String> {
        let subkey = to_wide(r"Software\Microsoft\Windows\CurrentVersion\Internet Settings");
        let enable_name = to_wide("ProxyEnable");
        let mut enabled: u32 = 0;
        let mut enabled_len: u32 = std::mem::size_of::<u32>() as u32;
        // SAFETY: `subkey` and `enable_name` are NUL-terminated UTF-16 buffers,
        // and `enabled` points to a valid 4-byte output buffer whose size is `enabled_len`.
        let status = unsafe {
            RegGetValueW(
                HKEY_CURRENT_USER,
                subkey.as_ptr(),
                enable_name.as_ptr(),
                RRF_RT_REG_DWORD,
                std::ptr::null_mut(),
                (&raw mut enabled).cast(),
                &raw mut enabled_len,
            )
        };
        if status != ERROR_SUCCESS || enabled == 0 {
            return None;
        }

        let server_name = to_wide("ProxyServer");
        let mut byte_len: u32 = 0;
        // SAFETY: Querying required buffer length with a null output pointer.
        let size_status = unsafe {
            RegGetValueW(
                HKEY_CURRENT_USER,
                subkey.as_ptr(),
                server_name.as_ptr(),
                RRF_RT_REG_SZ,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                &raw mut byte_len,
            )
        };
        if size_status != ERROR_SUCCESS || byte_len == 0 || byte_len > 8192 {
            return None;
        }

        let wchar_len = (byte_len as usize).div_ceil(2);
        let mut buf = vec![0u16; wchar_len];
        // SAFETY: `buf` has capacity for at least `byte_len` bytes and receives a UTF-16 string.
        let read_status = unsafe {
            RegGetValueW(
                HKEY_CURRENT_USER,
                subkey.as_ptr(),
                server_name.as_ptr(),
                RRF_RT_REG_SZ,
                std::ptr::null_mut(),
                buf.as_mut_ptr().cast(),
                &raw mut byte_len,
            )
        };
        if read_status != ERROR_SUCCESS {
            return None;
        }
        let used_wchars = (byte_len as usize / 2).min(buf.len());
        let end = buf[..used_wchars]
            .iter()
            .position(|&c| c == 0)
            .unwrap_or(used_wchars);
        let raw = OsString::from_wide(&buf[..end])
            .to_string_lossy()
            .into_owned();
        parse_windows_proxy_server(&raw)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_windows_proxy_server_formats() {
        assert_eq!(parse_windows_proxy_server(""), None);
        assert_eq!(parse_windows_proxy_server("   "), None);
        assert_eq!(
            parse_windows_proxy_server("127.0.0.1:7890"),
            Some("http://127.0.0.1:7890".to_owned())
        );
        assert_eq!(
            parse_windows_proxy_server("http://127.0.0.1:7890"),
            Some("http://127.0.0.1:7890".to_owned())
        );
        assert_eq!(
            parse_windows_proxy_server(
                "http=127.0.0.1:7890;https=127.0.0.1:7891;socks=127.0.0.1:7892"
            ),
            Some("http://127.0.0.1:7891".to_owned())
        );
        assert_eq!(
            parse_windows_proxy_server("http=127.0.0.1:7890;ftp=127.0.0.1:7893"),
            Some("http://127.0.0.1:7890".to_owned())
        );
        assert_eq!(
            parse_windows_proxy_server("socks=127.0.0.1:7892"),
            Some("socks5://127.0.0.1:7892".to_owned())
        );
    }

    #[test]
    fn parses_content_range_totals() {
        assert_eq!(
            parse_content_range_total("bytes 0-131071/16075519"),
            Some(16_075_519)
        );
        assert_eq!(parse_content_range_total("bytes 100-199/*"), None);
        assert_eq!(parse_content_range_total("invalid"), None);
    }
}
