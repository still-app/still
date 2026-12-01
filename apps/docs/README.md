# Still Documentation Site (Astro Starlight)

Bilingual (English + 简体中文) user and developer documentation for **Still**, built with [Astro](https://astro.build/) and [Starlight](https://starlight.astro.build/).

## Local Development

```bash
cd apps/docs
npm install
npm run dev
```

Open `http://127.0.0.1:4321/` (English) or `http://127.0.0.1:4321/zh-cn/` (简体中文).

## Type Check & Production Build

```bash
npm run check
npm run build
```

Static output (including bilingual Pagefind full-text search) is written to `apps/docs/dist/`.

### Custom Domain or Sub-path Deployment

Override `STILL_DOCS_SITE_URL` and `STILL_DOCS_BASE` at build time:

```bash
# Example: standalone docs subdomain (e.g. docs.still.numolen.com)
STILL_DOCS_SITE_URL=https://docs.still.numolen.com STILL_DOCS_BASE=/ npm run build

# Example: GitHub Pages under still-app.github.io/still
STILL_DOCS_SITE_URL=https://still-app.github.io STILL_DOCS_BASE=/still npm run build
```
