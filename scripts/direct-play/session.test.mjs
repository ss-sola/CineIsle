import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {makeSession} from './session.mjs'
const b=JSON.parse(readFileSync(new URL('../../docs/CineIsle-sources.json',import.meta.url)))
const manifest=b.manifests[1],detail=b.samples[1],line=detail.lines[0]
const turn=()=>new Promise(resolve=>setImmediate(resolve))
const url='https://media.example.org/fixture.m3u8'
test('new request cancels an old one, keeping opaque IDs and the same player',async()=>{
 const seen=[],messages=[]
 const s=makeSession({manifest,detail,line,send:a=>messages.push(a),observe:async function*(page){
  seen.push(page);yield {page,requests:[{url,status:200}]}
 }})
 const old=s.receive('LOAD 1 1')
 await turn()
 const next=s.receive('LOAD 2 2')
 await turn()
 assert.deepEqual(seen.map(x=>x.split('/').pop()),['367','377'])
 assert.deepEqual(messages,[['MEDIA',1,url],['MEDIA',2,url]])
 s.receive('REJECT 1')
 s.receive('READY 2')
 await Promise.all([old,next]);assert.equal(messages.length,2);s.close()
})
test('failure and close clear pending playback',async()=>{
 const messages=[]
 const s=makeSession({manifest,detail,line,send:a=>messages.push(a),observe:async function*(page){
   yield {page,requests:[{url,status:200}]}
 }})
 let p=s.receive('LOAD 1 3')
 await turn();s.receive('REJECT 1');await p
 assert.deepEqual(messages[1],['FAIL',1,'MEDIA_UNPLAYABLE'])
 p=s.receive('LOAD 2 4');await turn();s.close();await p
 assert.equal(messages.length,3)
})
test('request that requires login is never passed to video host',async()=>{
 const messages=[]
 const s=makeSession({manifest,detail,line,send:a=>messages.push(a),observe:async function*(page){
  yield {page,login:true}
 }})
 await s.receive('LOAD 2 1')
 assert.deepEqual(messages,[['FAIL',2,'LOGIN_REQUIRED']])
 await s.receive('LOAD 3 29')
 assert.equal(messages.length,1)
 s.close()
})
