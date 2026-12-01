# Reddit image posts: independent archive or official OAuth

Plugin ID: `org.wallpaper.source.reddit`. Status: experimental.

Without credentials the plugin connects to **Arctic Shift**, an independent
Reddit archive. It is not the official Reddit API and does not demonstrate
Reddit Data API approval. The archive can lag or be unavailable; it provides
chronological `new` listings, not official `hot`/`top` rankings or top-period
filters. Unsupported sorting is reported before fetching. Use one subreddit or
author per archive content definition; add more independent definitions as needed.

The [upstream API documentation](https://github.com/ArthurHeitmann/arctic_shift/blob/master/api/README.md)
declares its service URL and chronological sort. On 2026-11-26 that actual URL
returned HTTP 530 with Cloudflare Tunnel Error 1033. The plugin reports a temporary
archive outage, preserves its provider identity, and does not replace it with an
unrelated host or label this as missing credentials. Live archive image downloads
remain unverified while that endpoint is down. See the
[upstream status page](https://status.arctic-shift.photon-reddit.com/).

Archive pagination freezes the window boundary and retains an offset until every
eligible post in the fetched window has been delivered. A small UI page no
longer discards the rest of a 100-post response. Results preserve upstream time
order; local score ranking and seed shuffling do not override the chosen sort.
Items record `reddit.provider = arctic_shift`. The upstream timestamp-only API
cannot guarantee traversal through more than one full window of posts sharing
an identical timestamp; this is not an ID-seek API.

For an **approved official Reddit API application**, enter its client ID and
secret, or an existing access token. Application-only grants and renewal remain
supported. Official OAuth permits `new`, `hot`, and `top`; top-period filters are
sent to Reddit, and multiple subreddits can use Reddit's combined listing.
Credentials are isolated per instance and injected only into the official host.
There is no implicit switch between providers after an error.

Both connections preserve author and post links, prefer direct original images
from allowed image hosts, filter posts marked removed and NSFW according to
configuration, and retain the owner-rights notice. An archive may not reflect a
later deletion immediately. Galleries currently use the first supported image.

References: [Reddit API access](https://support.reddithelp.com/hc/en-us/articles/14945211791892-Reddit-API-Access),
[official OAuth](https://github.com/reddit-archive/reddit/wiki/OAuth2#application-only-oauth).
