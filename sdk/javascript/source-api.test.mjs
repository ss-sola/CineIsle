import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {
  ProtocolError,validateManifest,validateDetail,validateSearchPage,validateMediaTarget,validateResponse,isSafeCatalogId
} from './source-api.mjs'

const bundle=JSON.parse(readFileSync(new URL('../../docs/CineIsle-sources.json',import.meta.url),'utf8'))
const http={
  apiVersion:1,id:'org.example.demo',name:'Demo',version:'1.0.0',type:'http',
  baseUrl:'https://api.example.org/v1/',
  capabilities:['search','detail','play','download']
}
const web=bundle.manifests[1]
const title=bundle.samples[1]
const video={type:'mp4',kind:'media',url:'https://cdn.example.org/sample.mp4'}
const fail=(fn,code)=>assert.throws(fn,e=>e instanceof ProtocolError&&(!code||e.code===code))

test('real-world fixture and three independent manifests agree',()=>{
  let checked=0
  for(const m of bundle.manifests){
    const entry=new URL('../../plugins/'+m.id.split('.')[1]+'/manifest.json',import.meta.url)
    assert.deepEqual(validateManifest(JSON.parse(readFileSync(entry,'utf8'))),m)
    const data=bundle.samples.find(d=>d.pluginId===m.id)
    const result=validateResponse({ok:true,data},'detail',m,data.id)
    assert.deepEqual(result.data,data)
    for(const line of data.lines)checked+=line.episodes.length
  }
  assert.equal(checked,112)
})

test('opaque catalog IDs stay intact, URL-shaped IDs never enter a catalog',()=>{
  const safe=["3959/153","A:A-1_2","作品:第01集","v2/episode-03","ep%2F09","abc+/XYZ==","series:01:2","100%","0007"]
  const blocked=["https://cdn.example.org/a.mp4?sig=private","  hTtPs://cdn.example.org/a.mp4  ","//cdn.example.org/movie.m3u8","cdn.example.org/path/video","content://media/42","file:///private/video.mp4","data:video/mp4;base64,private","blob:https://example.org/anon","/a.m3u8?token=private","episode&X-Amz-Signature=private","https%3A%2F%2Fcdn.example.org%2Fv.mp4","https%253A%252F%252Fcdn.example.org%252Fa.mp4","raw:https://cdn.example.org/v.mp4","line%3Ftoken%3Dprivate"]
  const build=(id,l,e)=>({id,title:'作品',complete:true,
    lines:[{id:l,name:'Line',episodes:[{id:e,title:'Episode'}]}]})
  for(const id of safe){
    assert.equal(isSafeCatalogId(id),true)
    const data=build(id,id,id)
    assert.deepEqual(validateDetail(data,http),data)
  }
  for(const id of blocked){
    assert.equal(isSafeCatalogId(id),false)
    const invalid=fn=>assert.throws(fn,e=>e.code==='INVALID_RESPONSE'&&!String(e).includes('private'))
    invalid(()=>validateSearchPage({page:1,items:[{id,title:'作品'}],hasMore:false},http))
    invalid(()=>validateDetail(build(id,'l','e'),http))
    invalid(()=>validateDetail(build('v',id,'e'),http))
    invalid(()=>validateDetail(build('v','l',id),http))
  }
})

test('the new format has no permission block and old files cannot add new capabilities',()=>{
  const legacy={navigate:[new URL(web.baseUrl).hostname],images:[],media:['cdn.example.org']}
  assert.deepEqual(validateManifest({...web,permissions:legacy}),web)
  fail(()=>validateManifest({...web,permissions:{...legacy,media:[]}}))
  for(const capabilities of [[],['search'],['detail','play'],['search','detail'],['play']]){
    fail(()=>validateManifest({...web,capabilities}))
    fail(()=>validateManifest({...http,capabilities}))
  }
  fail(()=>validateManifest({...web,search:undefined}))
  fail(()=>validateManifest({...web,play:undefined}))
})

test('unknown fields, scripts and web download declarations fail validation',()=>{
  assert.deepEqual(validateManifest(http),http)
  for(const m of [
    {...web,entry:'evil.js'}, {...web,permissions:{storage:true}},
    {...http,baseUrl:'https://api.example.org/v1/?key=unsafe'},
    {...http,baseUrl:'https://api.example.org/v1/../'},
    {...http,baseUrl:'https://api.example.org/v1/%2e%2e/'},
    {...web,search:{...web.search,path:'//other.example.org/'}},
    {...web,play:{kind:'external',prefix:'/p/'}},
    {...web,capabilities:[...web.capabilities,'download']},
    {...web,version:'1'}, {...http,apiVersion:2},
    {...web,permissions:{navigate:[new URL(web.baseUrl).hostname],images:[],media:['*.example.org']}},
    {...http,permissions:{api:['api.example.org'],images:[],media:['127.0.0.1']}},
    {...http,permissions:{api:['api.example.org'],images:[],media:['foo.local']}},
  ])fail(()=>validateManifest(m))
})

