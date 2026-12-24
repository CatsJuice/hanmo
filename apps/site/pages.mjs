// Page templates for the website. Each page is rendered once per locale by
// scripts/build-site.mjs; the copy lives in ./locales/*.mjs.

export const ORIGIN = 'https://hanmo.oooo.so';
const GITHUB = 'https://github.com/CatsJuice/hanmo';
const APP_STORE = 'https://apps.apple.com/app/id6842090017';
const HOST_PRIVACY = 'https://www.cloudflare.com/privacypolicy/';

export const PAGES = [
  { id: 'home', path: '', render: home },
  { id: 'privacy', path: 'privacy/', render: privacy },
  { id: 'support', path: 'support/', render: support },
];

const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;');

// ctx: { t, locale, locales, page, base, href(pageId, locale?) }
function head(ctx, { title, description, og }) {
  const { locale, locales, page, base } = ctx;
  const url = (l) => `${ORIGIN}/${l.path}${page.path}`;
  const root = locales[0];
  const alternates = locales
    .map((l) => `  <link rel="alternate" hreflang="${l.lang}" href="${url(l)}">`)
    .concat(`  <link rel="alternate" hreflang="x-default" href="${url(root)}">`)
    .join('\n');
  const ogTags = og
    ? `
  <meta property="og:type" content="website">
  <meta property="og:url" content="${url(locale)}">
  <meta property="og:site_name" content="${esc(ctx.t.siteName)}">
  <meta property="og:locale" content="${locale.og}">
${locales.filter((l) => l !== locale).map((l) => `  <meta property="og:locale:alternate" content="${l.og}">`).join('\n')}
  <meta property="og:title" content="${esc(title)}">
  <meta property="og:description" content="${esc(og.description)}">
  <meta property="og:image" content="${ORIGIN}/og.jpg">
  <meta property="og:image:width" content="1200">
  <meta property="og:image:height" content="630">
  <meta property="og:image:alt" content="${esc(og.imageAlt)}">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="twitter:title" content="${esc(title)}">
  <meta name="twitter:description" content="${esc(og.description)}">
  <meta name="twitter:image" content="${ORIGIN}/og.jpg">
`
    : '';
  return `<!doctype html>
<html lang="${locale.lang}">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${esc(title)}</title>
${description ? `  <meta name="description" content="${esc(description)}">\n` : ''}  <meta name="theme-color" content="#f4f1ea" media="(prefers-color-scheme: light)">
  <meta name="theme-color" content="#1b1c1d" media="(prefers-color-scheme: dark)">
  <link rel="canonical" href="${url(locale)}">
${alternates}
  <script src="${base}lang.js"></script>
${ogTags}
  <link rel="icon" href="${base}favicon.ico" sizes="32x32">
  <link rel="icon" href="${base}img/icon-192.png" type="image/png" sizes="192x192">
  <link rel="apple-touch-icon" href="${base}apple-touch-icon.png">
  <link rel="manifest" href="${base}site.webmanifest">
  <link rel="stylesheet" href="${base}site.css">
</head>`;
}

const GLOBE = '<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c2.5 2.6 3.8 5.6 3.8 9s-1.3 6.4-3.8 9c-2.5-2.6-3.8-5.6-3.8-9S9.5 5.6 12 3z"/></svg>';

function langMenu(ctx, cls = '') {
  const { locale, locales, page } = ctx;
  const items = locales
    .map((l) => {
      const cur = l === locale ? ' aria-current="page"' : '';
      return `<li><a href="${ctx.href(page.id, l)}" hreflang="${l.lang}" lang="${l.lang}" data-lang="${l.code}"${cur}>${l.name}</a></li>`;
    })
    .join('');
  return `<details class="lang${cls ? ` ${cls}` : ''}"><summary aria-label="${esc(ctx.t.language)}">${GLOBE}<span>${locale.name}</span></summary><ul>${items}</ul></details>`;
}

function footer(ctx, links) {
  return `    <footer>
      <span>© 2026 Cats Juice</span>
      <span class="sp"></span>
${links.map(([id, label]) => `      <a href="${ctx.href(id)}">${label}</a>`).join('\n')}
    </footer>`;
}

function innerHeader(ctx) {
  const { t, base } = ctx;
  return `  <header class="wrap head">
    <a class="bar" href="${ctx.href('home')}"><img src="${base}img/icon-192.png" alt="">${t.brand}</a>
    ${langMenu(ctx)}
  </header>`;
}

