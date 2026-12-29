// Offline checks. No app accounts, network, Flutter SDK or installed media
// player are required. --types additionally needs an existing tsc on PATH.
import { spawnSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { readFileSync, readdirSync, mkdirSync, mkdtempSync, unlinkSync, rmdirSync, writeFileSync } from 'node:fs'
import { join, relative } from 'node:path'

const root = fileURLToPath(new URL('../../', import.meta.url))
const run = (name, args) => {
  const result = spawnSync(name, args, { cwd: root, stdio: 'inherit', windowsHide: true })
  if (result.error) throw result.error
  if (result.status !== 0) throw new Error('Failed: ' + name + ' (exit ' + result.status + ')')
}
const tests = ['sdk/javascript', 'scripts/direct-play', 'scripts/qa']
  .flatMap(dir => readdirSync(join(root, dir)).filter(s => s.endsWith('.test.mjs')).map(s => dir + '/' + s))
  .sort()
if (!tests.includes('scripts/qa/contract.test.mjs')) throw new Error('Regression suite not found')
run(process.execPath, ['sdk/cli/build-open-catalogs.mjs', '--check'])
run(process.execPath, ['--test', ...tests])

if (process.argv.includes('--types')) {
  const d = join(root, 'scripts/qa/build')
  mkdirSync(d, {recursive: true})
  const tmp = mkdtempSync(join(d, 'types-'))
  const file = join(tmp, 'fixture.ts')
  // Assign the literal to the contract. Avoid casting JSON data, which hides
  // mismatches such as a number where a provider uses an opaque string ID.
  const raw = JSON.parse(readFileSync(join(root, 'docs/CineIsle-sources.json'), 'utf8'))
  const code = "import type {SampleBundle} from '../../../../docs/source-api-v1'\n" +
    'export const fixture: SampleBundle = ' + JSON.stringify(raw, null, 2)
  writeFileSync(file, code, {flag:'wx'})
  try {
    const args = ['--strict','--noEmit','--target','es2022','--skipLibCheck','--module','esnext',
      '--moduleResolution','bundler','scripts/qa/contracts.ts',relative(root, file)]
    if (process.platform === 'win32') run('cmd.exe', ['/d','/c','tsc.cmd',...args])
    else run('tsc', args)
    console.log('PASS TypeScript contracts and standard source fixtures')
  } finally {
    unlinkSync(file)
    rmdirSync(tmp)
  }
}
