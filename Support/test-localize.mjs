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

  // Broken files, one problem each.
  const cases = {
    wrongPrintf: { 'fr.json': { '%@ of %@': '%@ sur' } },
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

  // The real files: well formed, whatever they cover.
  check('theShippedFilesAreWellFormed', run(join(ROOT, 'Support/Localizations'), 'check').status === 0)
} finally {
  rmSync(work, { recursive: true, force: true })
}

console.log(failed ? `\n${failed} failing` : '\nall good')
process.exit(failed ? 1 : 0)
