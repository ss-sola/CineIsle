// Host-owned measurements. No URLs, titles, playback IDs or network identifiers.
const DAY=86400000
export const slowFirstFrameMs=15000
export const isSlowFirstFrame=ms=>ms>slowFirstFrameMs
const group=['sourceId','version','network','platform','quality','startMode']
const same=(a,b)=>group.every(k=>a[k]===b[k])
const clamp=x=>Math.max(0,Math.min(1,x))
const finite=x=>Number.isFinite(x)&&x>=0
const defined=x=>typeof x==='string'&&x.trim().length>0
const eligible=(s,at)=>s && group.every(k=>defined(s[k])) && defined(s.lineId) &&
  defined(s.attemptId) && finite(s.at) && s.at<=at && at-s.at<=7*DAY &&
  s.origin==='host' && s.userInitiated===true && s.kind==='media' &&
  (['timeout','decode_error','network_error','resolve_error'].includes(s.outcome) ||
   (s.outcome==='played' && s.framePresented===true && finite(s.firstFrameMs) &&
    s.firstFrameMs>0 && finite(s.watchMs) && finite(s.stallMs) && s.stallMs<=s.watchMs))
function percentile(a,p){return a[Math.ceil(a.length*p)-1]}
// Null is the only ungraded state. Consumers render no placeholder.
export function speedBadge(history,scope,now=Date.now()){
 if(!group.every(k=>defined(scope[k])) || (scope.lineId!==undefined&&!defined(scope.lineId)))return null
 const unique=new Set()
 const attempts=history.filter(s=>eligible(s,now)&&same(s,scope)&&
   (scope.lineId===undefined||scope.lineId===s.lineId))
  .sort((a,b)=>b.at-a.at).filter(s=>!unique.has(s.attemptId)&&unique.add(s.attemptId)).slice(0,50)
 const played=attempts.filter(s=>s.outcome==='played'||
    (s.outcome==='timeout'&&!('slowFirstFrame' in s)&&finite(s.firstFrameMs)&&s.firstFrameMs>10000&&
      eligible({...s,outcome:'played'},now)))
 const watch=played.reduce((a,s)=>a+s.watchMs,0)
 if(attempts.length<10||played.length<8||watch<120000||now-attempts[0].at>2*DAY)return null
 const times=played.map(s=>s.firstFrameMs).sort((a,b)=>a-b)
 const p50=percentile(times,.50),p95=percentile(times,.95)
 const stall=played.reduce((a,s)=>a+s.stallMs,0)/watch
 const failure=(attempts.length-played.length)/attempts.length
 const score=Math.round(50*clamp((8000-p50)/7000)+20*clamp((12000-p95)/10000)
    +20*clamp(1-failure/.20)+10*clamp(1-stall/.05))
 const label=failure>=.15||stall>=.05?'不稳定':
    isSlowFirstFrame(p95)?'缓慢':
    score>=90&&p50<=1500&&p95<=3000&&failure<=.03&&stall<=.01?'极速':
    score>=75&&p50<=3000&&p95<=6000&&failure<=.08&&stall<=.02?'流畅':
    '一般'
 return {label,score,p50,p95,stall,failure,count:attempts.length}
}
export function badgeText(history,scope,now){
 return speedBadge(history,scope,now)?.label??''
}

