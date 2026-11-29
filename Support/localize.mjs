#!/usr/bin/env node
// Interface translations: one file per language, Support/Localizations/<code>.json.
//
// English is the source, so it has no file. A key is the English text exactly
// as the code writes it — NSLocalizedString("…") in Swift, t('…') on the page —
// and a key a translation lacks shows in English. A translation therefore never
// blocks a change: a new string ships in English until somebody translates it.
//
//   node Support/localize.mjs build <Resources> <Info.plist>
//       Writes <code>.lproj/Localizable.strings for every file, an empty
//       en.lproj, and CFBundleLocalizations. The page gets its table from the
//       native side at render time, so it needs no copy of its own.
//
//   node Support/localize.mjs check [--app dist/Imark.app] [--verbose]
//       Fails only on a broken file: not JSON, an empty translation, or
//       placeholders that differ from the key's. Missing and stale keys, and
//       literals that look like interface text but are not wrapped, are
//       reported and never fail. With --app, also fails when the packaged
//       tables are not the ones these files make.

import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { basename, dirname, join, relative } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..')
const DIR = process.env.IMARK_LOCALIZATIONS || join(ROOT, "Support/Localizations")
const CODE = /^[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*$/

// printf conversions as Foundation reads them, positional or not, and the
// page's {name} slots.
const PRINTF = /%(?:\d+\$)?[-+#0]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j|L)?[@dDiuUxXoOfFeEgGcCsSpaA%]/g
// Each argument by the position it reads, so a translation may reorder them
// with %1$@ / %2$@ but not swap a %@ for a %d, or move one without numbering it.
const printf = (text) => {
  let next = 0
  return (text.match(PRINTF) ?? []).filter((p) => p !== '%%').map((p) => {
    const position = p.match(/^%(\d+)\$/)
    return `${position ? Number(position[1]) : ++next}:${p.replace(/^%\d+\$/, '%')}`
  }).sort()
}
const slots = (text) => [...new Set(text.match(/\{\w+\}/g) ?? [])].sort()
const same = (a, b) => a.length === b.length && a.every((x, i) => x === b[i])

/** Every language file, read and checked. Problems come back, not thrown. */
export function languages() {
  const found = []
  const problems = []
  let files = []
  try { files = readdirSync(DIR).filter((f) => f.endsWith('.json')).sort() } catch { /* none yet */ }
  for (const file of files) {
    const code = basename(file, '.json')
    const where = `Support/Localizations/${file}`
    if (!CODE.test(code) || code === 'en') {
      problems.push(`${where}: "${code}" is not a language code Imark can ship (and English needs no file)`)
      continue
    }
    let table
    try { table = JSON.parse(readFileSync(join(DIR, file), 'utf8')) } catch (error) {
      problems.push(`${where}: not valid JSON (${error.message})`)
      continue
    }
    if (!table || typeof table !== 'object' || Array.isArray(table)) {
      problems.push(`${where}: should be one object of "English": "translation"`)
      continue
    }
    for (const [key, value] of Object.entries(table)) {
      if (typeof value !== 'string' || !value.trim()) problems.push(`${where}: empty translation for "${key}"`)
      else if (!same(printf(key), printf(value))) problems.push(`${where}: "${key}" and its translation take different % arguments`)
      else if (!same(slots(key), slots(value))) problems.push(`${where}: "${key}" and its translation take different {names}`)
    }
    found.push({ code, table })
  }
  return { found, problems }
}

// ------------------------------------------------------------------ build

function build(resources, plist) {
  const { found, problems } = languages()
  if (problems.length) fail(problems)
  const scratch = mkdtempSync(join(tmpdir(), 'imark-localize-'))
  try {
    for (const { code, table } of [{ code: 'en', table: {} }, ...found]) {
      const json = join(scratch, `${code}.json`)
      writeFileSync(json, JSON.stringify(table))
      mkdirSync(join(resources, `${code}.lproj`), { recursive: true })
      // A .strings file may be a property list, which is what Xcode makes of
      // them too; plutil writes it, so nothing here escapes by hand.
      execFileSync('plutil', ['-convert', 'binary1', '-o', join(resources, `${code}.lproj/Localizable.strings`), json])
    }
  } finally {
    rmSync(scratch, { recursive: true, force: true })
  }
  const codes = JSON.stringify(['en', ...found.map((l) => l.code)])
  execFileSync('plutil', ['-replace', 'CFBundleLocalizations', '-json', codes, plist])
}

// ------------------------------------------------------------------ check

function walk(dir, ext, out = []) {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    if (entry.name === 'node_modules' || entry.name.startsWith('.')) continue
    const path = join(dir, entry.name)
    if (entry.isDirectory()) walk(path, ext, out)
    else if (ext.some((e) => entry.name.endsWith(e))) out.push(path)
  }
  return out
}

const unescapeLiteral = (body) => body.replace(/\\(u\{[0-9a-fA-F]+\}|.)/g, (_, c) =>
  c.startsWith('u{') ? String.fromCodePoint(parseInt(c.slice(2, -1), 16))
    : c === 'n' ? '\n' : c === 't' ? '\t' : c)

/** The keys the code asks for, and literals that look like unwrapped interface text. */
export function sourceKeys() {
  const keys = new Map()
  const unwrapped = []
  const note = (key, file) => { if (!keys.has(key)) keys.set(key, relative(ROOT, file)) }
  const SWIFT_UI = /(?:withTitle:|labelWithString:|\btitle:|toolTip =|placeholderString =|messageText =|informativeText =|stringValue =|flash\(|onNotice\?\()\s*"([A-Z][^"\\]*[a-z][^"\\]*)"/
  const WEB_UI = /(?:textContent|\.title|placeholder)\s*=\s*'([A-Z][^'\\]*[a-z][^'\\]*)'|setAttribute\('(?:aria-label|title)',\s*'([A-Z][^']*)'/
  for (const file of walk(join(ROOT, 'Sources'), ['.swift'])) {
    readFileSync(file, 'utf8').split('\n').forEach((line, i) => {
      if (/^\s*\/\//.test(line)) return
      for (const m of line.matchAll(/NSLocalizedString\(\s*"((?:\\.|[^"\\])*)"/g)) note(unescapeLiteral(m[1]), file)
      const ui = line.match(SWIFT_UI)
      if (ui && ui[1] !== "Imark" && !line.includes("NSLocalizedString")) unwrapped.push(`${relative(ROOT, file)}:${i + 1}  "${ui[1]}"`)
    })
  }
  for (const file of walk(join(ROOT, 'renderer/src'), ['.js'])) {
    readFileSync(file, 'utf8').split('\n').forEach((line, i) => {
      if (/^\s*\/\//.test(line)) return
      for (const m of line.matchAll(/\bt\(\s*(['"])((?:\\.|(?!\1)[^\\])*)\1/g)) note(unescapeLiteral(m[2]), file)
      if (/\bt\(\s*`[^`]*\$\{/.test(line)) unwrapped.push(`${relative(ROOT, file)}:${i + 1}  a key built at run time, which no translation file can list`)
      const ui = line.match(WEB_UI)
      if (ui && !/\bt\(/.test(line)) unwrapped.push(`${relative(ROOT, file)}:${i + 1}  '${ui[1] ?? ui[2]}'`)
    })
  }
  return { keys, unwrapped }
}

function packaged(bundle, code) {
  const path = join(bundle, `Contents/Resources/${code}.lproj/Localizable.strings`)
  try { return JSON.parse(execFileSync('plutil', ['-convert', 'json', '-o', '-', path], { encoding: 'utf8' })) } catch { return null }
}

function check(args) {
  const verbose = args.includes('--verbose')
  const appAt = args.indexOf('--app')
  const { found, problems } = languages()
  const { keys, unwrapped } = sourceKeys()

  if (appAt >= 0) {
    const app = args[appAt + 1]
    if (!app || app.startsWith('--')) fail(['usage: localize.mjs check --app <Imark.app>'])
    const expected = ['en', ...found.map((l) => l.code)].sort()
    for (const bundle of [app, join(app, 'Contents/PlugIns/ImarkQuickLook.appex')]) {
      // Exactly these languages, and nothing staged for a test riding along.
      let lproj = []
      try { lproj = readdirSync(join(bundle, 'Contents/Resources')).filter((f) => f.endsWith('.lproj')).map((f) => basename(f, '.lproj')).sort() } catch { /* reported below */ }
      if (JSON.stringify(lproj) !== JSON.stringify(expected))
        problems.push(`${relative(ROOT, bundle) || bundle}: carries ${lproj.join(', ') || 'no'} .lproj, expected ${expected.join(', ')}`)
      let listed = null
      try { listed = JSON.parse(execFileSync('plutil', ['-extract', 'CFBundleLocalizations', 'json', '-o', '-', join(bundle, 'Contents/Info.plist')], { encoding: 'utf8' })) } catch { /* reported below */ }
      if (!Array.isArray(listed) || JSON.stringify([...listed].sort()) !== JSON.stringify(expected))
        problems.push(`${relative(ROOT, bundle) || bundle}: CFBundleLocalizations is ${JSON.stringify(listed)}, expected ${JSON.stringify(expected)}`)
      for (const { code, table } of [{ code: 'en', table: {} }, ...found]) {
        const actual = packaged(bundle, code)
        if (!actual || JSON.stringify(Object.entries(actual).sort()) !== JSON.stringify(Object.entries(table).sort()))
          problems.push(`${relative(ROOT, bundle) || bundle}: ${code}.lproj is missing or stale — run build.sh`)
      }
    }
  }

  console.log(`${keys.size} strings in the code; English is the source.`)
  for (const { code, table } of found) {
    const missing = [...keys.keys()].filter((k) => !(k in table))
    const stale = Object.keys(table).filter((k) => !keys.has(k))
    const done = keys.size - missing.length
    console.log(`${code}: ${done}/${keys.size} translated (${Math.round((done / Math.max(keys.size, 1)) * 100)}%)` +
      `${missing.length ? `, ${missing.length} show in English` : ''}${stale ? `${stale.length ? `, ${stale.length} no longer used` : ''}` : ''}`)
    if (verbose) {
      for (const k of missing) console.log(`  missing  ${JSON.stringify(k)}  (${keys.get(k)})`)
      for (const k of stale) console.log(`  unused   ${JSON.stringify(k)}`)
    }
  }
  if (unwrapped.length) {
    console.log(`${unwrapped.length} literal${unwrapped.length === 1 ? '' : 's'} that look like interface text but are not translatable:`)
    for (const u of unwrapped) console.log(`  ${u}`)
  }
  if (problems.length) fail(problems)
  console.log('PASS: every language file is well formed' + (appAt >= 0 ? ', and the app carries them' : ''))
}

function fail(problems) {
  for (const p of problems) console.error(`error: ${p}`)
  process.exit(1)
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const [command, ...rest] = process.argv.slice(2)
  if (command === 'build' && rest.length === 2) build(rest[0], rest[1])
  else if (command === 'check') check(rest)
  else fail(['usage: localize.mjs build <Resources> <Info.plist> | check [--app <Imark.app>] [--verbose]'])
}
