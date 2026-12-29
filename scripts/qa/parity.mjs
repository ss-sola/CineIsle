// Run both language implementations on the same deterministic inputs.
// The process receives generated examples via stdin, never a secret or URL argument.
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {fileURLToPath} from 'node:url'
import {join} from 'node:path'
import {existsSync} from 'node:fs'
import {speedBadge} from '../../sdk/javascript/playback-speed.mjs'
import {validateMediaTarget,validateManifest} from '../../sdk/javascript/source-api.mjs'

const now=1800000000000
const scope={sourceId:'film',version:'1.0.0',platform:'windows',quality:'720p',network:'wifi',startMode:'cold'}
const vectors=[]
function add(name,n,overrides=()=>({}),bucket=scope){
  const history=Array.from({length:n},(_,i)=>({
    ...scope,at:now-i,attemptId:'id'+i,lineId:'L',origin:'host',kind:'media',
    userInitiated:true,framePresented:true,outcome:'played',firstFrameMs:1000,watchMs:15000,stallMs:0,
    ...overrides(i),
  }))
  vectors.push({name,history,scope:bucket,expected:speedBadge(history,bucket,now)})
}
for(const n of [0,8,9,10,11,30,50,51,100])add('amount-'+n,n)
for(const t of [1,1000,1500,1501,2000,2999,3000,3001,4999,5000,5001,8000,12000,14999,15000,15001,19000]) {
  add('median-'+t,20,()=>({firstFrameMs:t}))
  add('tail-'+t,50,i=>({firstFrameMs:i<3?t:900}))
}
for(const failures of [1,2,3,4,7,8,50]) add('failures-'+failures,50,i=>i<failures?{outcome:'timeout',framePresented:false}:{})
for(const s of [149,150,151,299,300,301,749,750,751])add('stall-'+s,10,()=>({stallMs:s}))
for(const k of Object.keys(scope))add('separate-'+k,10,i=>i===0?{[k]:'other'}:{})
add('hidden-line',10,i=>({lineId:i<5?'L':'R'}),{...scope,lineId:'L'})
add('both-lines',10,i=>({lineId:i<5?'L':'R'}))
add('old-late-frame',10,()=>({outcome:'timeout',firstFrameMs:15001}))
add('old-genuine-timeout',10,()=>({outcome:'timeout',firstFrameMs:15001,framePresented:false}))
add('tied-duplicate',11,i=>({at:now,attemptId:i<2?'same':String(i),firstFrameMs:i===1?15000:980}))
add('watch-minimum',10,()=>({watchMs:12000}))
add('watch-too-short',10,i=>({watchMs:i?12000:11999}))
add('fresh-48h',10,i=>({at:now-48*3600000-i}))
add('old-48h',10,i=>({at:now-48*3600000-i-1}))
add('old-7d',10,i=>i===0?{at:now-7*86400000-1}:{})
add('future',10,i=>i===0?{at:now+1}:{})
add('false-frame',10,i=>i===0?{framePresented:false}:{})
add('newest-50',55,i=>({firstFrameMs:i<50?1350:9000}))
assert.equal(vectors.find(x=>x.name==='watch-too-short').expected,null)
assert.equal(vectors.find(x=>x.name==='both-lines').expected.label,'极速')

const manifest={apiVersion:1,id:'com.example.library',version:'1.0.0',type:'http',name:'Library',
  baseUrl:'https://api.example.org/v1/',
  capabilities:['search','detail','play','download']}
const media={kind:'media',type:'mp4',url:'https://cdn.example.org/clip.mp4?token=synthetic',downloadAllowed:true}
const grants=[]
for(const [name,target,m=manifest] of [
  ['granted',media],
  ['dash-stream',{kind:'media',url:'https://cdn.example.org/manifest.mpd',type:'dash'}],
  ['dash-no-download',{...media,type:'dash',url:'https://cdn.example.org/manifest.mpd'}],
  ['hls-no-download',{...media,type:'hls',url:'https://cdn.example.org/manifest.m3u8'}],
  ['not-mpd',{...media,type:'dash',downloadAllowed:false}],
  ['mpd-not-mp4',{...media,url:'https://cdn.example.org/film.mpd'}],
  ['source-only',{...media,downloadAllowed:false}],
  ['unspecified',{kind:'media',type:'mp4',url:media.url}],
  ['item-only',media,{...manifest,capabilities:['search','detail','play']}],
  ['stale',{...media,expiresAt:'2001-01-01T00:00:00Z'}],
  ['webpage',{...media,url:'https://cdn.example.org/clip.html'}],
  ['rotated-cdn',{...media,url:'https://other.example.org/clip.mp4'}],
  ['local-host',{...media,url:'https://localhost/clip.mp4'}],
  ['private-address',{...media,url:'https://192.168.0.5/clip.mp4'}],
  ['no-play',media,{...manifest,capabilities:['search','detail']}],
  ['headers',{...media,headers:{Authorization:'synthetic'}}],
  ['nonboolean',{...media,downloadAllowed:'yes'}],
  ['insecure',{...media,url:'http://cdn.example.org/clip.mp4'}],
]){
  let expected
  try{
    const verified=validateMediaTarget(target,validateManifest(m))
    expected=verified.downloadAllowed===true && m.capabilities.includes('download')
      && (!verified.expiresAt||Date.parse(verified.expiresAt)>now)
  }catch(e){expected=e.code}
  assert.equal(expected===true,['granted','rotated-cdn'].includes(name),name)
  grants.push({name,manifest:m,target,expected})
}
const input=JSON.stringify({now,vectors,grants})
if(process.argv.includes('--vectors-only')){
  console.log('JS only:',vectors.length,'speed and',grants.length,'grant vectors. Dart not executed.')
}else{
  let dart=process.env.DART_EXE||'dart'
  if(process.platform==='win32'&&!process.env.DART_EXE){
    const candidates=(spawnSync('where.exe',['dart'],{encoding:'utf8'}).stdout||'').trim().split(/\r?\n/)
    const options=candidates.flatMap(x=>/\.exe$/i.test(x)?[x]:[join(x,'../cache/dart-sdk/bin/dart.exe')])
    dart=options.find(x=>x&&existsSync(x))||'dart.exe'
  }
  const result=spawnSync(dart,[fileURLToPath(new URL('./parity.dart',import.meta.url))],{
    encoding:'utf8',input,timeout:60000,windowsHide:true,
  })
  if(result.error?.code==='ENOENT')throw Error('Set DART_EXE to the installed Dart binary, e.g. flutter/bin/cache/dart-sdk/bin/dart.exe.')
  if(result.error)throw result.error
  if(result.status!==0)throw Error('Dart parity failed\n'+result.stderr)
  console.log(result.stdout.trim())
}

