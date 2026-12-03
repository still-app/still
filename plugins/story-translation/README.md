# Still Story Translation

Optional API 1.7 text-processor plugin (`org.wallpaper.processor.story-translation`), disabled by default. Configure under **Settings → Story translation**, select an OpenAI-compatible model endpoint, verify its model list, choose a model, and enable automatic translation. Existing artwork stories update in the detail panel with an instant Original / Translation toggle; missing stories stay blank rather than being fabricated.

## Model Services

- **This computer**: Connects only to a running OpenAI-compatible HTTP(S) server on loopback (`127.0.0.1`, `::1`, or `localhost`), such as LM Studio, `llama.cpp` server, or Ollama's OpenAI compatibility endpoint. Still never installs models, enables proxies, or silently falls back to cloud endpoints under this option.
- **API**: Connects to an explicit LAN (private IP HTTP opt-in) or remote HTTPS OpenAI-compatible service. Optional API keys live in Still's private plugin credentials, travel only in the `Authorization: Bearer` header, and never appear in inspection output or translation caches.

Set the base URL including the API prefix (for example `http://127.0.0.1:1234/v1`). Connection checks call `GET models` without sending story text; translations call non-streaming `POST chat/completions` at temperature `0` with an `8192`-token ceiling. Only complete, non-empty plain-text responses are cached; truncated or refused replies retain the original text.

## Security & Task Boundaries

- Runs inside Still's zero-WASI `wasm32-unknown-unknown` sandbox (`text_processor`, `translate` operation, `openai_chat` transport) with zero access to files, secrets, sockets, or processes.
- Selection changes are debounced and cancel in-flight requests cleanly; disabling the plugin drains active tasks immediately.
- Translations are stored as disposable JSON under `cache/thumbnails/story-translations` keyed by source content, source/target language, verified Wasm SHA-256, plugin version, connection settings, and credential revision. Inputs are bounded to `32 KiB` and outputs to `96 KiB`.

## Protocol References

- [LM Studio OpenAI Compatibility](https://lmstudio.ai/docs/developer/openai-compat)
- [`llama.cpp` Server](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md)
- [Ollama OpenAI Compatibility](https://docs.ollama.com/api/openai-compatibility)
