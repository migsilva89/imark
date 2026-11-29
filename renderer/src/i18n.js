// The page's interface text. English is the source: a key is the English text
// as the code writes it, and a key the table lacks shows as written.
//
// The native side chooses the language — macOS matches the person's preferred
// languages against the app's .lproj folders — and sends the table for it from
// the same Support/Localizations/<code>.json the app's own controls use. So the
// page carries no translations and knows no language list: adding a language is
// adding one file.
//
// Kept on the page's global object rather than in this module: the Live
// editor's diagram script is a bundle of its own, with its own copy of this
// file, and reads the table the editor's bundle was given.
const state = (globalThis.imarkInterface ??= { table: {} })

export function setLanguage(preferred = 'en', strings = null) {
  const usable = strings && typeof strings === 'object' && Object.keys(strings).length > 0
  state.table = usable ? strings : {}
  if (typeof document !== 'undefined') document.documentElement.lang = usable ? preferred || 'en' : 'en'
}

export function t(key, values = {}) {
  const template = Object.hasOwn(state.table, key) ? state.table[key] : key
  return template.replace(/\{(\w+)\}/g, (match, name) =>
    Object.hasOwn(values, name) ? String(values[name]) : match)
}
