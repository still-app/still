//! OpenAI-compatible chat transport. Local service is an explicit execution
//! location, with loopback-only, proxy-free connections and no cloud fallback.
use super::{Configuration, Execution};
use reqwest::{Client, Method, redirect::Policy};
use serde_json::{Value, json};
use std::{
    sync::{
        OnceLock,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};
use url::{Host, Url};

fn shared_runtime() -> Result<&'static tokio::runtime::Runtime, String> {
    static RUNTIME: OnceLock<Result<tokio::runtime::Runtime, String>> = OnceLock::new();
    RUNTIME
        .get_or_init(|| {
            tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .enable_all()
                .thread_name("still-translate-http")
                .build()
                .map_err(|e| e.to_string())
        })
        .as_ref()
        .map_err(Clone::clone)
}

fn base_client_builder() -> reqwest::ClientBuilder {
    Client::builder()
        .redirect(Policy::none())
        .connect_timeout(Duration::from_secs(10))
        .timeout(Duration::from_secs(180))
        .user_agent("Still/0.1 story-translation")
}

fn shared_api_client() -> Result<&'static Client, String> {
    static CLIENT: OnceLock<Result<Client, String>> = OnceLock::new();
    CLIENT
        .get_or_init(|| {
            base_client_builder()
                .build()
                .map_err(|_| "Cannot initialize translation connection".into())
        })
        .as_ref()
        .map_err(Clone::clone)
}

fn shared_local_client() -> Result<&'static Client, String> {
    static CLIENT: OnceLock<Result<Client, String>> = OnceLock::new();
    CLIENT
        .get_or_init(|| {
            base_client_builder()
                .no_proxy()
                .build()
                .map_err(|_| "Cannot initialize translation connection".into())
        })
        .as_ref()
        .map_err(Clone::clone)
}

