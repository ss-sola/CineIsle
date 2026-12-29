function publicHost(value){
  return typeof value==='string' && /^(?:[a-z0-9][a-z0-9-]*\.)+[a-z]{2,}$/.test(value) &&
    !/\.(?:internal|local|localhost|onion|invalid|lan|home)$/.test(value)
}
import {readFile, writeFile} from 'node:fs/promises'
import {validateManifest, validateMediaTarget, validateDetail} from '../javascript/source-api.mjs'

// Reviewed first-party catalog inputs only. An imported manifest has no
// relation to these bundled providers, even if it uses the same API shape.
const parse = async name => JSON.parse(await readFile(new URL('../../plugins/'+name,import.meta.url),'utf8'))
const bundles = []
for (const id of ['blender','morevna','nfaj']) {
  const manifest = await parse(id+'/manifest.json')
  const entries = await parse(id+'/catalog.json')
  validateManifest(manifest)
  if (!entries.length || entries.length>50 || new Set(entries.map(v=>v.id)).size!==entries.length)
    throw new Error('Invalid catalog: '+id)
  for(const video of entries) {
    validateDetail(video, manifest, video.id)
    const grants = new Set()
    for(const line of video.lines) for (const ep of line.episodes) {
      const {path,host,type,downloadAllowed} = ep.file
      if (!path.startsWith('/') || path.includes('//') || /[?#%\\\x00-\x1f]/.test(path) ||
          path.split('/').some(part=>part==='.'||part==='..') ||
          !publicHost(host) ||
          !(type==='mp4'&&path.endsWith('.mp4')||type==='dash'&&path.endsWith('.mpd')))
        throw new Error('Invalid public file path: '+id)
      if (ep.file.replica != null && (type!=='mp4' || ep.file.replica===host ||
          !publicHost(ep.file.replica)))
        throw new Error('Invalid replica: '+id)
      const url = new URL(path,'https://'+host).href
      validateMediaTarget({kind:'media',url,type,downloadAllowed},manifest)
      grants.add(downloadAllowed)
    }
    if(grants.size!==1) throw new Error('Inconsistent download rights: '+id)
  }
  bundles.push({manifest,entries})
}
// Regression fixtures only. Never copy a catalog into the application.
console.log('Validated historical plugin fixtures: '+bundles.map(b=>b.manifest.name+' ('+b.entries.length+')').join(', '))
