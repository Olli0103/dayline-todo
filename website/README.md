# dayline-todo.app

The Dayline website: a start page, `support.html` and `privacy.html` (the App Store's Support URL and Privacy Policy URL) and `imprint.html` (Impressum). Plain HTML, CSS and one small script, no build step, nothing loaded from other sites.

- `index.html` + `home.css`: the start page. Every iPhone, Mac and Watch on the page shows real screens from the app (`img/app/`; iPhone and Mac in light and dark, the Watch is always dark). Only Ramble is still drawn in HTML and CSS and carries an "Illustration" label until a real screen exists; its content follows docs/ux-concept.md. The flow: hero with "Join the beta" and "How it works", feature chips, Capture, Today & Upcoming, Ramble, Mac, Watch, privacy tiles, three steps to get started, the OpenTodo credit, "Dayline is free" (support the project) and a closing call to action.
- `img/app/*.webp`: made with `scripts/ci/designlab-screenshots.sh` (iPhone, English), then `sips -Z 1300` and `cwebp -q 72`. The Watch shot (`watch-today.webp`) is `xcrun simctl io <watch simulator> screenshot` of the Watch app launched with `--prototype --simulate-instant-sync`; watchOS has no status bar override, so the clock shows the time it was taken. The Mac shots (`mac-*.webp`) are single-window captures (`screencapture -o -l <window id>`, then `sips -Z 1600`); never use a full-screen capture, it shows whatever else is on the desktop. Re-run them when the app's look changes.
- `main.js`: scales the scenes, crossfades the iPhone and Mac screenshots and plays the demos (Ramble, the Mac Quick Entry shortcut). A demo runs only while it is on screen; with Reduce Motion each scene shows its finished state.
- `style.css`: shared by all pages (navigation, text pages, footer, changelog entries).
- `changelog.html`: "What's new", linked from the header. Entries go between `<!-- changelog:start -->` and `<!-- changelog:end -->`, newest first; the comment there describes the markup. They are written by `scripts/release/changelog.py` when a `v*` tag is pushed, from the `## Changelog` lines of the merged pull requests, and arrive as a pull request "Changelog for v…" to polish and merge. `/changelog` serves `changelog.html`, as `/support` serves `support.html` (see "Hosting"). Where the words come from and how to fix one: [docs/release.md](../docs/release.md), "Changelog". Builds without a tag get their entry from `scripts/release/post-build.sh` ("Builds without a tag" there).
- `roadmap.html` (`/roadmap`, linked from every header and footer and from the end of the start page): the public roadmap, Now / Next / Later. It is **generated** from [docs/roadmap.md](../docs/roadmap.md) by `scripts/release/roadmap.py`; never edit it by hand. Change the Markdown, run `python3 scripts/release/roadmap.py` and commit both files (a test fails while they differ). Its header and footer live in that script: when the navigation of the other pages changes, change it there too. How to update it: [docs/release.md](../docs/release.md), "Roadmap".
- Navigation: every page's header has Features, Privacy, Support, Changelog and Roadmap, and every footer links Support, Changelog, Roadmap, Feedback, Press, Privacy and Imprint (a test checks the roadmap and feedback links). Below 520 px the header drops "Features" so the rest fits; the icon leads to the start page. Below 360 px it also hides "Privacy", which every footer links.
- Feedback: bugs and feature requests go to the public tracker, the GitHub repository `Olli0103/dayline-feedback`. `support.html` has the section "Report a problem or suggest a feature" (`#feedback`, in German `#feedback-de`) with links to the bug form, the feature form and the issue list sorted by 👍; "Feedback" in every footer leads to it, and the roadmap's introduction links the list. The forms live in that repository (`.github/ISSUE_TEMPLATE/`); when a form is renamed there, change the links here.
- `changelog.xml`: the Atom feed of the changelog, linked from `changelog.html`'s `<head>` and listed in `sitemap.xml`. `changelog.py` writes it again with every entry; after editing `changelog.html` by hand, run `python3 scripts/release/changelog.py feed` (a test fails when the two differ).
- Calls to action: "Join the beta" (header, hero, end of page) links to the public TestFlight invitation; "Dayline is free" links to GitHub Sponsors and Buy Me a Coffee. The styles keep an inactive variant (`<span class="… is-soon" aria-disabled="true">` with a `<small>Soon</small>` tag) for a button whose link doesn't exist yet.
- `press.html` (`/press`, linked from every footer): the press kit. Fact sheet, texts in English and German, app icons, screenshots, social images, name and colours, the OpenTodo note. Its files are in `press/`:
  - `press/icons/`: the 1024 px app icons from `docs/images/app-icon/` (transparent, corners applied) and the Watch icon.
  - `press/social/`: social images in 1200×630, 1080×1080, 1080×1350, 1080×1920 and 1500×500, light and dark. Rendered from HTML with Playwright from the full-size screenshots; render them again when the app's look changes.
  - `press/thumbs/`: small WebP previews for the page only.
  - `press/dayline-press-kit.zip`: everything above plus the full-size screenshots (iPhone English light and dark, German light; Mac light and dark; Watch) and `Dayline-facts.txt`. Rebuild it when any of these change, and update the size on the download button.
- `img/og.jpg`: the 1200×630 link preview (`og:image`, `twitter:card`). It is rendered from HTML with Playwright using `img/app/today-light.webp` and `watch-today.webp`; render it again when those change.
- The start page carries a JSON-LD `SoftwareApplication` block (free, English and German). It is data, not a script, so the CSP's `script-src 'self'` does not block it.
- OpenTodo credit: the "Built on OpenTodo" section at the end of the start page and "Built on OpenTodo" in every footer. Don't use OpenTodo's logo; its press kit allows the mark only under its own rules.

## Hosting: Cloudflare Workers (static assets)

The site is a Worker with static assets only, configured in [`wrangler.jsonc`](../wrangler.jsonc) at the repository root: it serves `website/`, answers unknown paths with `404.html`, and serves `support.html` at `/support`, `privacy.html` at `/privacy`, `changelog.html` at `/changelog` and `roadmap.html` at `/roadmap` (`html_handling: auto-trailing-slash`; the first two are the URLs to enter in App Store Connect). `_headers` sets the security headers; `.assetsignore` keeps this README off the site.

One-time setup, in the Cloudflare dashboard:

1. **Register the domain:** Domain Registration › Register Domains › `dayline-todo.app`.
2. **Create the Worker:** Workers & Pages › Create application › Import a repository › this repository.
   - Project name: `dayline-todo` (must match `name` in `wrangler.jsonc`)
   - Build command: *(empty)*
   - Deploy command: `npx wrangler deploy`
   - Non-production branch deploy command: `npx wrangler versions upload` (the default)
   - Root directory: the repository root (the default)
3. **Attach the domain:** the Worker › Settings › Domains & Routes › Add › Custom domain › `dayline-todo.app` (and `www.dayline-todo.app` if wanted).

After that, every push to `main` deploys the site; other branches upload preview versions. `.app` domains are HTTPS-only in every browser; Cloudflare issues the certificate automatically.

Check the configuration without an account: `npx wrangler deploy --dry-run` from the repository root.

## Editing

- Keep the privacy policy in step with the app: if the app starts sending anything new (push tokens, crash reports), update `privacy.html` in both languages, and the App Privacy answers in [docs/release.md](../docs/release.md), before that version ships.
- Icons in `img/` are resized from `docs/images/app-icon/icon-default-1024.png`.
- Check a change locally with `python3 -m http.server -d website` and open `http://localhost:8000/index.html`.
