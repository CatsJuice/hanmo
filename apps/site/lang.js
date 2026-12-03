// Simplified Chinese lives at /, every other language under /<path>/.
// A visitor's explicit choice (a click in the language menu) is remembered;
// until there is one, opening a Simplified Chinese page from a browser that
// prefers another supported language goes to that language's page. Loaded
// synchronously in <head> so the redirect happens before anything paints.
// The locale list below is filled in by scripts/build-site.mjs.
(function () {
  var LOCALES = __LOCALES__;
  var KEY = 'hanmo.lang';
  var saved = null;
  try { saved = localStorage.getItem(KEY); } catch (e) {}

  document.addEventListener('click', function (e) {
    var t = e.target;
    var a = t.closest && t.closest('a[data-lang]');
    if (a) {
      try { localStorage.setItem(KEY, a.getAttribute('data-lang')); } catch (e) {}
    }
    // close an open language menu when clicking anywhere else
    var menus = document.querySelectorAll('details.lang[open]');
    for (var i = 0; i < menus.length; i++) {
      if (!menus[i].contains(t)) menus[i].open = false;
    }
  });
  document.addEventListener('keydown', function (e) {
    if (e.key !== 'Escape') return;
    var menus = document.querySelectorAll('details.lang[open]');
    for (var i = 0; i < menus.length; i++) menus[i].open = false;
  });

  var path = location.pathname;
  for (var i = 0; i < LOCALES.length; i++) {
    var p = LOCALES[i].path;
    if (p && path.indexOf('/' + p) === 0) return; // already on a translated page
  }
  if (/bot|crawl|spider|slurp|preview/i.test(navigator.userAgent)) return;

  function byCode(code) {
    for (var i = 0; i < LOCALES.length; i++) if (LOCALES[i].code === code) return LOCALES[i];
    return null;
  }
  function detect() {
    var langs = navigator.languages && navigator.languages.length ? navigator.languages : [navigator.language || ''];
    for (var i = 0; i < langs.length; i++) {
      for (var j = 0; j < LOCALES.length; j++) {
        if (new RegExp(LOCALES[j].match, 'i').test(langs[i])) return LOCALES[j];
      }
    }
    return byCode('en');
  }

  var want = (saved && byCode(saved)) || detect();
  if (!want || !want.path) return;
  location.replace('/' + want.path + path.slice(1) + location.search + location.hash);
})();
