import test from 'node:test'
import assert from 'node:assert/strict'
import {play} from './direct-play.mjs'
import {readFileSync} from 'node:fs'
const fixture=JSON.parse(readFileSync(new URL('../../docs/CineIsle-sources.json',import.meta.url)))
const manifest=fixture.manifests[1],detail=fixture.samples[1],ep=detail.lines[0].episodes[0]
const input={videoId:detail.id,lineId:detail.lines[0].id,episodeId:ep.id}
const base='https://media.example.org'
function probe(view,ready=true,opts={}){
 return play(input,{manifest,detail,observe:async function*(){yield {page:ep.pageUrl,...view}},openFirstFrame:async()=>ready,...opts})
}
test('three sources and 112 verified page references',()=>{
 let count=0
 for(const d of fixture.samples)for(const l of d.lines){
  assert.equal(new Set(l.episodes.map(e=>e.id)).size,28)
  count+=l.episodes.length
 }
 assert.equal(count,112)
})
test('reject page, blob, private host and plain HTTP',async()=>{
 const r=await probe({video:[ep.pageUrl,'blob:https://host/object','https://localhost/a.mp4',base.replace('https','http')+'/x.mp4']})
 assert.equal(r.error.code,'NO_MEDIA')
})
test('reject stale episode observations',async()=>assert.equal((await probe({page:ep.pageUrl+'1',video:[base+'/a.mp4']})).error.code,'NO_MEDIA'))
test('gates are not successes',async()=>{
 assert.equal((await probe({login:true})).error.code,'LOGIN_REQUIRED')
 assert.equal((await probe({verification:true})).error.code,'VERIFICATION_REQUIRED')
})
test('do not accept an undecodable MP4',async()=>assert.equal((await probe({video:[base+'/a.mp4']},false)).error.code,'MEDIA_UNPLAYABLE'))
test('pass an approved HLS request to player without waiting for segments',async()=>{
 let count=0
 const r=await probe({requests:[{status:200,url:base+'/index.m3u8'}]},true,{openFirstFrame:async item=>{count++;return item.type==='hls'}})
 assert.equal(count,1);assert.equal(r.data.kind,'media')
})
test('ignore unsuccessful resources and stop on cancel',async()=>{
 assert.equal((await probe({requests:[{status:403,url:base+'/index.m3u8'}]})).error.code,'NO_MEDIA')
 assert.equal((await probe({},true,{signal:AbortSignal.abort()})).error.code,'CANCELLED')
})

test('accept a fresh public video domain and retain exact episode navigation',async()=>{
 const stream='https://edge.cdn.example.net/clip.mp4'
 assert.equal((await probe({video:[stream]})).data.url,stream)
 const r=await probe({requests:[{status:200,url:'https://media.example.net/m.m3u8'}]})
 assert.equal(r.data.type,'hls')
})