test('search matches expected page and never silently treats malformed data as empty',()=>{
  const item={id:'3959/153',title:'片名'}
  const good={page:1,items:[item],hasMore:null}
  assert.deepEqual(validateSearchPage(good,web,1),good)
  fail(()=>validateSearchPage(good,web,2))
  for(const invalid of [
    {page:1,items:[]}, {...good,items:[],hasMore:true}, {...good,items:[item,item]},
    {...good,items:[{...item,id:1}]}, {...good,items:[{...item,cover:'https://other.local/img'}]},
    {...good,items:[{...item,detailUrl:web.baseUrl+'p/3959/153/0'}]},
  ])fail(()=>validateSearchPage(invalid,web))
})

test('ordered episodes keep opaque IDs; specials keep their original placement',()=>{
  const reversed=structuredClone(title)
  reversed.lines[0].episodes.reverse()
  assert.equal(validateDetail(reversed,web).lines[0].episodes[0].id,'367')
  assert.equal(reversed.lines[0].episodes[0].id,'379')
  const special={id:'SP',title:'特别篇'}
  reversed.lines[0].episodes.splice(1,0,special)
  assert.deepEqual(validateDetail(reversed,web),reversed)
  reversed.lines[0].episodes.push(special)
  fail(()=>validateDetail(reversed,web))
  fail(()=>validateDetail(title,web,'other'))
  fail(()=>validateDetail(title,bundle.manifests[0]))
})

test('play allows rotating public CDN names but rejects unsafe URLs',()=>{
  const moved={...video,url:'https://cdn2.example.net/a.mp4?path=sample'}
  assert.equal(validateMediaTarget(moved,http).url,moved.url)
  assert.equal(validateMediaTarget(moved,web).url,moved.url)
  fail(()=>validateMediaTarget(moved,{...web,capabilities:['search','detail']}))

  assert.equal(validateMediaTarget(video,http).type,'mp4')
  for(const raw of [
    'https://cdn.example.org@evil.example.org/sample.mp4',
    'https://user:secret@cdn.example.org/sample.mp4','http://cdn.example.org/sample.mp4',
    'https://cdn.example.org:8443/sample.mp4','https://bad.local/sample.mp4',
    'https://127.0.0.1/sample.mp4','https://10.0.0.1/movie.mp4','https://intranet.home.arpa/a.mp4',
    'https://[::1]/video.mp4','https://service.internal/sample.mp4',
    'https://cdn.example.org/watch.html','https://cdn.example.org/sample.m3u8',
    'blob:https://cdn.example.org/1234','file:///sample.mp4','https://cdn.example.org/sample.mp4#x',
  ])fail(()=>validateMediaTarget({...video,url:raw},http))
  fail(()=>validateMediaTarget({...video,headers:{Cookie:'sentinel'}},http))
  fail(()=>validateMediaTarget({...video,expiresAt:'2025-02-30T00:00:00Z'},http))
  fail(()=>validateMediaTarget({...video,subtitles:[{name:'EN',language:'en',url:'https://127.0.0.1/a.vtt'}]},http))
})

test('offline grants require both a declared capability and explicit true',()=>{
  const allowed={...video,downloadAllowed:true}
  assert.equal(validateMediaTarget(allowed,http).downloadAllowed,true)
  assert.equal(Boolean(validateMediaTarget(video,http).downloadAllowed),false)
  fail(()=>validateMediaTarget({...allowed,downloadAllowed:'true'},http))
  fail(()=>validateMediaTarget(allowed,{...http,capabilities:web.capabilities}),'POLICY_DENIED')
  fail(()=>validateMediaTarget({...allowed,url:'https://media.example.org/v.mp4'},web),'POLICY_DENIED')
})

test('error transport is exclusive, challenge links stay scoped and diagnostics are redacted',()=>{
  const error={code:'LOGIN_REQUIRED',pageUrl:web.baseUrl+'login'}
  assert.deepEqual(validateResponse({ok:false,error:{...error,text:'private'}},'play',web),{ok:false,error})
  fail(()=>validateResponse({ok:true,data:video,error},'play',http))
  fail(()=>validateResponse({ok:false,error:{code:'PENDING'}},'search',web))
  fail(()=>validateResponse({ok:false,error:{code:'RATE_LIMITED',retryAfterSeconds:301}},'search',web))
  fail(()=>validateResponse({ok:false,error:{...error,pageUrl:'https://other.site/auth'}},'play',web))
  assert.throws(()=>validateMediaTarget({...video,url:'https://other.local/v.mp4?token=private'},http),
    e=>!String(e).includes('private')&&e.code==='POLICY_DENIED')
})
