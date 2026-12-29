/**
 * Dependency-free Source API v1 shape and URL checks for plugin developers.
 * Treat input as JSON, not executable plugin data. Never log an entire result.
 * The host still checks DNS, redirects, nested resources and decoder readiness.
 */
export class ProtocolError extends Error {
  constructor(code,field){
    super(code);this.name='ProtocolError';this.code=code;this.field=field
  }
}
const bad=field=>{throw new ProtocolError('INVALID_RESPONSE',field)}
const denied=field=>{throw new ProtocolError('POLICY_DENIED',field)}
const fields=(v,allowed,field)=>{
  if(!v||typeof v!=='object'||Array.isArray(v)||
    (Object.getPrototypeOf(v)!==Object.prototype&&Object.getPrototypeOf(v)!==null)||
    (allowed&&Object.keys(v).some(k=>!allowed.includes(k))))bad(field)
  return v
}
const list=(v,field,max=5000)=>{
  if(!Array.isArray(v)||v.length>max)bad(field)
  return v
}
const unique=(v,field)=>{if(new Set(v).size!==v.length)bad(field)}
const string=(v,field,max=256,multi=false)=>{
  if(typeof v!=='string'||!v.trim()||Array.from(v).length>max||
    /[\x00-\x1f\x7f]/.test(multi?v.replace(/[\n\r\t]/g,''):v))bad(field)
  return v
}
const addressLike=new RegExp(String.raw`(?:[a-z][a-z0-9+.-]*:[/\\]{2}|^[/\\]{2}|^(?:https?|file|data|blob|javascript):|^(?:[a-z0-9-]+\.)+[a-z]{2,}(?::[0-9]+)?/|[?#][^?#&=\s]+[ \t]*=|(?:^|[?&#;])(?:token|access_token|auth(?:_key)?|sig(?:nature)?|sign|x-(?:amz|goog)-(?:signature|credential|security-token))[ \t]*=)`,'i')
// Match the Dart boundary. Decoding is for inspection only.
export function isSafeCatalogId(value){
  if(typeof value!=='string'||!value.trim()||Array.from(value).length>256||
    /[\x00-\x1f\x7f]/.test(value))return false
  let probe=value.trim()
  for(let i=0;i<=2;i++){
    if(addressLike.test(probe)||/[\x00-\x1f\x7f]/.test(probe))return false
    if(i===2||!probe.includes('%'))break
    probe=probe.replace(/%([0-7][0-9a-fA-F])/g,(_,hex)=>String.fromCharCode(parseInt(hex,16))).trim()
  }
  return true
}
const integer=(v,field,min=1,max=2147483647)=>{
  if(!Number.isInteger(v)||v<min||v>max)bad(field)
}
function domain(h){
  const parts=h.split('.')
  return h.length<=253 && parts.length>=2 && h!=='home.arpa' && !h.endsWith('.home.arpa') &&
   parts.every(p=>/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(p))&&
   /^[a-z][a-z0-9-]+$/.test(parts.at(-1))&&
   !['localhost','local','internal','invalid','onion','lan','home'].includes(parts.at(-1))
}
function https(s,field,hosts){
  string(s,field,16384)
  if(!/^https:\/\/[A-Za-z0-9.-]+(?::443)?(?:[/?]|$)/i.test(s)||/[\s\\#]/.test(s))denied(field)
  let uri
  try{uri=new URL(s)}catch{denied(field)}
  if(!domain(uri.hostname)||(hosts&&!hosts.includes(uri.hostname)))denied(field)
  return uri
}
const hosts=m=>m?[new URL(m.baseUrl).hostname]:undefined
const segments=p=>p.split('/').every(x=>x!=='.'&&x!=='..')
function route(path,field,isPrefix=false){
  string(path,field)
  if(path==='/'||!/^\/[A-Za-z0-9_.~-]+(?:\/[A-Za-z0-9_.~-]+)*\/?$/.test(path)||
    !segments(path)||(isPrefix&&!path.endsWith('/')))denied(field)
}

export function validateManifest(input){
  const m=fields(input,null,'manifest')
  if(!['web','http'].includes(m.type))bad('type')
  const web=m.type==='web'
  fields(m,['id','name','version','type','apiVersion','baseUrl','permissions','capabilities',
    ...(web?['search','detail','play']:[])],'manifest')
  if(m.apiVersion!==1)bad('apiVersion')
  if(!/^[a-z][a-z0-9-]*(\.[a-z][a-z0-9-]*)+$/.test(string(m.id,'id',128)))bad('id')
  if(!/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(string(m.version,'version',64)))bad('version')
  string(m.name,'name',60)
  const base=https(m.baseUrl,'baseUrl')
  // Read old playable files without re-exporting their domain lists.
  if('permissions' in m){
    const old=fields(m.permissions,['api','images','media','navigate','subtitles'],'permissions')
    for(const [key,names] of Object.entries(old)){
      list(names,key,64)
      for(const name of names)if(!domain(string(name,key)))denied(key)
      unique(names,key)
    }
    if(!old.media?.length||!old.images)bad('capabilities.play')
    const site=web?old.navigate:old.api
    if(!site?.includes(base.hostname)||web&&(site.length!==1||old.api?.length))denied('baseUrl')
  }
  if(/[?%]/.test(m.baseUrl)||!m.baseUrl.endsWith('/')||!segments(m.baseUrl)||
    !/^\/(?:[A-Za-z0-9_.~-]+\/)*$/.test(base.pathname))bad('baseUrl')
  const caps=list(m.capabilities,'capabilities',4)
  if(!['search','detail','play'].every((x,i)=>caps[i]===x)||
    (caps.length>3&&(web||caps[3]!=='download')))bad('capabilities')
  if(web){
    fields(m.search,['path','queryKey','mode'],'search')
    fields(m.detail,['prefix'],'detail')
    fields(m.play,['prefix','kind'],'play')
    if(!['dynamic','document','verification'].includes(m.search.mode))bad('search.mode')
    if(!/^[a-zA-Z][a-zA-Z0-9_-]{0,63}$/.test(string(m.search.queryKey,'search.queryKey')))bad('search.queryKey')
    if(m.play.kind!=='media')bad('play.kind')
    route(m.search.path,'search.path')
    route(m.detail.prefix,'detail.prefix',true)
    route(m.play.prefix,'play.prefix',true)
  }
  const {permissions:legacy,...clean}=m
  return clean
}

function summary(input,m){
  const s=fields(input,null,'summary')
  if(!isSafeCatalogId(s.id))bad('id')
  string(s.title,'title',200)
  if(s.year!=null)integer(s.year,'year',1000,9999)
  if(s.kind!=null&&!['movie','series','other'].includes(s.kind))bad('kind')
  if(s.status!=null&&!['ongoing','completed','unknown'].includes(s.status))bad('status')
  for(const key of ['region','remark'])if(s[key]!=null)string(s[key],key)
  if(s.rating!=null){
    fields(s.rating,null,'rating')
    string(s.rating.label,'rating.label',64)
    if(!Number.isFinite(s.rating.value))bad('rating.value')
  }
  if(s.tags!=null)for(const v of list(s.tags,'tags',128))string(v,'tags')
  if(s.cover!=null)https(s.cover,'cover')
  if(s.detailUrl!=null){
    const u=https(s.detailUrl,'detailUrl',hosts(m))
    if(m?.type==='web'&&!u.pathname.startsWith(m.detail.prefix))denied('detailUrl')
  }
  return s
}

export function validateSearchPage(input,m,expectedPage){
  const page=fields(input,null,'search')
  integer(page.page,'page')
  if(expectedPage!=null&&expectedPage!==page.page)bad('page')
  if(page.hasMore!==null&&typeof page.hasMore!=='boolean')bad('hasMore')
  const items=list(page.items,'items',50)
  unique(items.map(item=>summary(item,m).id),'items.id')
  if(!items.length&&page.hasMore)bad('hasMore')
  return page
}

export function validateDetail(input,m,expectedId){
  const s=summary(input,m)
  if(expectedId!=null&&s.id!==expectedId)bad('id')
  if(s.pluginId!=null){
    string(s.pluginId,'pluginId',128)
    if(!isSafeCatalogId(s.pluginId))bad('pluginId')
    if(m&&m.id!==s.pluginId)denied('pluginId')
  }
  if(s.description!=null)string(s.description,'description',32768,true)
  for(const key of ['aliases','directors','cast']){
    if(s[key]!=null)for(const v of list(s[key],key,128))string(v,key)
  }
  if(typeof s.complete!=='boolean')bad('complete')
  let count=0
  const lines=list(s.lines,'lines',32).map(line=>{
    fields(line,null,'line')
    if(!isSafeCatalogId(line.id))bad('line.id')
    string(line.name,'line.name')
    if(line.qualityLabel!=null)string(line.qualityLabel,'qualityLabel')
    const eps=list(line.episodes,'episodes')
    count+=eps.length
    if(count>5000)bad('episodes')
    for(const e of eps){
      fields(e,null,'episode')
      if(!isSafeCatalogId(e.id))bad('episode.id')
      string(e.title,'episode.title',200)
      if(e.number!=null)integer(e.number,'episode.number')
      if(e.pageUrl!=null){
        const u=https(e.pageUrl,'pageUrl',hosts(m))
        if(m?.type==='web'&&!u.pathname.startsWith(m.play.prefix))denied('pageUrl')
      }
    }
    unique(eps.map(e=>e.id),'episode.id')
    if(eps.every(e=>e.number!=null)&&new Set(eps.map(e=>e.number)).size===eps.length){
      return {...line,episodes:eps.slice().sort((a,b)=>a.number-b.number)}
    }
    return line
  })
  unique(lines.map(l=>l.id),'line.id')
  return {...s,lines}
}

export function validateMediaTarget(input,m){
  const t=fields(input,['kind','type','url','subtitles','expiresAt','downloadAllowed'],'media')
  if(t.kind!=='media')bad('kind')
  if(!['hls','mp4','dash'].includes(t.type))throw new ProtocolError('UNSUPPORTED_MEDIA','type')
  if(m&&!m.capabilities.includes('play'))denied('url')
  const u=https(t.url,'url')
  if(/\/$|\.(?:html?|xhtml|aspx?)$/i.test(u.pathname))denied('url')
  if(m?.type==='web'&&hosts(m).includes(u.hostname)&&
    [m.detail,m.play].some(r=>u.pathname.startsWith(r.prefix)))denied('url')
  if((t.type==='dash')!==/\.mpd$/i.test(u.pathname))bad('type')
  if((t.type==='hls'&&/\.mp4$/i.test(u.pathname))||
    (t.type==='mp4'&&/\.m3u8$/i.test(u.pathname)))bad('type')
  if(t.expiresAt!=null){
    const iso=string(t.expiresAt,'expiresAt',40)
    const time=Date.parse(iso)
    if(!/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{1,6})?Z$/.test(iso)||
       !Number.isFinite(time)||new Date(time).toISOString().slice(0,19)!==iso.slice(0,19))bad('expiresAt')
  }
  if('downloadAllowed'in t&&typeof t.downloadAllowed!=='boolean')bad('downloadAllowed')
  if(t.downloadAllowed&&m&&(t.type!=='mp4'||m.type!=='http'||!m.capabilities.includes('download')))denied('downloadAllowed')
  if('subtitles'in t)for(const sub of list(t.subtitles,'subtitles',16)){
    fields(sub,null,'subtitle')
    string(sub.language,'language',48);string(sub.name,'name',120)
    https(sub.url,'subtitles.url')
  }
  return t
}

const codes=new Set(['LOGIN_REQUIRED','VERIFICATION_REQUIRED','RATE_LIMITED','NO_MEDIA',
  'MEDIA_UNPLAYABLE','INVALID_ARGUMENT','NOT_FOUND','ACCESS_DENIED','UNAVAILABLE',
  'TIMEOUT','CANCELLED','PAGE_CHANGED','INVALID_RESPONSE','POLICY_DENIED','UNSUPPORTED_MEDIA'])

export function validateResponse(input,operation,m,expected){
  const result=fields(input,null,'result')
  if(!['search','detail','play'].includes(operation))bad('operation')
  if(result.ok===false&&!('data'in result)){
    const e=fields(result.error,null,'error')
    if(!codes.has(e.code))bad('error.code')
    const error={code:e.code}
    if(['LOGIN_REQUIRED','VERIFICATION_REQUIRED'].includes(e.code)){
      https(e.pageUrl,'error.pageUrl',hosts(m));error.pageUrl=e.pageUrl
    }else if('pageUrl'in e)bad('error.pageUrl')
    if(e.retryAfterSeconds!=null){
      if(e.code!=='RATE_LIMITED')bad('error.retryAfterSeconds')
      integer(e.retryAfterSeconds,'error.retryAfterSeconds',1,300)
      error.retryAfterSeconds=e.retryAfterSeconds
    }
    return {ok:false,error}
  }
  if(result.ok!==true||'error'in result)bad('ok')
  const fn={search:validateSearchPage,detail:validateDetail,play:validateMediaTarget}[operation]
  return {ok:true,data:fn(result.data,m,expected)}
}
