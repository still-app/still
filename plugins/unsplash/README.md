# Unsplash

Plugin ID: `org.wallpaper.source.unsplash`.

Unsplash is disabled by default. To enable it, enter your own Unsplash Developer Access Key to connect via the official Unsplash API (`api.unsplash.com`):

- **Personal Access Key (required when enabled):** Create your own developer application at [Unsplash Developer Applications](https://unsplash.com/oauth/applications) and enter the Access Key in source settings to connect directly to `https://api.unsplash.com` with your personal rate limit (50 requests/hour on Demo apps). Personal credentials stay locally on your device and are never sent to Still servers. Full-resolution images download directly from `images.unsplash.com`. See [Source Credentials Guide](https://still.numolen.com/docs/guides/source-credentials/#unsplash).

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
