# Reddit Image Posts: Arctic Shift Archive or Official OAuth

Plugin ID: `org.wallpaper.source.reddit`. Status: `experimental`.

Without credentials, the plugin connects to **Arctic Shift**, an independent third-party Reddit archive. It is not the official Reddit Data API and exposes chronological `new` listings only (`hot`/`top` rankings and top-period filters require official OAuth credentials and are reported clearly if selected without them). Use one subreddit or author per archive content definition, or add multiple content definitions inside a single Reddit instance.

Arctic Shift is an independent community-operated archive that can lag or experience temporary downtime; when unreachable, Still surfaces the archive outage without falling back to unrelated hosts or misreporting missing credentials. See the [Arctic Shift API documentation](https://github.com/ArthurHeitmann/arctic_shift/blob/master/api/README.md) and [status page](https://status.arctic-shift.photon-reddit.com/).

Archive pagination freezes the window boundary and preserves an internal offset so small UI page sizes consume every eligible post from a fetched 100-post window without losing items or reshuffling chronological order (`reddit.provider = arctic_shift`). Because the upstream timestamp API seeks by timestamp rather than post ID, very dense bursts sharing an identical second cannot page arbitrarily deep within that second.

For an **approved official Reddit API application**, enter your client ID and secret (or existing access token) in instance settings. Official OAuth enables `new`, `hot`, `top`, period filters, and combined multi-subreddit listings; credentials are isolated per instance and sent only to official Reddit API hosts.

Both modes retain author and post permalinks, prefer direct full-resolution image URLs from allowed image hosts, filter removed/NSFW posts according to settings, and select the first supported image in multi-image galleries.

References: [Reddit API Access](https://support.reddithelp.com/hc/en-us/articles/14945211791892-Reddit-API-Access) · [Reddit Application-Only OAuth](https://github.com/reddit-archive/reddit/wiki/OAuth2#application-only-oauth)
