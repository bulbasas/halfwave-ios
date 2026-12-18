import { release } from './public-release.mjs';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const read = file => readFileSync(path.join(root, file), 'utf8');
const spec = read('project.yml').replaceAll('\r', '').replace(/ *#.*$/gm, '');
const catalog = JSON.parse(read('Shared/Localizable.xcstrings'));
const errors = [];
const skip = new Set(['.build', '.swiftpm', 'DerivedData', 'build', '.git']);
function swiftFiles(dir) {
  return readdirSync(path.join(root, dir), { withFileTypes: true }).flatMap(entry => {
    const file = path.posix.join(dir, entry.name);
    if (entry.isDirectory()) return skip.has(entry.name) || entry.name.endsWith('.xcodeproj') ? [] : swiftFiles(file);
    return file.endsWith('.swift') ? [file] : [];
  });
}

// Read the source-list subset of XcodeGen YAML. Reject unknown options instead of ignoring them.
const targets = new Map();
const membership = new Map();
const tree = spec.match(/^targets:\n([\s\S]*?)(?=^\S|$(?![\s\S]))/m)?.[1];
assert.ok(tree, 'Missing targets');
for (const match of tree.matchAll(/^  (\w+):\n([\s\S]*?)(?=^  \w+:|$(?![\s\S]))/gm)) {
  const [, target, config] = match;
  if (['Dosewave', 'DosewaveWidgets'].includes(target)) {
    const info = config.match(/^    info:\n([\s\S]*?)(?=^    \S|$(?![\s\S]))/m)?.[1] ?? '';
    for (const [key, setting] of [['CFBundleVersion', 'CURRENT_PROJECT_VERSION'], ['CFBundleShortVersionString', 'MARKETING_VERSION']]) {
      assert.ok(info.includes('        ' + key + ': "$(' + setting + ')"'), target + ': missing ' + key + ' substitution');
    }
  }
  const sources = config.match(/^    sources:\n([\s\S]*?)(?=^    \S|$(?![\s\S]))/m)?.[1];
  assert.ok(sources, target + ' has no sources');
  const entries = [];
  for (const line of sources.split('\n').map(s => s.trim()).filter(Boolean)) {
    if (line.startsWith('- path: ')) entries.push({ file: line.slice(8), excludes: [] });
    else if (line.startsWith('excludes: [')) entries.at(-1).excludes = line.slice(11, -1).split(',').map(s => s.trim());
    else if (line === 'buildPhase: resources') entries.at(-1).resource = true;
    else throw Error(target + ': unsupported sources line ' + line);
  }
  targets.set(target, entries);
  for (const { file, excludes, resource } of entries) {
    const stat = statSync(path.join(root, file));
    const files = stat.isDirectory() ? swiftFiles(file) : [file].filter(f => f.endsWith('.swift'));
    for (const f of files) {
      const relative = path.posix.relative(file, f);
      if (excludes.some(rule => relative === rule || relative.startsWith(rule + '/') || (/[*?\[]/.test(rule) && path.matchesGlob(relative, rule)))) continue;
      if (resource) errors.push(f + ': Swift in resources of ' + target);
      membership.set(f, [...(membership.get(f) ?? []), target]);
    }
  }
}
assert.deepEqual([...targets.keys()].sort(), ['Dosewave', 'DosewaveTests', 'DosewaveUITests', 'DosewaveWidgets']);
for (const target of targets.keys()) {
  const basenames = new Set();
  for (const [file, members] of membership) {
    if (!members.includes(target)) continue;
    const name = path.posix.basename(file);
    if (basenames.has(name)) errors.push(target + ': duplicate source basename ' + name);
    basenames.add(name);
  }
}
const shared = ['Dosewave/Presentation/Palette.swift', 'Dosewave/Presentation/PresentationBuild.swift', 'Dosewave/Presentation/SharedSnapshot.swift'];
function expected(file) {
  if (['Package.swift', 'EngineCheck/Package.swift'].includes(file)) return [];
  if (shared.includes(file) || file.startsWith('Shared/')) return ['Dosewave', 'DosewaveWidgets'];
  if (file.startsWith('EngineCheck/Tests/')) return ['DosewaveTests'];
  const dir = file.split('/')[0];
  if (targets.has(dir)) return [dir];
  throw Error('Unclassified Swift source ' + file);
}

const scopes = [];
for (const line of spec.split('\n').filter(s => s.trim())) {
  const indent = line.search(/\S/);
  while (scopes.length && scopes.at(-1).indent >= indent) scopes.pop();
  if (!scopes.some(s => s.name === 'Debug') && /\b(?:MEDICINE_GUIDANCE|ENGINE_CHECK|LABEL_SCAN|ACCOUNT_SYNC|SWIFT_PACKAGE|DEBUG)\b/.test(line)) {
    errors.push('Unexpected public build flag: ' + line.trim());
  }
  if (/^\s*\w+:$/.test(line)) scopes.push({ indent, name: line.trim().slice(0, -1) });
}

// Consume balanced interpolation expressions, including nested calls and quoted arguments.
function stringKey(source, start) {
  let key = '', interpolated = false;
  for (let i = start; i < source.length; i++) {
    const ch = source[i];
    if (ch === '"') return key;
    if (ch !== '\\') { key += ch === '%' && interpolated ? '%%' : ch; continue; }
    const next = source[++i];
    if (next !== '(') {
      assert.ok(['"', '\\', 'n', 't'].includes(next), 'Unsupported Swift string escape');
      key += ({ n: '\n', t: '\t' })[next] ?? next;
      continue;
    }
    if (!interpolated) key = key.replaceAll('%', '%%');
    interpolated = true;
    const from = i + 1;
    let depth = 1, quoted = false;
    while (depth && ++i < source.length) {
      if (quoted && source[i] === '\\') i++;
      else if (source[i] === '"') quoted = !quoted;
      else if (!quoted && source[i] === '(') depth++;
      else if (!quoted && source[i] === ')') depth--;
    }
    assert.equal(depth, 0, 'Unclosed interpolation');
    const expr = source.slice(from, i).trim();
    if (['percent(top)', 'context.state.percentNow'].includes(expr)) key += '%lld';
    else if (['names', 'top.name', 'context.attributes.productName', 'error.localizedDescription'].includes(expr)
             || /^(?:Fmt\.amount\(|context\.attributes\.workoutStart\.formatted\()/.test(expr)) key += '%@';
    else throw Error('Classify the Swift interpolation type: ' + expr);
  }
  throw Error('Unclosed Swift string');
}
assert.equal(catalog.sourceLanguage, 'en');
let literals = 0;
for (const file of new Set([...swiftFiles(''), ...membership.keys()])) {
  const want = expected(file), got = membership.get(file) ?? [];
  if (want.join() !== got.sort().join()) errors.push(file + ': expected [' + want + '], found [' + got + ']');
  const source = read(file);
  const ships = want.some(t => t === 'Dosewave' || t === 'DosewaveWidgets');
  if (ships && /\b(?:nextAllowedDose|NextDose|assessment|nextAllowedH)\b/.test(release(source))) errors.push(file + ': unguarded medication calculation symbol');
  for (const call of source.matchAll(/\b(?:(?:Text|Link)\s*\(\s*|String\s*\(\s*localized:\s*)"/g)) {
    literals++;
    const key = stringKey(source, call.index + call[0].length);
    const entry = catalog.strings[key];
    if (!entry || entry.extractionState === 'stale') { errors.push(file + ': missing key ' + JSON.stringify(key)); continue; }
    if (entry.shouldTranslate === false) continue;
    for (const lang of ['ru', 'lt']) {
      const loc = entry.localizations?.[lang];
      if (!loc?.stringUnit?.value && !loc?.variations?.plural) errors.push(file + ': missing ' + lang + ' for ' + key);
    }
  }
}
// Every picture on the map is in the asset catalogue, and nothing else is.
const art = JSON.parse(read('i18n/art.json'));
const artDir = 'Dosewave/Resources/Assets.xcassets/Art';
const mapped = new Set([art.products, art.substances, art.fallback].flatMap(Object.values).concat(art.scenes));
const sets = new Set(readdirSync(path.join(root, artDir)).filter(name => name.endsWith('.imageset')).map(name => name.slice(0, -9)));
if (JSON.parse(read(artDir + '/Contents.json')).properties?.['provides-namespace'] !== true) errors.push(artDir + ': the namespace is off, "Art/<name>" finds nothing');
for (const name of mapped) if (!sets.has(name)) errors.push('i18n/art.json: no image set for ' + name);
for (const name of sets) {
  if (!mapped.has(name)) errors.push(artDir + ': ' + name + ' is not on the map');
  for (const { filename } of JSON.parse(read(artDir + '/' + name + '.imageset/Contents.json')).images) {
    if (filename && !statSync(path.join(root, artDir, name + '.imageset', filename), { throwIfNoEntry: false })) errors.push(artDir + ': ' + name + ' lacks ' + filename);
  }
}
if (errors.length) throw Error(errors.join('\n'));
console.log('Static checks passed: ' + membership.size + ' Swift sources, ' + literals + ' localized literals, public Release medication gate.');
