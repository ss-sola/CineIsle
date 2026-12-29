import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {play} from '../../sdk/javascript/direct-play.mjs'
import {speedBadge, badgeText} from '../../sdk/javascript/playback-speed.mjs'
import {makeSession} from '../direct-play/session.mjs'

const read = path => readFileSync(new URL('../../' + path, import.meta.url),'utf8')
const {manifests,samples}=JSON.parse(read('docs/CineIsle-sources.json'))
const expectedSites = [
  ['cycani','org.cycani.web','www.cycani.org'],
  ['yhdmtv','cc.yhdmtv.web','www.yhdmtv.cc'],
  ['mutedm','com.mutedm.web','www.mutedm.com'],
]
const fixture = id => {
  const detail=samples.find(s=>s.pluginId===id),manifest=manifests.find(m=>m.id===id)
  const line=detail.lines[0]
  const input={videoId:detail.id,lineId:line.id,episodeId:line.episodes[0].id}
  return {detail,manifest,line,input}
}
const {detail,manifest,line,input}=fixture('cc.yhdmtv.web')
const media='https://media.example.org/fixture.m3u8'
const page=line.episodes[0].pageUrl
const currentView = {page,requests:[{url:media,status:200}]}

test('QA01 published manifests match checked-in sites, with no web download grant',()=>{
  assert.equal(samples.length,3)
  assert.equal(manifests.length,3)
  for(const [dir,id,host] of expectedSites){
    const file=JSON.parse(read('plugins/'+dir+'/manifest.json'))
    const source=fixture(id)
    assert.deepEqual(file,source.manifest)
    assert.equal(file.type,'web')
    assert.equal('permissions' in file,false)
    assert.deepEqual(file.capabilities,['search','detail','play'])
    assert.equal(file.baseUrl,'https://'+host+'/')
    assert.equal(file.play.kind,'media')
    assert.equal(source.detail.complete,true)
  }
})

test('QA02 snapshot holds only public page references and preserves opaque IDs',()=>{
  const all = new Set()
  for(const [,id,host] of expectedSites){
    const {detail,manifest} = fixture(id)
    assert.equal(detail.detailUrl,manifest.baseUrl.slice(0,-1)+manifest.detail.prefix+detail.id)
    for(const line of detail.lines){
      const seen=new Set()
      assert.equal(line.episodes.length,28)
      for(const [i,ep] of line.episodes.entries()){
        assert.equal(ep.number,i+1)
        assert.equal(typeof ep.id,'string')
        assert(!seen.has(ep.id))
        seen.add(ep.id)
        const url=new URL(ep.pageUrl)
        assert.equal(url.protocol,'https:')
        assert.equal(url.hostname,host)
        assert(!url.username && !url.password && !url.hash && !url.port)
        assert(url.pathname.startsWith(manifest.play.prefix))
        assert(!/\.(m3u8|mp4)$/i.test(url.pathname))
        assert([...url.searchParams.keys()].every(k=>k==='from'))
        assert.equal(url.pathname.split('/').at(-1),ep.id)
        assert(!all.has(url.href))
        all.add(url.href)
      }
    }
  }
  assert.equal(all.size,112)
  assert.deepEqual(line.episodes.slice(0,3).map(e=>e.id),['367','377','363'])
  const mute=fixture('com.mutedm.web').detail
  assert.equal(mute.lines.length,2)
  for(const [label,id] of [['M1','2'],['M2','1']]){
    const l=mute.lines.find(l=>l.name===label)
    assert.equal(l.id,id)
    assert.equal(new URL(l.episodes[6].pageUrl).pathname,'/video/2383/play/'+id+'/7')
  }
})

test('QA03 pre-cancelled requests never enter an observer or decoder',async()=>{
  let visited=0
  const r=await play(input,{
    detail,manifest,signal:AbortSignal.abort(),
    async *observe(){visited++;yield currentView},
    async openFirstFrame(){visited++;return true}
  })
  assert.deepEqual(r,{ok:false,error:{code:'CANCELLED'}})
  assert.equal(visited,0)
})

test('QA04 cancellation during open discards even a late first-frame confirmation',async()=>{
  const controller=new AbortController()
  const r=await play(input,{
    detail,manifest,signal:controller.signal,
    async *observe(){yield currentView},
    async openFirstFrame(){controller.abort();return true}
  })
  assert.equal(r.error.code,'CANCELLED')
})