pub(super) const RESPONSE_LIMIT: usize = 512 * 1024;
pub(super) fn endpoint(config: &Configuration) -> Result<Url, String> {
    let mut url = Url::parse(&config.endpoint)
        .map_err(|_| "Enter a complete HTTP(S) model service address")?;
    if !matches!(url.scheme(), "http" | "https")
        || url.host_str().is_none()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Err("Model service address must be HTTP(S), without embedded credentials, query or fragment".into());
    }
    let loopback = match url.host() {
        Some(Host::Ipv4(ip)) => ip.is_loopback(),
        Some(Host::Ipv6(ip)) => ip.is_loopback(),
        Some(Host::Domain(host)) => host.eq_ignore_ascii_case("localhost"),
        _ => false,
    };
    if config.execution == Execution::LocalService && !loopback {
        return Err("Local service mode requires a loopback address; choose API mode for a LAN or remote service".into());
    }
    if config.execution == Execution::Api && url.scheme() == "http" && !loopback {
        let lan = match url.host() {
            Some(Host::Ipv4(ip)) => ip.is_private(),
            Some(Host::Ipv6(ip)) => ip.is_unique_local(),
            _ => false,
        };
        if !lan {
            return Err(
                "Remote model services require HTTPS; LAN HTTP requires an explicit private IP"
                    .into(),
            );
        }
    }
    if !url.path().ends_with('/') {
        url.set_path(&format!("{}/", url.path()));
    }
    Ok(url)
}
pub(super) fn check(cancel: &AtomicBool) -> Result<(), String> {
    if cancel.load(Ordering::Relaxed) {
        Err("Story translation cancelled".into())
    } else {
        Ok(())
    }
}
fn call(
    config: &Configuration,
    secret: Option<&str>,
    path: &str,
    body: Option<Value>,
    cancel: &AtomicBool,
) -> Result<Value, String> {
    let base = endpoint(config)?;
    check(cancel)?;
    let runtime = shared_runtime()?;
    runtime.block_on(async {
        let operation = async {
            let pinned_client;
            let client = if config.execution == Execution::LocalService {
                // Pin localhost instead of trusting mutable resolver mappings.
                if base.host_str() == Some("localhost") {
                    let port = base.port_or_known_default().unwrap_or(80);
                    pinned_client = base_client_builder()
                        .no_proxy()
                        .resolve_to_addrs(
                            "localhost",
                            &[
                                std::net::SocketAddr::from(([127, 0, 0, 1], port)),
                                std::net::SocketAddr::from(([0, 0, 0, 0, 0, 0, 0, 1], port)),
                            ],
                        )
                        .build()
                        .map_err(|_| "Cannot initialize translation connection")?;
                    &pinned_client
                } else {
                    shared_local_client()?
                }
            } else {
                shared_api_client()?
            };
            let mut request = client.request(
                if body.is_some() {
                    Method::POST
                } else {
                    Method::GET
                },
                base.join(path)
                    .map_err(|_| "Invalid translation API path")?,
            );
            if let Some(secret) = secret.filter(|s| !s.is_empty()) {
                request = request.bearer_auth(secret);
            }
            if let Some(body) = body {
                request = request.json(&body);
            }
            let mut response = request.send().await.map_err(
                |_| "Translation service connection failed; check its address and model service",
            )?;
            if !response.status().is_success() {
                return Err(format!(
                    "Translation service returned HTTP {}",
                    response.status().as_u16()
                ));
            }
            if response
                .content_length()
                .is_some_and(|v| v > RESPONSE_LIMIT as u64)
            {
                return Err("Translation response exceeds 512 KiB".into());
            }
            let mut bytes = Vec::new();
            while let Some(chunk) = response
                .chunk()
                .await
                .map_err(|_| "Translation response was interrupted")?
            {
                if bytes.len().saturating_add(chunk.len()) > RESPONSE_LIMIT {
                    return Err("Translation response exceeds 512 KiB".into());
                }
                bytes.extend_from_slice(&chunk);
            }
            serde_json::from_slice(&bytes)
                .map_err(|_| "Translation service returned invalid JSON".into())
        };
        tokio::pin!(operation);
        loop {
            tokio::select! {
                value = &mut operation => {
                    check(cancel)?;
                    return value;
                }
                _ = tokio::time::sleep(Duration::from_millis(50)) => check(cancel)?,
            }
        }
    })
}
pub(super) fn probe(
    config: &Configuration,
    secret: Option<&str>,
    cancel: &AtomicBool,
) -> Result<Value, String> {
    let response = call(config, secret, "models", None, cancel)?;
    let data = response["data"]
        .as_array()
        .ok_or("Translation service did not return an OpenAI model list")?;
    let models: Vec<_> = data
        .iter()
        .filter_map(|value| value["id"].as_str())
        .filter(|value| !value.is_empty() && value.len() <= 200)
        .take(128)
        .collect();
    Ok(
        json!({"protocol":"openai_chat","models":models,"selected_model_available":models.contains(&config.model.as_str()),"execution":config.execution}),
    )
}
pub(super) fn translate(
    config: &Configuration,
    secret: Option<&str>,
    system: &str,
    user: &str,
    cancel: &AtomicBool,
) -> Result<String, String> {
    let response = call(
        config,
        secret,
        "chat/completions",
        Some(json!({
            "model":config.model,"temperature":0,"stream":false,"max_tokens":8192,
            "messages":[{"role":"system","content":system},{"role":"user","content":user}]
        })),
        cancel,
    )?;
    let choice = &response["choices"][0];
    if choice["finish_reason"]
        .as_str()
        .is_some_and(|reason| reason != "stop")
    {
        return Err(
            "Translation service did not complete the text; partial results were discarded".into(),
        );
    }
    let text = choice["message"]["content"]
        .as_str()
        .map(str::trim)
        .filter(|v| !v.is_empty())
        .ok_or("Translation service returned no plain translated text")?;
    if text.len() > 96 * 1024 {
        return Err("Translated text exceeds 96 KiB".into());
    }
    Ok(text.into())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn local_execution_cannot_be_relabelled_remote_or_follow_secret_urls() {
        let mut config = Configuration {
            execution: Execution::LocalService,
            endpoint: "http://127.0.0.1:1234/v1".into(),
            model: "model".into(),
        };
        assert_eq!(
            endpoint(&config).unwrap().as_str(),
            "http://127.0.0.1:1234/v1/"
        );
        config.endpoint = "https://cloud.example/v1".into();
        assert!(endpoint(&config).is_err());
        config.execution = Execution::Api;
        assert!(endpoint(&config).is_ok());
        config.endpoint = "http://192.168.1.3/v1".into();
        assert!(endpoint(&config).is_ok());
        config.endpoint = "http://cloud.example/v1".into();
        assert!(endpoint(&config).is_err());
        config.endpoint = "https://user:key@cloud.example/v1".into();
        assert!(endpoint(&config).is_err());
    }
}
#[cfg(test)]
mod transport_tests {
    use super::*;
    use std::{
        io::{Read, Write},
        net::TcpListener,
        sync::{Arc, mpsc},
        thread,
    };
    fn fixture(
        body: Value,
        delay: Duration,
    ) -> (
        Configuration,
        mpsc::Receiver<String>,
        thread::JoinHandle<()>,
    ) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let config = Configuration {
            execution: Execution::LocalService,
            endpoint: format!("http://{}/v1", listener.local_addr().unwrap()),
            model: "fixture-only-model".into(),
        };
        let (send, received) = mpsc::channel();
        let worker = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(5)))
                .unwrap();
            let mut bytes = Vec::new();
            let mut buffer = [0u8; 4096];
            loop {
                let count = stream.read(&mut buffer).unwrap();
                if count == 0 {
                    break;
                }
                bytes.extend_from_slice(&buffer[..count]);
                assert!(bytes.len() < 128 * 1024);
                if let Some(end) = bytes.windows(4).position(|v| v == b"\r\n\r\n") {
                    let headers = String::from_utf8_lossy(&bytes[..end]);
                    let length = headers
                        .lines()
                        .find_map(|line| {
                            line.to_ascii_lowercase()
                                .strip_prefix("content-length:")
                                .and_then(|v| v.trim().parse::<usize>().ok())
                        })
                        .unwrap_or(0);
                    if bytes.len() >= end + 4 + length {
                        break;
                    }
                }
            }
            let _ = send.send(String::from_utf8(bytes).unwrap());
            thread::sleep(delay);
            let body = body.to_string();
            let response = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                body.len(),
                body
            );
            let _ = stream.write_all(response.as_bytes());
        });
        (config, received, worker)
    }
    #[test]
    fn request_transmits_only_plain_story_plan_and_credential_header_and_rejects_truncation() {
        let (config, received, worker) = fixture(
            json!({"choices":[{"finish_reason":"stop","message":{"content":"Une chapelle © Jane"}}]}),
            Duration::ZERO,
        );
        let text = translate(
            &config,
            Some("fixture-secret"),
            "Translate faithfully",
            "A chapel © Jane",
            &AtomicBool::new(false),
        )
        .unwrap();
        assert_eq!(text, "Une chapelle © Jane");
        let sent = received.recv().unwrap();
        assert!(sent.starts_with("POST /v1/chat/completions"));
        assert!(
            sent.to_ascii_lowercase()
                .contains("authorization: bearer fixture-secret")
        );
        let body: Value = serde_json::from_str(sent.split_once("\r\n\r\n").unwrap().1).unwrap();
        assert_eq!(body["messages"][1]["content"], "A chapel © Jane");
        assert_eq!(body["model"], "fixture-only-model");
        assert_eq!(body["stream"], false);
        assert!(!body.to_string().contains("fixture-secret"));
        worker.join().unwrap();
        let (config, _, worker) = fixture(
            json!({"choices":[{"finish_reason":"length","message":{"content":"partial"}}]}),
            Duration::ZERO,
        );
        assert!(
            translate(
                &config,
                None,
                "Translate",
                "source",
                &AtomicBool::new(false)
            )
            .unwrap_err()
            .contains("partial")
        );
        worker.join().unwrap();
    }
    #[test]
    fn cancel_drops_connection_without_remote_interrupt_or_partial_result() {
        let (config, received, worker) = fixture(
            json!({"choices":[{"finish_reason":"stop","message":{"content":"too late"}}]}),
            Duration::from_millis(500),
        );
        let cancelled = Arc::new(AtomicBool::new(false));
        let flag = cancelled.clone();
        let trigger = thread::spawn(move || {
            received.recv().unwrap();
            flag.store(true, Ordering::Relaxed);
        });
        let start = std::time::Instant::now();
        assert!(
            translate(&config, None, "Translate", "fixture source", &cancelled)
                .unwrap_err()
                .contains("cancelled")
        );
        assert!(start.elapsed() < Duration::from_millis(450));
        trigger.join().unwrap();
        worker.join().unwrap();
    }
}
