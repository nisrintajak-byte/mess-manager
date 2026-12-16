#!/usr/bin/env node
/**
 * Turns an Expo web export into an installable PWA (Progressive Web App).
 *
 *   node scripts/pwa/make-pwa.mjs <dist-dir> <base-path>
 *   e.g. node scripts/pwa/make-pwa.mjs dist /mess-manager/app
 *
 * What it does to <dist-dir>:
 *  - adds manifest.webmanifest + icons (Android "Install app", iPhone "Add to Home Screen")
 *  - adds iPhone/iPad tags to index.html (full-screen, status bar, home-screen icon)
 *  - registers the service worker on page load (before, it was only registered for notifications)
 *  - adds offline caching to sw.js: the app opens without internet; the app's own
 *    offline store + outbox (src/lib/offlineStore.ts, outbox.ts) keeps data and queued changes
 *  - removes the legal/delete-account pages: the website serves those already
 *
 * The app talks to the same Supabase project as the Android app, so rooms are shared.
 */
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const [, , distArg, baseArg] = process.argv;
if (!distArg || !baseArg) {
  console.error('usage: make-pwa.mjs <dist-dir> <base-path>');
  process.exit(1);
}
const dist = path.resolve(distArg);
const base = '/' + baseArg.replace(/^\/+|\/+$/g, '');
const here = path.dirname(fileURLToPath(import.meta.url));

const THEME = '#184670'; // app header colour (src/ui/theme.ts primary)
const SPLASH = '#0A2233'; // splash background (brand kit)

// 1. Pages the website already serves (tech.utplgroup.com/mess-manager/privacy/ …)
for (const dir of ['privacy', 'terms', 'delete-account']) {
  fs.rmSync(path.join(dist, dir), { recursive: true, force: true });
}
fs.rmSync(path.join(dist, 'metadata.json'), { force: true });

// Folders named node_modules are skipped by git (.gitignore) and by some hosts, so fonts and
// images that Expo copied from packages would go missing. Rename them to "pkg" and fix the
// paths in the app code.
const renamed = [];
(function walk(dir) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    if (!e.isDirectory()) continue;
    let p = path.join(dir, e.name);
    if (e.name === 'node_modules') {
      const to = path.join(dir, 'pkg');
      fs.renameSync(p, to);
      renamed.push(path.relative(dist, p));
      p = to;
    }
    walk(p);
  }
})(path.join(dist, 'assets'));
if (renamed.length) {
  const jsDir = path.join(dist, '_expo', 'static', 'js', 'web');
  const assetPath = new RegExp(
    `(${base.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}/assets/(?:[^"'\\s]*/)?)node_modules/`,
    'g',
  );
  for (const f of fs.readdirSync(jsDir)) {
    const p = path.join(jsDir, f);
    fs.writeFileSync(p, fs.readFileSync(p, 'utf8').replace(assetPath, '$1pkg/'));
  }
}

// 2. Icons + manifest
fs.mkdirSync(path.join(dist, 'icons'), { recursive: true });
for (const f of fs.readdirSync(path.join(here, 'icons'))) {
  fs.copyFileSync(path.join(here, 'icons', f), path.join(dist, 'icons', f));
}
const manifest = {
  id: `${base}/`,
  name: 'Mess Manager',
  short_name: 'Mess Manager',
  description:
    'Shared expenses for rooms, flats and messes. Every expense, payment and settlement is visible to all members.',
  start_url: `${base}/`,
  scope: `${base}/`,
  display: 'standalone',
  orientation: 'portrait',
  background_color: SPLASH,
  theme_color: THEME,
  categories: ['finance', 'productivity', 'lifestyle'],
  icons: [
    { src: `${base}/icons/icon-192.png`, sizes: '192x192', type: 'image/png', purpose: 'any' },
    { src: `${base}/icons/icon-512.png`, sizes: '512x512', type: 'image/png', purpose: 'any' },
    { src: `${base}/icons/icon-512.png`, sizes: '512x512', type: 'image/png', purpose: 'maskable' },
  ],
};
fs.writeFileSync(path.join(dist, 'manifest.webmanifest'), JSON.stringify(manifest, null, 2) + '\n');

// 3. index.html tags
const indexPath = path.join(dist, 'index.html');
let html = fs.readFileSync(indexPath, 'utf8');
html = html
  .replace(/<meta httpEquiv="X-UA-Compatible"[^>]*>\s*/i, '')
  .replace(
    /<meta name="viewport"[^>]*>/i,
    '<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />',
  );
const headTags = `
    <meta name="description" content="${manifest.description}" />
    <meta name="theme-color" content="${THEME}" />
    <link rel="manifest" href="${base}/manifest.webmanifest" />
    <link rel="apple-touch-icon" href="${base}/icons/apple-touch-icon.png" />
    <link rel="icon" type="image/png" sizes="192x192" href="${base}/icons/icon-192.png" />
    <meta name="mobile-web-app-capable" content="yes" />
    <meta name="apple-mobile-web-app-capable" content="yes" />
    <meta name="apple-mobile-web-app-title" content="Mess Manager" />
    <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent" />
    <meta name="format-detection" content="telephone=no" />
    <style>html, body { background: ${SPLASH}; overscroll-behavior: none; }</style>
`;
const swTag = `
  <script>
    if ('serviceWorker' in navigator) {
      window.addEventListener('load', function () {
        navigator.serviceWorker.register('${base}/sw.js', { scope: '${base}/' }).catch(function () {});
      });
    }
  </script>
`;
if (!html.includes('rel="manifest"')) html = html.replace('</head>', headTags + '  </head>');
if (!html.includes("serviceWorker.register('")) html = html.replace('</body>', swTag + '</body>');
fs.writeFileSync(indexPath, html);

// 4. Offline caching in sw.js
const files = [];
(function walk(dir) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) walk(p);
    else files.push(path.relative(dist, p).split(path.sep).join('/'));
  }
})(dist);
const precache = [`${base}/`];
for (const f of files.sort()) {
  if (f === 'sw.js' || f === 'index.html') continue;
  // Load fonts, sounds and images on first use (cache-first at run time) to keep install small;
  // the app code, manifest and icons are cached up front.
  if (
    f.startsWith('_expo/') ||
    f.startsWith('icons/') ||
    f === 'manifest.webmanifest' ||
    f === 'favicon.ico'
  ) {
    precache.push(`${base}/${f}`);
  }
}
const hash = createHash('sha256');
for (const f of files.sort()) if (f !== 'sw.js') hash.update(f).update(fs.readFileSync(path.join(dist, f)));
const version = hash.digest('hex').slice(0, 12);

const swPath = path.join(dist, 'sw.js');
let sw = fs.readFileSync(swPath, 'utf8');
sw = sw.replace(
  /icon: self\.registration\.scope \+ 'favicon\.ico'/,
  "icon: self.registration.scope + 'icons/icon-192.png'",
);
const offlineSrc = fs.readFileSync(path.join(here, 'sw-offline.js'), 'utf8');
for (const mark of ['__VERSION__', '__BASE__', '/* list */ []']) {
  if (!offlineSrc.includes(mark)) throw new Error(`sw-offline.js is missing ${mark}`);
}
const offline = offlineSrc
  .replace('__VERSION__', version)
  .replace('__BASE__', base)
  .replace('/* list */ []', JSON.stringify(precache, null, 2));
// The original sw.js calls skipWaiting/clients.claim; our install/activate handlers add caching.
sw = sw + '\n' + offline;
fs.writeFileSync(swPath, sw);

console.log(`PWA ready in ${dist} (base ${base}, version ${version}, ${precache.length} files precached)`);
