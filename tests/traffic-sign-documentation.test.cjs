const assert = require('node:assert/strict');
const fs = require('node:fs');
const crypto = require('node:crypto');
const reference = require('../shared/traffic-sign-documentation/renderer.js');
const labels = require('../shared/traffic-sign-documentation/labels.json');
const translations = require('../shared/traffic-sign-documentation/translations.json');

assert.deepEqual(reference.languages, ['en', 'fr', 'de', 'nl']);
assert.equal(Object.keys(translations).length, 9);
for (const value of Object.values(translations)) assert.deepEqual(Object.keys(value), Object.keys(translations.en));

let total = 0;
let announced = 0;
for (const country of ['DE', 'FR', 'NL', 'BE', 'CH']) {
  const baseline = require(`../shared/tsr/prolix-${country.toLowerCase()}-class-catalog-v1.json`);
  const mapping = require(`../shared/tsr/sign-mappings/${country}.json`);
  const historical = new Map(baseline.signs.map(sign => [sign.class_id, sign]));
  const catalog = {
    ...mapping,
    signs: mapping.signs.map(sign => ({
      ...sign,
      display_eligible: sign.reference_eligible,
      speech: sign.sign_code === sign.legacy_sign_code && historical.has(sign.class_id)
        ? historical.get(sign.class_id).speech : sign.speech,
    })),
  };
  const signs = reference.signs(catalog);
  assert(signs.length > 0);
  total += signs.length;
  for (const sign of signs) {
    assert.equal(sign.display_eligible, true);
    assert(sign.sign_code);
    assert(sign.image_path.startsWith('tsr/sign-pictograms/'));
    const bytes = fs.readFileSync('shared/' + sign.image_path);
    if (sign.source_provenance?.png_sha256) {
      assert.equal(crypto.createHash('sha256').update(bytes).digest('hex'), sign.source_provenance.png_sha256);
    }
    for (const language of Object.keys(translations)) {
      const label = reference.displayName(sign, language, labels, translations);
      assert(label && label !== sign.sign_code && label !== sign.class_id && !label.startsWith(sign.sign_code + ' — '), `${sign.sign_code} needs a ${language} name`);
    }
    for (const language of reference.languages) {
      assert(labels[sign.sign_code]?.[language] || sign.label?.[language]?.trim(), `${sign.sign_code} needs an explicit ${language} name`);
      assert.equal(reference.spoken(sign, language), sign.speech?.[language]?.trim() || null);
    }
    if (reference.languages.some(language => reference.spoken(sign, language))) announced++;
  }

  const reversed = { ...catalog, signs: [...catalog.signs].reverse() };
  assert.deepEqual(reference.signs(reversed), signs);
  const example = signs.find(sign => sign.speech?.en);
  assert(reference.signs(catalog, example.speech.en).some(sign => sign.class_id === example.class_id));
  assert(reference.signs(catalog, example.sign_code).some(sign => sign.class_id === example.class_id));

  if (country === 'DE') {
    for (const [query, code, name, english] of [
      ['hazard:decline', 'DE:108', 'Gefälle', 'Steep descent'],
      ['hazard:incline', 'DE:110', 'Steigung', 'Steep ascent'],
      ['DE:101-15', 'DE:101-15', 'Steinschlag rechts', 'Rockfall on right'],
      ['DE:156-10', 'DE:156-10', 'Bahnübergang mit dreistreifiger Bake', 'Railway crossing with three-stripe beacon'],
    ]) {
      const [sign] = reference.signs(catalog, query, labels, translations);
      assert.equal(sign.sign_code, code);
      assert.equal(reference.displayName(sign, 'de', labels, translations), name);
      assert.equal(reference.displayName(sign, 'en', labels, translations), english);
      assert.equal(reference.spoken(sign, 'de'), null);
    }
    assert.equal(reference.signs(catalog, 'stenras från höger', labels, translations)[0].sign_code, 'DE:101-15');
  }
}
assert.equal(reference.spoken({ label: { en: 'Display name only' } }, 'en'), null);
console.log(`PASS: ${total} catalog entries across five countries, ${announced} with announcements. All display names, artwork files and the four German examples verified.`);
