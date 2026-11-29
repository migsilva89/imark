#!/usr/bin/env node
// Support/localize.mjs: a language is one file, a missing translation never
// fails, a broken one always does.
//
//   node Support/test-localize.mjs

import { execFileSync, spawnSync } from 'node:child_process'
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..')
const SCRIPT = join(ROOT, 'Support/localize.mjs')
const work = mkdtempSync(join(tmpdir(), 'imark-test-localize-'))
let failed = 0
const check = (name, ok) => {
  if (!ok) failed++
  console.log(`${ok ? 'OK  ' : 'FAIL'} ${name}`)
}
const run = (dir, ...args) => spawnSync('node', [SCRIPT, ...args], {
  encoding: 'utf8',
  env: { ...process.env, IMARK_LOCALIZATIONS: dir },
})
const read = (path) => JSON.parse(execFileSync('plutil', ['-convert', 'json', '-o', '-', path], { encoding: 'utf8' }))

try {
  // A French that knows two of the app's strings, and nothing else.
  const good = join(work, 'good')
  mkdirSync(good)
  writeFileSync(join(good, 'fr.json'), JSON.stringify({ File: 'Fichier', '%@ of %@': '%@ sur %@', '{count} comments': '{count} commentaires' }))
  const resources = join(work, 'Resources')
  mkdirSync(resources)
  const plist = join(work, 'Info.plist')
  copyFileSync(join(ROOT, 'Support/Imark-Info.plist'), plist)

  const built = run(good, 'build', resources, plist)
  check('aNewLanguageIsOneFile', built.status === 0 && read(join(resources, 'fr.lproj/Localizable.strings')).File === 'Fichier')
  check('englishHasAnEmptyTable', JSON.stringify(read(join(resources, 'en.lproj/Localizable.strings'))) === '{}')
  check('theBundleListsEveryLanguage', JSON.stringify(read(plist).CFBundleLocalizations) === '["en","fr"]')

  const partial = run(good, 'check')
  check('missingTranslationsAreReportedNotFailed', partial.status === 0 && /fr: \d+\/\d+ translated/.test(partial.stdout) && /show in English/.test(partial.stdout))

  // Numbered arguments may move; a typed one may not change, numbered or not.
  const reordered = join(work, 'reordered')
  mkdirSync(reordered)
  writeFileSync(join(reordered, 'fr.json'), JSON.stringify({ '%@ of %@': '%2$@ sur %1$@', '%@ words · %d': '%1$@ mots · %2$d' }))
  check('numberedArgumentsMayBeReordered', run(reordered, 'check').status === 0)

  // Broken files, one problem each.
  const cases = {
    wrongPrintf: { 'fr.json': { '%@ of %@': '%@ sur' } },
    swappedTypes: { 'fr.json': { '%@ words · %d': '%d mots · %@' } },
    wrongPosition: { 'fr.json': { '%@ words · %d': '%2$@ mots · %1$d' } },
    wrongSlot: { 'fr.json': { '{count} comments': '{n} commentaires' } },
    emptyValue: { 'fr.json': { File: ' ' } },
    notJSON: { 'fr.json': '{ File: ' },
    englishFile: { 'en.json': { File: 'File' } },
    badCode: { 'French.json': { File: 'Fichier' } },
  }
  for (const [name, files] of Object.entries(cases)) {
    const dir = join(work, name)
    mkdirSync(dir)
    for (const [file, body] of Object.entries(files)) writeFileSync(join(dir, file), typeof body === 'string' ? body : JSON.stringify(body))
    const result = run(dir, 'check')
    check(`fails on ${name}`, result.status !== 0 && /error:/.test(result.stderr))
  }

  // A packaged app carries exactly the shipped languages, in both bundles: a
  // test fixture staged into either one is refused.
  const none = join(work, 'none')
  mkdirSync(none)
  const app = join(work, 'Imark.app')
  const appex = join(app, 'Contents/PlugIns/ImarkQuickLook.appex')
  for (const [bundle, source] of [[app, 'Support/Imark-Info.plist'], [appex, 'Support/QuickLook-Info.plist']]) {
    mkdirSync(join(bundle, 'Contents/Resources'), { recursive: true })
    copyFileSync(join(ROOT, source), join(bundle, 'Contents/Info.plist'))
    run(none, 'build', join(bundle, 'Contents/Resources'), join(bundle, 'Contents/Info.plist'))
  }
  check('anEnglishOnlyAppPasses', run(none, 'check', '--app', app).status === 0)
  const fixtures = join(ROOT, 'Support/fixtures/localization')
  run(fixtures, 'build', join(appex, 'Contents/Resources'), join(appex, 'Contents/Info.plist'))
  const leaked = run(none, 'check', '--app', app)
  check('aFixtureInQuickLookIsRefused', leaked.status !== 0 && /ImarkQuickLook\.appex.*en, fr/.test(leaked.stderr))
  check('appNeedsAPath', run(none, 'check', '--app').status !== 0)

  // The real files: well formed, whatever they cover.
  check('theShippedFilesAreWellFormed', run(join(ROOT, 'Support/Localizations'), 'check').status === 0)
} finally {
  rmSync(work, { recursive: true, force: true })
}

console.log(failed ? `\n${failed} failing` : '\nall good')
process.exit(failed ? 1 : 0)
