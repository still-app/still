//! Shared blocking HTTP client over `ureq 3.3` with cooperative cancellation
//! and host-to-address pinning, eliminating async runtime and HTTP stack bloat.

use std::fmt;
use std::io::Read;
use std::net::SocketAddr;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use ureq::Agent;
use ureq::config::Config;
use ureq::http::Uri;
use ureq::unversioned::resolver::{DefaultResolver, ResolvedSocketAddrs, Resolver};
use ureq::unversioned::transport::{
    Buffers, ConnectProxyConnector, ConnectionDetails, Connector, NextTimeout, RustlsConnector,
    TcpConnector, Transport,
};
use url::Url;

const CANCEL_POLL_INTERVAL: Duration = Duration::from_millis(50);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Method {
    Get,
    Post,
}

#[derive(Debug)]
pub(crate) struct CancelledError;

impl fmt::Display for CancelledError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("operation cancelled")
    }
}

impl std::error::Error for CancelledError {}

#[derive(Debug)]
struct CancellableTcpConnector {
    inner: TcpConnector,
    cancel: Option<Arc<AtomicBool>>,
}

impl<In: Transport> Connector<In> for CancellableTcpConnector {
    type Out = CancellableTransport<<TcpConnector as Connector<In>>::Out>;

    fn connect(
        &self,
        details: &ConnectionDetails,
        chained: Option<In>,
    ) -> Result<Option<Self::Out>, ureq::Error> {
        if self
            .cancel
            .as_ref()
            .is_some_and(|c| c.load(Ordering::Relaxed))
        {
            return Err(ureq::Error::Other(Box::new(CancelledError)));
        }
        Ok(self
            .inner
            .connect(details, chained)?
            .map(|inner| CancellableTransport {
                inner,
                cancel: self.cancel.clone(),
            }))
    }
}

#[derive(Debug)]
struct CancellableTransport<T: Transport> {
    inner: T,
    cancel: Option<Arc<AtomicBool>>,
}

impl<T: Transport> Transport for CancellableTransport<T> {
    fn buffers(&mut self) -> &mut dyn Buffers {
        self.inner.buffers()
    }

    fn transmit_output(&mut self, amount: usize, timeout: NextTimeout) -> Result<(), ureq::Error> {
        if self
            .cancel
            .as_ref()
            .is_some_and(|c| c.load(Ordering::Relaxed))
        {
            return Err(ureq::Error::Other(Box::new(CancelledError)));
        }
        self.inner.transmit_output(amount, timeout)
    }

    fn await_input(&mut self, timeout: NextTimeout) -> Result<bool, ureq::Error> {
        let Some(cancel) = self.cancel.as_ref() else {
            return self.inner.await_input(timeout);
        };
        let deadline = timeout.not_zero().map(|d| Instant::now() + *d);
        loop {
            if cancel.load(Ordering::Relaxed) {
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
                    if cancel.load(Ordering::Relaxed) {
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

pub(crate) struct ResponseMeta {
    pub status: u16,
    pub location: Option<String>,
}

pub(crate) enum HttpError {
    Cancelled,
    Transport(String),
}

pub(crate) fn is_cancelled(error: &ureq::Error) -> bool {
    matches!(error, ureq::Error::Other(inner) if inner.downcast_ref::<CancelledError>().is_some())
}

pub(crate) fn build_agent(
    connect_timeout: Duration,
    total_timeout: Duration,
    use_proxy: bool,
    pinned: Option<(&str, Vec<SocketAddr>)>,
    cancel: Option<Arc<AtomicBool>>,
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
    }
    let config = cfg.build();
    let connector = ()
        .chain(CancellableTcpConnector {
            inner: TcpConnector::default(),
            cancel,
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

#[allow(clippy::too_many_arguments)]
pub(crate) fn send_and_read(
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

    if !(200..300).contains(&status) {
        return Ok((meta, Vec::new()));
    }
    if content_length.is_some_and(|len| len > max_bytes as u64) {
        return Err(HttpError::Transport(
            "Response exceeds the size limit".into(),
        ));
    }

    let mut reader = response.into_body().into_reader();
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
