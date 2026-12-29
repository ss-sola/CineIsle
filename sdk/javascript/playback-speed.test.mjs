import {test} from 'node:test'
import assert from 'node:assert/strict'
import {speedBadge,badgeText} from './playback-speed.mjs'
const now=1800000000000
const scope={sourceId:'demo',version:'1.1',platform:'win',network:'wifi',quality:'1080p',startMode:'cold'}
const events=(n,extra={})=>Array.from({length:n},(_,i)=>({...scope,lineId:'m1',at:now-i,attemptId:String(i),origin:'host',userInitiated:true,kind:'media',outcome:'played',framePresented:true,firstFrameMs:1000,watchMs:20000,stallMs:0,...extra}))
const grade=(a,s=scope)=>speedBadge(a,s,now)
test('insufficient samples leave no badge or text',()=>{
 for(const a of [[],events(9),events(10,{watchMs:11999}),events(12,{outcome:'timeout'}),events(10,{framePresented:false})]){
  assert.equal(grade(a),null);assert.equal(badgeText(a,scope,now),'')
 }
})
test('threshold and speed buckets',()=>{
 for(const [t,label] of [[1000,'极速'],[2500,'流畅'],[4000,'一般'],[7000,'一般'],[14999,'一般'],[15000,'一般'],[15001,'缓慢']])
  assert.equal(grade(events(10,{firstFrameMs:t})).label,label)
})
test('failure and buffering override fast frames',()=>{
 const a=events(10);a[0].outcome='timeout';a[1].outcome='network_error'
 assert.equal(grade(a).label,'不稳定')
 assert.equal(grade(events(10,{stallMs:1000})).label,'不稳定')
})
test('source aggregates comparable lines, no grade inherited by a line',()=>{
 const a=events(10);a[0].lineId='m2'
 assert.equal(grade(a).count,10)
 assert.equal(grade(a,{...scope,lineId:'m1'}),null)
 for(const k of Object.keys(scope))assert.equal(grade(a,{...scope,[k]:'other'}),null)
})
test('no duplicate, stale, cancelled, login, probe or page-load samples',()=>{
 for(const opt of [{at:now-3*86400000},{at:now+1},{outcome:'cancelled'},{outcome:'login'},{userInitiated:false},{kind:'external'},{attemptId:'same'},{firstFrameMs:NaN},{origin:'plugin'}])assert.equal(grade(events(12,opt)),null)
})
test('last 50 only, nearest-rank P95 and slow-tail cap',()=>{
 const a=events(60);a[0].firstFrameMs=8000;a[1].firstFrameMs=8000;a[2].firstFrameMs=8000
 const g=grade(a);assert.equal(g.count,50);assert.equal(g.p95,8000);assert.equal(g.label,'一般')
})

test('slow playback is measured, a timeout without a frame stays a failure',()=>{
 const old=events(10,{firstFrameMs:15001,outcome:'timeout'})
 const g=grade(old)
 assert.equal(g.label,'缓慢')
 assert.equal(g.failure,0)
 assert.equal(grade(events(10,{outcome:'timeout',firstFrameMs:15001,framePresented:false})),null)
 assert.equal(grade(events(9,{firstFrameMs:19000})),null)
 assert.equal(grade(events(10,{firstFrameMs:15001,stallMs:1100})).label,'不稳定')
})
