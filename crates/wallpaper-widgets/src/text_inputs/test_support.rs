use std::{
    collections::BTreeMap,
    io::{Read, Write},
    net::TcpListener,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    thread::{self, JoinHandle},
    time::Duration,
};
use wallpaper_plugin_sdk::{WidgetTextEntry, WidgetTextInputDefinition};

pub fn definition() -> WidgetTextInputDefinition {
    WidgetTextInputDefinition {
        key: "texts".into(),
        label: BTreeMap::from([("en".into(), "Text sources".into())]),
        formats: ["rss", "atom", "json", "text"]
            .into_iter()
            .map(str::to_owned)
            .collect(),
        allow_remote: true,
        allow_import: true,
        max_bytes: 262_144,
        max_entries: 128,
        active_when: None,
    }
}

pub fn entry(text: &str) -> WidgetTextEntry {
    WidgetTextEntry {
        text: text.into(),
        author: None,
        source: None,
        source_url: None,
    }
}

#[derive(Clone)]
struct Reply {
    status: u16,
    body: Vec<u8>,
    length: bool,
    location: Option<String>,
}

pub struct Server {
    pub base: String,
    pub requests: Arc<AtomicUsize>,
    reply: Arc<Mutex<Reply>>,
    stopped: Arc<AtomicBool>,
    worker: Option<JoinHandle<()>>,
}

impl Server {
    pub fn new(body: &[u8]) -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let reply = Arc::new(Mutex::new(Reply {
            status: 200,
            body: body.to_vec(),
            length: true,
            location: None,
        }));
        let stopped = Arc::new(AtomicBool::new(false));
        let requests = Arc::new(AtomicUsize::new(0));
        let (thread_reply, thread_stop, thread_requests) =
            (reply.clone(), stopped.clone(), requests.clone());
        let worker = thread::spawn(move || {
            while !thread_stop.load(Ordering::SeqCst) {
                match listener.accept() {
                    Ok((mut stream, _)) => {
                        // Winsock accepts can inherit the listener's nonblocking
                        // mode. Read complete headers before replying/closing.
                        stream.set_nonblocking(false).unwrap();
                        stream
                            .set_read_timeout(Some(Duration::from_secs(1)))
                            .unwrap();
                        stream
                            .set_write_timeout(Some(Duration::from_secs(1)))
                            .unwrap();
                        let mut request = Vec::new();
                        let mut buffer = [0; 1024];
                        while request.len() < 8192 && !request.windows(4).any(|b| b == b"\r\n\r\n")
                        {
                            let Ok(n) = stream.read(&mut buffer) else {
                                break;
                            };
                            if n == 0 {
                                break;
                            }
                            request.extend_from_slice(&buffer[..n]);
                        }
                        thread_requests.fetch_add(1, Ordering::SeqCst);
                        let reply = thread_reply.lock().unwrap().clone();
                        let mut headers = format!(
                            "HTTP/1.1 {} Fixture\r\nConnection: close\r\nContent-Type: application/octet-stream\r\n",
                            reply.status
                        );
                        if reply.length {
                            headers.push_str(&format!("Content-Length: {}\r\n", reply.body.len()));
                        } else {
                            headers.push_str("Transfer-Encoding: chunked\r\n");
                        }
                        if let Some(location) = reply.location {
                            headers.push_str(&format!("Location: {location}\r\n"));
                        }
                        headers.push_str("\r\n");
                        let _ = stream.write_all(headers.as_bytes());
                        if reply.length {
                            let _ = stream.write_all(&reply.body);
                        } else {
                            let _ = write!(stream, "{:x}\r\n", reply.body.len());
                            let _ = stream.write_all(&reply.body);
                            let _ = stream.write_all(b"\r\n0\r\n\r\n");
                        }
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(3))
                    }
                    Err(e) => panic!("fixture server failed: {e}"),
                }
            }
        });
        Self {
            base,
            requests,
            reply,
            stopped,
            worker: Some(worker),
        }
    }

    pub fn respond(&self, status: u16, body: &[u8], length: bool, location: Option<&str>) {
        *self.reply.lock().unwrap() = Reply {
            status,
            body: body.to_vec(),
            length,
            location: location.map(str::to_owned),
        };
    }

    pub fn count(&self) -> usize {
        self.requests.load(Ordering::SeqCst)
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        self.stopped.store(true, Ordering::SeqCst);
        self.worker.take().unwrap().join().unwrap();
    }
}
