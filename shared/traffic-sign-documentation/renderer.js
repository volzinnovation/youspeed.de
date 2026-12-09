/* Read-only catalogue presentation. Announcements come from the shared speech data. */
(function (scope) {
  'use strict';
  const languages = ['en', 'fr', 'de', 'nl'];
  const languageNames = { de: 'Deutsch', en: 'English', fr: 'Français', nl: 'Nederlands' };

  function spoken(sign, language) {
    return sign.speech?.[language]?.trim() || null;
  }

  function displayName(sign, language, labels = {}, translations = {}) {
    const name = labels[sign.sign_code]?.[language] || sign.label?.[language] || sign.label?.en || sign.sign_code;
    const speed = name.startsWith(sign.sign_code + ' — ') && name.match(/ — maxspeed:(\d+)$/);
    const format = translations[language]?.speed_limit;
    return speed && format ? format.replace('{speed}', speed[1]) : name;
  }

  function signs(catalog, query = '', labels = {}, translations = {}) {
    const words = query.trim().toLocaleLowerCase().split(/\s+/).filter(Boolean);
    const entries = catalog.signs
      .filter(sign => sign.display_eligible === true && typeof sign.image_path === 'string' && sign.sign_code)
      .sort((a, b) => a.sign_code.localeCompare(b.sign_code, 'en', { numeric: true }) || a.class_id.localeCompare(b.class_id, 'en'));

    // Several model classes can describe the same national sign. Show it once,
    // retaining the existing reviewed speech rather than a silent reference alias.
    const unique = new Map();
    const score = sign => languages.filter(language => spoken(sign, language)).length;
    for (const sign of entries) {
      const previous = unique.get(sign.sign_code);
      if (!previous || score(sign) > score(previous)) unique.set(sign.sign_code, sign);
    }
    const result = [...unique.values()];
    if (!words.length) return result;
    return result.filter(sign => {
      const names = Object.keys(translations).map(language => displayName(sign, language, labels, translations));
      const search = [sign.sign_code, sign.class_id, ...Object.values(sign.label || {}),
        ...names, ...Object.values(sign.speech || {})].join(' ').toLocaleLowerCase();
      return words.every(word => search.includes(word));
    });
  }

  const api = { signs, spoken, displayName, languages };
  if (typeof module !== 'undefined') module.exports = api;
  scope.TrafficSignDocumentation = api;
  if (typeof document === 'undefined') return;

  const input = scope.trafficSignDocumentationInput;
  const locale = (input.locale || 'en').replace('_', '-');
  const lang = locale.split('-')[0];
  const { labels, translations } = input;
  const t = translations[lang] || translations.en;
  const p = input.commonTranslations[lang] || input.commonTranslations.en;
  document.documentElement.lang = locale;
  document.title = t.title;

  const el = (tag, text, className) => {
    const node = document.createElement(tag);
    if (text != null) node.textContent = text;
    if (className) node.className = className;
    return node;
  };
  const main = document.getElementById('content');
  main.append(el('h1', t.title), el('p', p.disclaimer, 'notice'), el('p', t.reference));

  const countryLabel = el('label', p.country);
  const country = el('select');
  country.id = 'country';
  countryLabel.append(country);
  main.append(countryLabel);
  const names = new Intl.DisplayNames([locale], { type: 'region' });
  const catalogs = input.catalogs.slice().sort((a, b) => names.of(a.country).localeCompare(names.of(b.country), locale));
  for (const catalog of catalogs) {
    const option = el('option', names.of(catalog.country));
    option.value = catalog.country;
    country.append(option);
  }
  country.value = catalogs.some(catalog => catalog.country === input.activeCountry) ? input.activeCountry : 'DE';

  const searchLabel = el('label', t.search);
  const search = el('input', null, 'search');
  search.type = 'search';
  search.id = 'search';
  search.autocomplete = 'off';
  search.setAttribute('autocapitalize', 'none');
  search.spellcheck = false;
  searchLabel.append(search);
  main.append(searchLabel);
  const count = el('p', null, 'count');
  count.setAttribute('aria-live', 'polite');
  const cards = el('section', null, 'cards');
  cards.id = 'signs';
  main.append(count, cards);

  function render() {
    cards.replaceChildren();
    const catalog = catalogs.find(catalog => catalog.country === country.value);
    const entries = signs(catalog, search.value, labels, translations);
    count.textContent = names.of(country.value) + ' · ' + entries.length;
    for (const sign of entries) {
      const card = el('article', null, 'sign');
      const heading = displayName(sign, lang, labels, translations);
      const image = el('img');
      image.src = input.images[sign.image_path];
      image.alt = heading;
      image.loading = 'lazy';
      image.width = 104;
      image.height = 104;
      card.append(image, el('h2', heading), el('code', sign.sign_code));
      if (sign.pictogram_kind === 'example') card.append(el('p', t.example));

      const list = el('dl');
      list.setAttribute('aria-label', t.names);
      const hasAnnouncement = languages.some(language => spoken(sign, language));
      for (const language of languages) {
        const name = displayName(sign, language, labels, translations);
        const announcement = spoken(sign, language);
        const term = el('dt', languageNames[language]);
        term.lang = language;
        const value = el('dd');
        const translatedName = el('span', name);
        translatedName.lang = language;
        value.append(translatedName);
        if (hasAnnouncement && announcement !== name) {
          const note = el('small', null, 'announcement');
          if (announcement) {
            const phrase = el('span', announcement);
            phrase.lang = language;
            note.append(t.spoken + ' · ', phrase);
          } else {
            note.textContent = t.silent;
          }
          value.append(note);
        }
        list.append(term, value);
      }
      card.append(list);
      if (!hasAnnouncement) card.append(el('p', t.silent, 'announcement'));
      cards.append(card);
    }
  }

  country.addEventListener('change', () => { search.value = ''; render(); });
  search.addEventListener('input', render);
  search.addEventListener('keydown', event => { if (event.key === 'Enter') search.blur(); });
  render();
})(typeof globalThis !== 'undefined' ? globalThis : this);
