# Unsplash photographs: Picsum catalogue or authorized API

Plugin ID: `org.wallpaper.source.unsplash`. Status: experimental.

The default connection is **Lorem Picsum**, an independent photo catalogue whose
records link back to Unsplash. It is not `api.unsplash.com`, an Unsplash API key,
or evidence that Still has received approval for the official API.

Without a key, `latest` is a compatibility identifier for **catalogue browsing**;
it does not mean recently published Unsplash photos. `random` selects and shuffles
catalogue photos. Picsum supplies IDs, authors, dimensions, original photo links
and download URLs, but no keyword search, description/story, publication time or
content-rating filter. Search/user/collection/topic requests therefore require
the authorized official connection rather than silently returning unrelated photos.
Catalogue pagination remains stable when execution seeds change.

Each Picsum item retains its author, Unsplash page, and explicit `picsum` provider
metadata. Downloads use its advertised dimensions. On 2026-11-26, two public
100-record catalogue pages had no overlapping IDs; a selected original was
actually downloaded and fully decoded at its declared 4320 × 3240 dimensions.

The optional **official Unsplash API** connection supports latest, random,
search, user, collection and topic modes with an applicable Access Key. The
[current API guidelines](https://help.unsplash.com/en/articles/2511245-unsplash-api-guidelines)
restrict wallpaper applications; a working key alone is not authorization for
this use. Use it only under a separate agreement covering the application's use.
The plugin does not include another application's credentials or claim approval.
Authorized responses retain attribution links and typed download tracking;
Picsum downloads do not masquerade as official API download events.

Credentials are saved per source instance. There is no automatic fallback from
a failing official connection to Picsum. Contents and independent instances use
the same source workflow as every other plugin.

References: [Picsum service and API](https://picsum.photos/),
[Picsum source](https://github.com/DMarby/picsum-photos),
[official Unsplash API](https://unsplash.com/documentation).