function home(ctx) {
  const { t, base } = ctx;
  const h = t.home;
  return `${head(ctx, { title: h.title, description: h.description, og: { description: h.ogDescription, imageAlt: h.ogImageAlt } })}
<body>
  ${langMenu(ctx, 'top')}
  <main class="wrap">
    <section class="hero">
      <img class="icon" src="${base}img/icon-192.png" alt="" width="96" height="96">
      <h1${ctx.locale.cjkTitle ? '' : ' lang="zh-CN"'}>翰墨</h1>
      <p class="en">Hanmo</p>
      <p class="lede">${h.lede}</p>
      <div class="actions">
        <a class="btn primary" href="${base}app/">${h.write}</a>
        <a class="btn" href="${APP_STORE}">${h.download}</a>
        <a class="btn" href="${GITHUB}">${h.source}</a>
      </div>
      <p class="note">${h.note}</p>
    </section>
  </main>

  <figure class="stage">
    <div class="ipad">
      <span class="cam" aria-hidden="true"></span>
      <div class="screen">
        <picture>
          <source srcset="${base}img/gallery-dark.webp" media="(prefers-color-scheme: dark)">
          <img src="${base}img/gallery-light.webp" alt="${esc(h.galleryAlt)}" width="2360" height="1640" loading="eager" decoding="async">
        </picture>
        <div class="status" aria-hidden="true">
          <span>9:41</span><span class="date">${h.date}</span>
          <span class="sp"></span>
          <svg viewBox="0 0 18 12"><rect x="0" y="8" width="3" height="4" rx=".7"/><rect x="5" y="5.5" width="3" height="6.5" rx=".7"/><rect x="10" y="3" width="3" height="9" rx=".7"/><rect x="15" y="0" width="3" height="12" rx=".7"/></svg>
          <svg viewBox="0 0 16 12"><path d="M1.2 4.4a9.8 9.8 0 0 1 13.6 0M3.8 7a6.1 6.1 0 0 1 8.4 0" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round"/><circle cx="8" cy="10" r="1.6"/></svg>
          <span class="batt"><i></i></span>
        </div>
      </div>
    </div>
  </figure>

  <main class="wrap">
    <ul class="points">
${h.points.map(([b, text]) => `      <li><b>${b}</b>${text}</li>`).join('\n')}
    </ul>

${footer(ctx, [['privacy', t.privacy], ['support', t.support]])}
  </main>
${liveApp(`${base}app/?embed`, t.siteName)}
</body>
</html>
`;
}

// The iPad holds a picture of the gallery; once the page has loaded and the browser is idle, the
// real web app loads behind it (app/?embed, laid out at iPad size and scaled to fit) and takes its
// place when it has drawn its first screen. Without WebGL2, or on a data saver, the picture stays.
function liveApp(src, title) {
  return `  <script>
    (() => {
      const screen = document.querySelector('.screen');
      const net = navigator.connection;
      if (!screen || !window.WebGL2RenderingContext || (net && (net.saveData || /2g/.test(net.effectiveType)))) return;
      const W = 1180, H = 820;
      let frame;
      const fit = () => {
        frame.style.transform = \`scale(\${screen.clientWidth / W})\`;
        // The app sizes its canvas by how large it is shown.
        frame.contentWindow?.dispatchEvent(new Event('resize'));
      };
      const boot = () => {
        if (frame) return;
        frame = document.createElement('iframe');
        frame.src = ${JSON.stringify(src)};
        frame.title = ${JSON.stringify(title)};
        frame.width = W;
        frame.height = H;
        frame.addEventListener('load', fit);
        screen.insertBefore(frame, screen.querySelector('.status'));
        new ResizeObserver(fit).observe(screen);
      };
      addEventListener('message', (e) => {
        if (!frame || e.source !== frame.contentWindow) return;
        if (e.data?.type === 'hanmo:ready') screen.classList.add('live');
        // The desk and playback go full screen, under no status bar.
        else if (e.data?.type === 'hanmo:screen') screen.classList.toggle('bare', e.data.name !== 'gallery');
      });
      const idle = window.requestIdleCallback || ((f) => setTimeout(f, 300));
      const start = () => idle(boot, { timeout: 3000 });
      if (document.readyState === 'complete') start();
      else addEventListener('load', start, { once: true });
      // Reaching for it boots it straight away.
      screen.addEventListener('pointerenter', boot, { once: true });
    })();
  </script>`;
}

function privacy(ctx) {
  const { t } = ctx;
  const p = t.privacyPage;
  const fill = (s) => s.replace('{host}', HOST_PRIVACY).replace('{support}', ctx.href('support'));
  const list = (items) => `    <ul>\n${items.map((li) => `      <li>${li}</li>`).join('\n')}\n    </ul>`;
  return `${head(ctx, { title: `${t.privacy} — ${t.siteName}` })}
<body>
${innerHeader(ctx)}
  <main class="wrap doc">
    <h1>${t.privacy}</h1>
    <p class="meta">${p.effective}</p>

    <p>${p.intro}</p>

    <h2>${p.noCollectTitle}</h2>
${list(p.noCollect)}

    <h2>${p.storageTitle}</h2>
${list(p.storage)}

    <h2>${p.hostingTitle}</h2>
    <p>${fill(p.hosting)}</p>

    <h2>${p.childrenTitle}</h2>
    <p>${p.children}</p>

    <h2>${p.changesTitle}</h2>
    <p>${fill(p.changes)}</p>

${footer(ctx, [['home', t.home.nav], ['support', t.support]])}
  </main>
</body>
</html>
`;
}

function support(ctx) {
  const { t } = ctx;
  const s = t.supportPage;
  return `${head(ctx, { title: `${t.support} — ${t.siteName}` })}
<body>
${innerHeader(ctx)}
  <main class="wrap doc">
    <h1>${t.support}</h1>
    <p class="meta">${s.meta}</p>

    <p>${s.intro}</p>
    <p><a class="btn primary" href="${GITHUB}/issues/new">${s.button}</a></p>
    <p>${s.tip}</p>

    <h2>${s.faqTitle}</h2>

${s.faq.map(([q, a]) => `    <p><b>${q}</b><br>${a}</p>`).join('\n\n')}

${footer(ctx, [['home', t.home.nav], ['privacy', t.privacy]])}
  </main>
</body>
</html>
`;
}
