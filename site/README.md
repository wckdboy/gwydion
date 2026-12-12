# gwydion.app website

The public website for Gwydion, served at <https://gwydion.app>. Plain static HTML and CSS: no build step, no JavaScript, no web fonts and no third-party requests.

| Path | Purpose |
|---|---|
| `index.html` | Landing page |
| `privacy/index.html` | Privacy policy (app and website) |
| `support/index.html` | FAQ and contact |
| `404.html` | Not-found page (served by `not_found_handling: "404-page"`) |
| `assets/style.css` | Shared stylesheet, light and dark themes, contrast notes at the top |
| `assets/screens/` | App screenshots for the landing page (600 px JPEG, demo content only; regenerate from the UI tests with `TEST_RUNNER_GWYDION_SCREENSHOT_DIR`) |
| `favicon.png`, `apple-touch-icon.png`, `icon-512.png` | App icon at web sizes (generated from `assets/icon.png`; also the header logo and the Bluesky client `logo_uri`) |
| `robots.txt` | Allows all crawlers |
| `_headers` | Security headers (CSP, HSTS, nosniff, no-referrer, Permissions-Policy, frame-ancestors) |
| `wrangler.jsonc` | Cloudflare Workers static-assets config (not uploaded; see `.assetsignore`) |
| `.assetsignore` | Keeps `wrangler.jsonc`, this README and local files out of the upload |

## Preview locally

```sh
cd site
python3 -m http.server 8000
# open http://localhost:8000/
```

`python3 -m http.server` does not apply `_headers` or the custom 404 page; those take effect only on Cloudflare.

## Deploy (owner runs these steps)

Nothing in this repository deploys automatically. These steps need the owner's Cloudflare account and are run by the owner, not by an agent.

Wrangler is pinned to **4.173.1** (the latest release on npm on 11 December 2026, checked with `npm view wrangler version`). To use a newer version, check it with `npm view wrangler version` and update the commands below.

1. Sign in to Cloudflare (opens a browser):

   ```sh
   cd site
   npx wrangler@4.173.1 login
   ```

2. Optional: check what will be uploaded without deploying:

   ```sh
   npx wrangler@4.173.1 deploy --dry-run
   ```

3. Deploy:

   ```sh
   npx wrangler@4.173.1 deploy
   ```

   This creates or updates the Worker `gwydion-site` with the files in `site/` as static assets.

4. Attach the domain `gwydion.app`. Choose one:

   - **From config (default).** `wrangler.jsonc` already contains
     `"routes": [{ "pattern": "gwydion.app", "custom_domain": true }]`, so step 3 attaches the
     Custom Domain and creates its DNS record and certificate. This requires the `gwydion.app` zone to be
     active in the same Cloudflare account, and no conflicting DNS record for the apex.
   - **From the dashboard.** Remove the `routes` block from `wrangler.jsonc`, deploy, then go to
     **Workers & Pages → gwydion-site → Settings → Domains & Routes → Add → Custom domain** and enter `gwydion.app`.

   For `www.gwydion.app`, add it the same way, or redirect it to the apex with a Cloudflare redirect rule.

5. Verify:

   ```sh
   curl -sI https://gwydion.app/ | grep -i -E 'HTTP/|content-security-policy|strict-transport-security'
   curl -s -o /dev/null -w '%{http_code}\n' https://gwydion.app/does-not-exist   # expect 404
   ```

## Notes

- HSTS is sent for the apex with a two-year `max-age`, without `includeSubDomains` or `preload` (decided
  2026-12-11, issue #2), so a future subdomain that cannot serve HTTPS is not locked out. The first deploy
  briefly sent `includeSubDomains`; serving this header again replaces that policy in visitors' browsers.
- The CSP allows only same-origin styles and images and no scripts. Adding a script, web font, embed or analytics
  would require changing `_headers` and the privacy policy.
- When the privacy policy changes, update its effective date and add a dated entry to its changelog.
