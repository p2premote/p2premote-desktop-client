import { spawnSync } from 'node:child_process'
import { cp, mkdir, readFile, readdir, rm } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'
import path from 'node:path'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const client = path.join(root, 'flutter_client')
const output = path.join(client, 'build', 'web')
if (process.env.P2PREMOTE_SKIP_WEB_BUILD !== '1') {
  const flutter = process.env.FLUTTER || (process.platform === 'win32' ? 'flutter.bat' : 'flutter')
  const options = { cwd: client, shell: process.platform === 'win32' }
  const version = spawnSync(flutter, ['--suppress-analytics', '--version', '--machine'], { ...options, encoding: 'utf8' })
  if (version.error) throw version.error
  const jsonStart = version.stdout.indexOf('{')
  const jsonEnd = version.stdout.lastIndexOf('}')
  const versionInfo = jsonStart >= 0 && jsonEnd > jsonStart ? JSON.parse(version.stdout.slice(jsonStart, jsonEnd + 1)) : null
  if (version.status !== 0 || versionInfo?.frameworkVersion !== '3.19.6') {
    throw new Error('Flutter Web requires Flutter 3.19.6 for the verified Windows 7 browser baseline. Set FLUTTER to its executable.')
  }
  const clientVersion = process.env.P2PREMOTE_CLIENT_VERSION || (await readFile(path.join(client, 'pubspec.yaml'), 'utf8')).match(/^version:\s*([^+\s]+)/m)[1]
  const result = spawnSync(flutter, ['build', 'web', '--release', '--web-renderer', 'html',
    '--no-web-resources-cdn', '--pwa-strategy=none', `--dart-define=P2PREMOTE_CLIENT_VERSION=${clientVersion}`], {
    ...options, stdio: 'inherit',
  })
  if (result.error) throw result.error
  if (result.status !== 0) process.exit(result.status || 1)
}
const entries = await readdir(output)
if (!entries.includes('main.dart.js')) throw new Error(`Flutter Web output is missing: ${output}`)
const destination = path.join(root, 'resources', 'web')
await mkdir(destination, { recursive: true })
for (const entry of await readdir(destination)) {
  if (entry !== '.gitignore') {
    const target = path.resolve(destination, entry)
    if (path.dirname(target) !== destination) throw new Error(`Unexpected Web resource path: ${target}`)
    await rm(target, { recursive: true, force: true })
  }
}
await cp(output, destination, { recursive: true })
console.log(`Prepared Flutter WebUI resources in ${destination}`)
