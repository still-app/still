# Still Distributed Publisher & Relay Feed Protocol (`still-feed/v1`)

Still supports publisher-driven, volunteer-hosted, and peer-shared wallpaper distribution without centralizing traffic or weakening client integrity verification.

## 1. Publisher & Relay Feed Formats

Custom HTTPS feeds configured in the **MediaRSS** source plugin (`org.wallpaper.source.mediarss`, `feed_url`) support all three open syndication formats over HTTPS:

1. **`still-feed/v1` JSON** (`Content-Type: application/json`)
   ```json
   {
     "schema_version": 1,
     "title": "Community Landscapes",
     "feed_url": "https://relay.example.org/feeds/landscapes.json",
     "next_cursor": "https://relay.example.org/feeds/landscapes.json?cursor=2",
     "items": [
       {
         "id": "alpine-001",
         "title": "Dawn Ridge",
         "description": "High-altitude crest at sunrise",
         "page_url": "https://example.org/wallpapers/alpine-001",
         "author": { "name": "Alice", "url": "https://example.org/alice" },
         "license": { "name": "CC BY 4.0", "url": "https://creativecommons.org/licenses/by/4.0/" },
         "attribution": "Photo by Alice",
         "published_at": "2026-12-03T08:00:00Z",
         "tags": ["landscape", "mountain"],
         "content_rating": "safe",
         "variants": [
           {
             "url": "https://cdn.example.org/alpine-4k.jpg",
             "width": 3840,
             "height": 2160,
             "mime_type": "image/jpeg",
             "file_size": 3100000,
             "sha256": "<64-char hex>"
           },
           {
             "url": "https://cdn.example.org/alpine-1080.jpg",
             "width": 1920,
             "height": 1080,
             "mime_type": "image/jpeg"
           }
         ]
       }
     ]
   }
   ```
2. **JSON Feed 1.1** (`version: "https://jsonfeed.org/version/1.1"`) — compatible with RSSHub and modern static site generators (`image`, `banner_image`, `attachments`, `tags`, `authors`, `next_url`).
3. **MediaRSS / Atom XML** — supports RSS 2.0 `<item>`, Atom `<entry>`, `<media:content>`, `<media:thumbnail>`, `<enclosure>`, `<category>`, and `<atom:link rel="next">`.

## 2. Volunteer Caching Relay Model (Folo / RSSHub Style)

- Any volunteer or community maintainer can host a lightweight static or dynamic HTTPS endpoint that polls upstream sources once and publishes a normalized `still-feed/v1`, JSON Feed 1.1, or MediaRSS XML feed.
- Still enforces strict origin pinning via `NetworkScope::ConfiguredUrl { config_key: "feed_url" }`: pagination cursors (`next_cursor` / `next_url` / `rel="next"`) must stay on the same HTTPS host and port as the subscribed feed.
- Media URLs may point to volunteer CDNs, object storage, or immutable content-addressed mirrors; `sha256` digests in `variants[].sha256` are verified by the Rust host after download, and preview vs. original separation keeps gallery browsing fast while upgrading to full resolution on apply.

## 3. Peer-to-Peer Cache Hydration Between User Devices

When two devices under the same Still account share a subscribed online source instance or plugin, they can exchange verified cached source manifests (`POST /v2/lan/feed/manifest`) and stream content-addressed images (`GET /v2/lan/blobs/{sha256}`) over mTLS 1.3 LAN before querying upstream APIs, preserving full source attribution and deduplication.
