// Languages of the website, in menu order. The first one is served at /.
//   code   stored as the visitor's choice; path   URL prefix
//   lang   <html lang> and hreflang; og   og:locale
//   match  regex (string) tested against navigator.languages, in order,
//          so more specific entries (zh-Hant) come before broader ones (zh)
//   cjkTitle  the page's own language renders 翰墨 natively
import zh from './zh.mjs';
import zhHant from './zh-hant.mjs';
import en from './en.mjs';
import ja from './ja.mjs';
import ko from './ko.mjs';
import fr from './fr.mjs';
import de from './de.mjs';
import es from './es.mjs';

export const LOCALES = [
  { code: 'zh', path: '', lang: 'zh-CN', og: 'zh_CN', name: '简体中文', match: '^zh(?!-(hant|tw|hk|mo))', cjkTitle: true, t: zh },
  { code: 'zh-hant', path: 'zh-hant/', lang: 'zh-Hant', og: 'zh_TW', name: '繁體中文', match: '^zh-(hant|tw|hk|mo)', cjkTitle: true, t: zhHant },
  { code: 'en', path: 'en/', lang: 'en', og: 'en_US', name: 'English', match: '^en', t: en },
  { code: 'ja', path: 'ja/', lang: 'ja', og: 'ja_JP', name: '日本語', match: '^ja', cjkTitle: true, t: ja },
  { code: 'ko', path: 'ko/', lang: 'ko', og: 'ko_KR', name: '한국어', match: '^ko', t: ko },
  { code: 'fr', path: 'fr/', lang: 'fr', og: 'fr_FR', name: 'Français', match: '^fr', t: fr },
  { code: 'de', path: 'de/', lang: 'de', og: 'de_DE', name: 'Deutsch', match: '^de', t: de },
  { code: 'es', path: 'es/', lang: 'es', og: 'es_ES', name: 'Español', match: '^es', t: es },
];
