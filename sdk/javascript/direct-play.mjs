import {validateMediaTarget} from './source-api.mjs'
// CineIsle · trusted host-side playback adapter, no injected remote code.
// Inspect one fresh, isolated, unauthenticated page per episode. No saved browser state.
export function observePage() {
  const text = document.body?.innerText || ''
  const videos = Array.from(document.querySelectorAll('video'))
  const requests = performance.getEntriesByType('resource')
  return {
    page:location.href,
    login:text.includes('登录后观看') || text.includes('请先登录账户'),
    verification:document.title.includes('安全验证'),
    video:videos.map(v=>v.currentSrc || v.src).filter(Boolean),
    requests:requests.filter(r=>r.name.startsWith('https:') &&
      /\.(m3u8|ts|m4s)(?:[?#]|$)/i.test(r.name)).map(r=>({url:r.name,status:r.responseStatus||0}))
  }
}
function valid(raw,domains) {
  try {
    const u=new URL(raw)
    return u.protocol==='https:' && !u.username && !u.password && !u.port &&
      !u.hash && domains.includes(u.hostname) && !/[\r\n']/.test(raw) ? u : null
  } catch {return null}
}
export function candidates(observation,manifest) {
  const {requests=[],video=[]}=observation
  const parse=raw=>{
    try{
      if(typeof raw!=='string'||/[\r\n']/.test(raw))return null
      const u=new URL(raw)
      const type=/\.m3u8$/i.test(u.pathname)?'hls':'mp4'
      validateMediaTarget({kind:'media',type,url:raw},manifest)
      return u
    }catch{return null}
  }

  const out=[]
  for(const raw of new Set(video)){
    const u=parse(raw)
    if(u && /\.mp4$/i.test(u.pathname))out.push({kind:'media',type:'mp4',url:u.href})
  }
  for(const raw of new Set(requests.filter(r=>r.status===200).map(r=>r.url))){
    const u=parse(raw)
    if(u && /\.m3u8$/i.test(u.pathname))
      out.push({kind:'media',type:'hls',url:u.href})
  }
  return out
}
export async function play(input,{manifest,detail,observe,openFirstFrame,signal}) {
  const fail=code=>({ok:false,error:{code}})
  if(signal?.aborted)return fail('CANCELLED')
  if(manifest.play.kind!=='media')return fail('POLICY_DENIED')
  if(!detail || detail.pluginId!==manifest.id || detail.id!==input.videoId)return fail('NOT_FOUND')
  const line=detail.lines.find(l=>l.id===input.lineId)
  const ep=line?.episodes.find(e=>e.id===input.episodeId)
  if(!ep)return fail('NOT_FOUND')
  const page=valid(ep.pageUrl,[new URL(manifest.baseUrl).hostname])
  if(!page || page.origin!==new URL(manifest.baseUrl).origin ||
    !page.pathname.startsWith(manifest.play.prefix))return fail('POLICY_DENIED')
  const seen=new Set()
  try {
    if(signal?.aborted)return fail('CANCELLED')
    for await(const view of observe(page.href,signal)){
      if(signal?.aborted)return fail('CANCELLED')
      if(view.page!==page.href)continue
      if(view.login || view.verification)return {ok:false,error:{
        code:view.login?'LOGIN_REQUIRED':'VERIFICATION_REQUIRED',pageUrl:page.href}}
      for(const item of candidates(view,manifest)){
        if(seen.has(item.url))continue
        seen.add(item.url)
        // Host validates final URL, redirects and HLS child requests and reuses the open player.
        // Never log item or expose a query string to history.
        const ready=await openFirstFrame(item,signal)
        if(signal?.aborted)return fail('CANCELLED')
        if(ready===true)return {ok:true,data:item}
      }
    }
  }catch {return fail(signal?.aborted?'CANCELLED':'UNAVAILABLE')}
  return fail(signal?.aborted?'CANCELLED':seen.size?'MEDIA_UNPLAYABLE':'NO_MEDIA')
}

