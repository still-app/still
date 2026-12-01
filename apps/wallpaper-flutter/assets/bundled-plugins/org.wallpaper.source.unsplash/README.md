# Unsplash

Plugin ID: `org.wallpaper.source.unsplash`.

Fetches curated high-resolution photography from the official Unsplash API (`api.unsplash.com`):

- **Out of the box (no key needed):** Starts fetching curated photography immediately, defaulting to the landscape `wallpapers` topic. Full-resolution images download directly from `images.unsplash.com`.
- **Optional personal Access Key:** Create your own key at [Unsplash Developer Applications](https://unsplash.com/oauth/applications) and enter it in source settings to talk directly to `https://api.unsplash.com` with your personal rate limit. Personal credentials stay locally on your device and are never sent to Still servers. See [Source Credentials Guide](https://still.numolen.com/docs/guides/source-credentials/#unsplash).

Supported modes:

- **Topic** (`topic`, default `wallpapers`)
- **Latest** (`latest`)
- **Random** (`random`)
- **Search** (`search`)
- **Collection** (`collection`)
- **Photographer** (`user`)

Also accepts Unsplash page URLs (`https://unsplash.com/t/...`, `https://unsplash.com/collections/...`, `https://unsplash.com/@...`, `https://unsplash.com/s/photos/...`).

Compliance:

- Photographer attribution and Unsplash links include `?utm_source=Still&utm_medium=referral`.
- Watermarked Unsplash+ (`plus.unsplash.com`) URLs are excluded.
- Applying a wallpaper triggers the typed Unsplash `download_location` event.
