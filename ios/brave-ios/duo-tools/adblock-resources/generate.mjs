// Brave Duo: builds the same resources.json Brave's component packager ships
// (brave/brave-core-crx-packager lib/adBlockRustUtils.js generateResources), from the same
// pinned brave/uBlock commit. Usage: node generate.mjs <uBlock checkout> <output folder>
import { uBlockResources } from 'adblock-rs'
import fs from 'node:fs'
import path from 'node:path'
import { pathToFileURL } from 'node:url'

const uBlock = path.resolve(process.argv[2] ?? 'uBlock')
// Output folder. Brave Duo bundles uBO's part; the app adds Brave's own resources (fetched fresh)
// in between, in the packager's order: uBO resources, Brave resources, uBO scriptlets.
const outDir = path.resolve(process.argv[3] ?? '.')
const { builtinScriptlets } = await import(pathToFileURL(path.join(uBlock, 'src/js/resources/scriptlets.js')))
const names = new Set(builtinScriptlets.map(s => s.name))
for (const s of builtinScriptlets) for (const d of s.dependencies ?? []) if (!names.has(d)) console.warn(`missing dependency ${d} of ${s.name}`)
const ubo = builtinScriptlets.map(s => ({
  name: s.name, aliases: s.aliases ?? [], kind: { mime: 'application/javascript' },
  content: Buffer.from(s.fn.toString()).toString('base64'), dependencies: s.dependencies ?? []
}))
const resources = uBlockResources(path.join(uBlock, 'src/web_accessible_resources'), path.join(uBlock, 'src/js/redirect-resources.js'))
  .filter(r => r.name !== 'google-ima-dai.js')
fs.writeFileSync(path.join(outDir, 'ubo-resources.json'), JSON.stringify(resources))
fs.writeFileSync(path.join(outDir, 'ubo-scriptlets.json'), JSON.stringify(ubo))
console.log(`${resources.length} uBO resources, ${ubo.length} uBO scriptlets -> ${outDir}`)
