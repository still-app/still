# Bing source

| Field | Value |
| --- | --- |
| Plugin ID | `org.wallpaper.source.bing` |
| Status | Experimental |
| Access | Bing homepage image archive |
| Capabilities | List |

Configuration: `market` defaults to `en-US`; `quality` is `uhd` or `1920x1080`. The copyright
notice and Bing detail link are preserved with every imported asset.

Pagination covers the complete live archive (currently up to 15 daily images per
market). Bing clamps the starting index to seven; Still reads the remaining
entries from that final window rather than stopping after eight images. Separate
contents can select different markets. Image identities include Bing's regional
image ID, so different pictures published on the same date do not overwrite one
another. The archive is finite; refreshing cannot produce years of history.

Discovery uses Microsoft's `global.bing.com` endpoint so `market` is honored on
networks where `www.bing.com` substitutes the local catalog. Images continue to
use the returned Bing image IDs. Updating an older package may ask to approve
access to this additional first-party host.

```bash
wallpaper-cli source import org.wallpaper.source.bing --limit 1 --set market=zh-CN --set quality=uhd
```