test('QA05 page URLs, HTTP errors, inaccessible pages and mismatched episodes never reach decoder',async()=>{
  let count=0
  const r=await play(input,{
    detail,manifest,
    async *observe(){
      yield {...currentView,page:line.episodes[1].pageUrl}
      yield {page,video:[page,'blob:'+media,media.replace('.m3u8','.html')],
        requests:[{url:media,status:403},{url:media,status:429}]}
    },
    async openFirstFrame(){count++;return true},
  })
  assert.equal(r.error.code,'NO_MEDIA')
  assert.equal(count,0)
})

test('QA06 same expired candidate is attempted once, distinct refresh needs decoder success',async()=>{
  let calls=0
  const old=media+'?token=expired-demo',fresh=media+'?token=refreshed-demo'
  const r=await play(input,{
    detail,manifest,
    async *observe(){for(const url of [old,old,fresh])yield {page,requests:[{url,status:200}]}},
    async openFirstFrame(target){calls++;return target.url===fresh}
  })
  assert.equal(r.ok,true)
  assert.equal(calls,2)
  assert(r.data.url===fresh)
})

test('QA07 decoder errors are sanitized, credentials are not copied to a public failure',async()=>{
  const r=await play(input,{
    detail,manifest,
    async *observe(){yield currentView},
    async openFirstFrame(){throw new Error('Cookie: example; Authorization: Bearer fake; token=demo-only')},
  })
  assert.deepEqual(r,{ok:false,error:{code:'UNAVAILABLE'}})
})

test('QA08 player exchange requires native READY and ignores a cancelled stale response',async()=>{
  const calls=[]
  const session=makeSession({
    detail,manifest,line,
    async *observe(url){yield {...currentView,page:url}},
    send:parts=>calls.push(parts.slice(0,2)),
  })
  const turn=()=>new Promise(r=>setImmediate(r))
  const first=session.receive('LOAD 10 1')
  await turn()
  session.receive('CANCEL 10')
  await first
  let accepted=false
  const second=session.receive('LOAD 11 3').then(()=>{accepted=true})
  await turn()
  session.receive('READY 10')
  await turn()
  assert.equal(accepted,false)
  session.receive('READY 11')
  await second
  assert.deepEqual(calls,[['MEDIA',10],['MEDIA',11]])
  session.close()
})

const at=1_800_000_000_000
const scope={sourceId:'a',platform:'win',quality:'1080p',network:'wifi',startMode:'cold',version:'1.1.0'}
const events=Array.from({length:10},(_,i)=>({
  ...scope,at:at-i,origin:'host',userInitiated:true,kind:'media',framePresented:true,attemptId:String(i),
  firstFrameMs:1000,watchMs:12000,stallMs:0,lineId:i<5?'a':'b',outcome:'played'
}))

test('QA09 source gets a grade at the boundary while each undersampled line is hidden',()=>{
  assert.equal(speedBadge(events,scope,at).label,'极速')
  const rows=[
    [events, {...scope,lineId:'a'}],
    [events, {...scope,lineId:'b'}],
    [events.slice(0,9), scope],
    [events.map((x,i)=>i===0?{...x,watchMs:11999}:x),scope],
    [events.map((x,i)=>i===0?{...x,attemptId:'1'}:x),scope],
    [events.map((x,i)=>i===0?{...x,framePresented:false}:x),scope],
    [events.map((x,i)=>i===0?{...x,outcome:'login'}:x),scope],
  ]
  for(const [history,key] of rows){
    assert.equal(speedBadge(history,key,at),null)
    assert.equal(badgeText(history,key,at),'')
  }
})

test('QA10 old cohorts expire and a failed startup cannot inflate the score',()=>{
  assert(speedBadge(events,scope,at+48*3600_000))
  assert.equal(speedBadge(events,scope,at+48*3600_000+1),null)
  const history=events.map((x,i)=>({...x,watchMs:15000,outcome:i<2?'timeout':'played'}))
  const grade=speedBadge(history,scope,at)
  assert.equal(grade.failure,.2)
  assert.equal(grade.label,'不稳定')
})

