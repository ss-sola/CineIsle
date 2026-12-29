import {test} from 'node:test'
import {readFileSync} from 'node:fs'
import {once} from 'node:events'
import assert from 'node:assert/strict'
import {adapter,server} from '../../plugins/example-http/server.mjs'
const read=name=>JSON.parse(readFileSync(new URL('../../plugins/example-http/'+name,import.meta.url),'utf8'))
const manifest=read('manifest.json'),catalog=read('catalog.example.json')
test('adapter keeps media targets out of metadata and matches opaque IDs exactly',()=>{
 const call=adapter(manifest,catalog)
 assert.equal(call('search',{keyword:'海岸',page:1}).data.items[0].id,'coast')
 assert.equal(call('search',{keyword:'海岸',page:2}).data.items.length,0)
 assert.ok(!JSON.stringify(call('detail',{videoId:'coast'})).includes('cdn.example.org'))
 assert.equal(call('play',{videoId:'coast',lineId:'hd',episodeId:'1'}).error.code,'NOT_FOUND')
 assert.equal(call('play',{videoId:'coast',lineId:'hd',episodeId:'a9'}).data.downloadAllowed,true)
 assert.equal(call('play',{videoId:'coast',lineId:'hd',episodeId:'a3'}).data.downloadAllowed,false)
 assert.throws(()=>adapter({...manifest,capabilities:['search','detail','play']},catalog))
})
test('loopback contract and invalid body handling',async t=>{
 const app=server(manifest,catalog);app.listen(0,'127.0.0.1')
 await once(app,'listening');t.after(()=>app.close())
 const url='http://127.0.0.1:'+app.address().port+'/v1/'
 const post=(operation,body)=>fetch(url+operation,{method:'POST',headers:{'content-type':'application/json'},body})
 assert.equal((await (await fetch(url+'manifest.json')).json()).id,manifest.id)
 assert.equal((await post('search','{}')).status,400)
 assert.equal((await post('search','0'.repeat(9000))).status,413)
 assert.equal((await post('detail','{"videoId":"missing"}')).status,404)
 assert.equal((await post('play','{"videoId":"coast","lineId":"hd","episodeId":"a9"}')).status,200)
})
