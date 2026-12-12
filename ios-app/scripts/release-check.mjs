import { release } from './public-release.mjs';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
function files(dir) {
  return readdirSync(dir, { withFileTypes: true }).flatMap(entry => {
    const path = join(dir, entry.name);
    return entry.isDirectory() ? files(path) : path.endsWith('.swift') ? [path] : [];
  });
}
const read = path => readFileSync(path, 'utf8');
const spec = read(join(root, 'project.yml')).replaceAll('\r\n', '\n');
assert.doesNotMatch(spec, /HALFWAVE_APP_KEY|HalfwaveAppKey|NSCameraUsageDescription|NSPhotoLibraryUsageDescription|SWIFT_ACTIVE_COMPILATION_CONDITIONS.*(?:LABEL_SCAN|MEDICINE_GUIDANCE)/);
for (const target of ['Dosewave', 'DosewaveWidgets']) {
  assert.ok(spec.includes('path: ' + target + '/PrivacyInfo.xcprivacy\n        buildPhase: resources'));
}
const callSites = [];
const transports = [];
for (const file of ['Dosewave', 'Shared', 'DosewaveWidgets'].flatMap(dir => files(join(root, dir)))) {
  const source = release(read(file));
  assert.doesNotMatch(source, /api\/(?:v\d+\/)?(?:scan|resolve|tune)\b|api\.anthropic\.com|PrivateLabelScan|X-Scan-Consent|publicationToken|LibraryClient\.(scan|resolve)\(/, file);
  if (!file.endsWith('Library.swift')) assert.doesNotMatch(source, /\bURLSession\b/, file);
  for (const line of source.split('\n')) {
    if (line.includes('refreshLibrary(') && !line.includes('func refreshLibrary(')) callSites.push(line.trim());
    for (const match of line.matchAll(/\bLibraryClient\.(send|fetch)\b/g)) {
      transports.push([file.slice(root.length).replaceAll('\\', '/'), match[1]]);
    }
  }
}
assert.deepEqual(callSites, ['Button("Refresh library") { Task { await model.refreshLibrary(force: true) } }']);
assert.deepEqual(transports, [['Dosewave/App/AppModel.swift', 'send'], ['Dosewave/App/AppModel.swift', 'fetch']]);
for (const name of ['effect-guide', 'ingredients', 'products.sample', 'publication.lock']) {
  assert.deepEqual(readFileSync(join(root, 'Dosewave/Resources/' + name + '.json')),
    readFileSync(join(root, '../catalog/' + name + '.json')), 'Update the SwiftPM resource for ' + name);
}
console.log('Release checks passed: explicit catalog request, offline resources, both privacy manifests.');
