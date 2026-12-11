#!/usr/bin/env node
// Fills the String Catalog from i18n/translations.json and checks it (plans/10-english-first-localization.md).
// English is the source: keys are the English texts the compiler extracted (xcodebuild -exportLocalizations or
// SWIFT_EMIT_LOC_STRINGS + xcstringstool sync). Russian and Lithuanian live in translations.json:
//   "<English key>": { "ru": "…", "lt": "…" }                       plain text
//   "<English key>": { "en": {one, other}, "ru": {one, few, many, other}, "lt": {one, few, many, other} }   plurals
//   "_verbatim": [ … ]                                                brand names and the like, never translated
// Usage: node scripts/l10n.mjs [--check] [catalog.xcstrings]   (--check changes nothing; exit 1 on any problem)
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const args = process.argv.slice(2);
const check = args.includes('--check');
const catalogPath = args.find((a) => !a.startsWith('--')) ?? path.join(root, 'Shared/Localizable.xcstrings');
const catalog = JSON.parse(fs.readFileSync(catalogPath, 'utf8'));
const translations = JSON.parse(fs.readFileSync(path.join(root, 'i18n/translations.json'), 'utf8'));
const verbatim = new Set(translations._verbatim ?? []);
const LANGS = ['ru', 'lt'];
const PLURALS = { en: ['one', 'other'], ru: ['one', 'few', 'many', 'other'], lt: ['one', 'few', 'many', 'other'] };
const SPEC = /%(?:\d+\$)?(?:lld|ld|lu|d|@|lf|f)/g;

const specs = (s) => (s.replace(/%%/g, '').match(SPEC) ?? []).map((x) => x.replace(/^%\d+\$/, '%')).sort().join(' ');
const hasWords = (k) => /\p{L}/u.test(k.replace(/%%/g, '').replace(SPEC, ''));
const unit = (value) => ({ stringUnit: { state: 'translated', value } });
const problems = [];
if (catalog.strings['%lld nights']?.extractionState !== 'manual' || !translations['%lld nights']?.en?.one) {
  problems.push('missing manual plural: %lld nights');
}

// Foundation resolves format keys at runtime, outside Xcode's literal extractor.
const presentationDir = path.join(root, 'Dosewave/Presentation');
for (const name of fs.readdirSync(presentationDir).filter((name) => name.endsWith('.swift'))) {
  const swift = fs.readFileSync(path.join(presentationDir, name), 'utf8');
  for (const match of swift.matchAll(/JournalFormat\.text\("([^"\\]*)"/g)) {
    if (!Object.hasOwn(catalog.strings, match[1])) problems.push('missing format in ' + name + ': ' + match[1]);
  }
}

for (const [key, entry] of Object.entries(catalog.strings)) {
  if (entry.extractionState === 'stale') {
    if (check) problems.push(`stale (no longer in the code): ${JSON.stringify(key)}`);
    else { console.log(`removed stale key ${JSON.stringify(key)}`); delete catalog.strings[key]; }
    continue;
  }
  if (!hasWords(key) || verbatim.has(key)) {
    if (!check) { entry.shouldTranslate = false; delete entry.localizations; }
    else if (entry.shouldTranslate !== false) problems.push(`not marked as never translated: ${JSON.stringify(key)}`);
    continue;
  }
  const t = translations[key];
  if (!t) { problems.push(`untranslated: ${JSON.stringify(key)}`); continue; }
  const want = specs(key);
  const localizations = {};
  for (const lang of [...(t.en ? ['en'] : []), ...LANGS]) {
    const v = t[lang];
    if (v === undefined) { problems.push(`${lang} missing: ${JSON.stringify(key)}`); continue; }
    if (typeof v === 'string') {
      if (specs(v) !== want) problems.push(`${lang} placeholders differ: ${JSON.stringify(key)} → ${JSON.stringify(v)}`);
      localizations[lang] = unit(v);
      continue;
    }
    const missing = PLURALS[lang].filter((c) => typeof v[c] !== 'string');
    if (missing.length) problems.push(`${lang} plural forms missing (${missing.join(', ')}): ${JSON.stringify(key)}`);
    for (const [c, form] of Object.entries(v)) {
      if (specs(form) !== want) problems.push(`${lang}.${c} placeholders differ: ${JSON.stringify(key)} → ${JSON.stringify(form)}`);
    }
    localizations[lang] = { variations: { plural: Object.fromEntries(Object.entries(v).map(([c, form]) => [c, unit(form)])) } };
  }
  if (!check) entry.localizations = localizations;
  else if (JSON.stringify(entry.localizations ?? {}) !== JSON.stringify(localizations)) {
    // The catalogue is what ships: it must hold exactly the reviewed translations, plural forms included.
    problems.push(`catalogue differs from translations.json (run without --check): ${JSON.stringify(key)}`);
  }
}
for (const key of Object.keys(translations)) {
  if (key !== '_verbatim' && !catalog.strings[key]) problems.push(`unused translation: ${JSON.stringify(key)}`);
}

if (!check) {
  catalog.strings = Object.fromEntries(Object.entries(catalog.strings).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)));
  fs.writeFileSync(catalogPath, JSON.stringify(catalog, null, 2) + '\n');
}
const keys = Object.keys(catalog.strings).length;
if (problems.length) {
  console.error(`${problems.length} problem(s) in ${keys} keys:\n  ` + problems.join('\n  '));
  process.exit(1);
}
console.log(`${check ? 'checked' : 'merged'} ${keys} keys: every text has ru and lt`);
