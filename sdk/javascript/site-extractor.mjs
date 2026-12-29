// The application owns this small DOM interpreter. Everything site-specific
// (host, selectors, public routes, capabilities) is installed separately.
export function inspectSite(config) {
  const success=data=>({ok:true,data})
  const fail=(code,extra={})=>({ok:false,error:{code,...extra}})
  const wait=()=>fail('PENDING')
  // Android can expose the pending target URL to the native view before
  // the JavaScript context has switched away from the initial blank document.
  if(!location.href || location.href==='about:blank')return wait()
  if(location.href==='chrome-error://chromewebdata/')return fail('UNAVAILABLE')
  if(!document.body)return wait()
  const {operation,url,host,detailPrefix,rules:r}=config
  const page=new URL(location.href), expected=new URL(url)
  if(!host || !r || page.hostname!==host || page.protocol!=='https:' ||
      page.username || page.password || page.port) return fail('POLICY_DENIED')
  if(page.origin!==expected.origin || page.pathname!==expected.pathname ||
      page.searchParams.toString()!==expected.searchParams.toString())return fail('PAGE_CHANGED')
  const small=(s,max=200)=>String(s||'').replace(/[\u0000-\u001f\u007f-\u009f]/g,' ')
      .replace(/\s+/g,' ').trim().slice(0,max)
  const text=e=>small(e?.textContent)
  const pick=(e,sel)=>sel&&e?e.querySelector(sel):null
  const body=document.body.innerText||'',header=document.title||''
  if(/安全验证|安全检测|人机验证/.test(header)||
      /请输入图片中的五位数字|完成验证，继续搜索/.test(body)||
      pick(document,r.verificationForm))return fail('VERIFICATION_REQUIRED',{pageUrl:url})
  if(/请先登录账户|请先登录后观看|登录后观看/.test(body)||
      (operation==='play'&&pick(document,r.loginForm)))return fail('LOGIN_REQUIRED',{pageUrl:url})
  if(/访问太频繁|操作过于频繁|请求过于频繁/.test(body))return fail('RATE_LIMITED')
  if(/^403\b|Access Denied/.test(header))return fail('ACCESS_DENIED')
  if(/^404\b|页面不存在/.test(header))return fail('NOT_FOUND')
  if(/页面暂时不可用|服务暂时不可用/.test(header))return fail('UNAVAILABLE')

  function allowed(raw,hosts){
    if(!raw||raw.length>8192||/[\s\\]/.test(raw))return null
    try{
      const u=new URL(raw,page.origin)
      if(u.protocol==='https:'&&!u.username&&!u.password&&!u.port&&!u.hash&&hosts.includes(u.hostname))return u
    }catch{}
    return null
  }
  // Only the source site can supply page URLs. Assets may use public HTTPS CDNs.
  function assetUrl(raw){
    if(typeof raw!=='string'||!raw||raw.length>8192||/[\s\\#]/.test(raw))return null
    if(/^https?:/i.test(raw)&&!/^https:\/\/[a-z0-9.-]+(?::443)?(?:[/?]|$)/i.test(raw))return null
    try{
      const u=new URL(raw,page.origin),h=u.hostname,labels=h.split('.')
      if(u.protocol!=='https:'||u.username||u.password||u.port||u.hash||h.length>253||
         labels.length<2||!labels.every(x=>/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(x))||
         !/^[a-z][a-z0-9-]+$/.test(labels.at(-1))||
         ['localhost','local','internal','invalid','onion','lan','home'].includes(labels.at(-1))||
         h==='home.arpa'||h.endsWith('.home.arpa'))return null
      return u
    }catch{return null}
  }
  function poster(img,detail=false){
    for(const raw of [img?.getAttribute('data-original'),img?.getAttribute('data-src'),
        img?.getAttribute('data-lazy-src'),detail&&document.querySelector('meta[property="og:image"]')?.content,
        img?.currentSrc,img?.getAttribute('src')]){
      const u=assetUrl(raw)
      if(u&&!/(?:^|\/)(?:loading(?:pic)?|placeholder|lazyload|default|nopic)(?:[-_.]|$)|\.gif$/i.test(u.pathname))return {cover:u.href}
    }
    return {}
  }
  if(operation==='play'){
    // Reproduce the native public-document rule for diagnostics. Never
    // execute source-provided strings or follow a cross-origin frame.
    if(r.documentPlayback){
      let raw
      if(r.documentPlayback==='playerJson'){
        const start=/^\s*(?:var\s+|window\.)?player_aaaa\s*=\s*/
        const values=[...document.querySelectorAll('script:not([src])')].map(e=>e.textContent||'').filter(t=>start.test(t))
        if(!values.length)return wait()
        if(values.length!==1||values[0].length>65536)return fail('PAGE_CHANGED')
        let entry
        try{entry=JSON.parse(values[0].replace(start,'').trim().replace(/;$/,''))}catch{return fail('PAGE_CHANGED')}
        if(!entry||entry.flag!=='play'||entry.encrypt!==0||entry.trysee!==0||entry.points!==0)return fail('ACCESS_DENIED')
        if(![entry.id,entry.sid,entry.nid].every(v=>/^\d{1,20}$/.test(String(v))))return fail('PAGE_CHANGED')
        if(page.pathname!==r.episodePath.replace('{video}',entry.id).replace('{line}',entry.sid).replace('{episode}',entry.nid)||page.search)return fail('PAGE_CHANGED')
        raw=entry.url
      }else if(r.documentPlayback==='frameUrl'){
        const frames=[...document.querySelectorAll('iframe[src]')].map(f=>allowed(f.getAttribute('src'),[host]))
          .filter(u=>u&&u.origin===page.origin&&u.pathname===r.framePath)
        if(!frames.length)return wait()
        if(frames.length!==1||frames[0].searchParams.getAll('url').length!==1)return fail('PAGE_CHANGED')
        raw=frames[0].searchParams.get('url')
      }else return fail('POLICY_DENIED')
      const u=typeof raw==='string'&&raw.startsWith('https://')&&assetUrl(raw)
      if(!u)return fail('POLICY_DENIED')
      const type=/\.m3u8$/i.test(u.pathname)?'hls':/\.mp4$/i.test(u.pathname)?'mp4':null
      return type?success({kind:'media',type,url:u.href}):fail('UNSUPPORTED_MEDIA')
    }
    const docs=[{doc:document,timing:performance}]
    if(r.firstPartyFrames){
      for(const f of [...document.querySelectorAll('iframe')].slice(0,5)){
        try{
          const w=f.contentWindow
          if(w.location.origin===page.origin && w.document?.body)
            docs.push({doc:w.document,timing:w.performance})
        }catch{}
      }
    }
    let alternate
    for(const {doc,timing} of docs){
      for(const v of doc.querySelectorAll('video')){
        const raw=v.currentSrc||v.src
        const u=assetUrl(raw)
        if(!u)continue
        if(/\.mp4$/i.test(u.pathname))return success({kind:'media',type:'mp4',url:u.href})
        if(/\.m3u8$/i.test(u.pathname))return success({kind:'media',type:'hls',url:u.href})
      }
      for(const e of timing.getEntriesByType('resource')){
        const u=assetUrl(e.name)
        if(!u||!/\.m3u8$/i.test(u.pathname))continue
        // Cross-origin timing is opaque without Timing-Allow-Origin. The
        // player validates the HTTPS body, every segment and the first frame.
        if(e.responseStatus===200 || (e.responseStatus===0&&
            ['xmlhttprequest','fetch'].includes(e.initiatorType)&&e.duration>0)){
          const candidate=success({kind:'media',type:'hls',url:u.href})
          alternate??=candidate
        }
      }
    }
    return alternate??wait()
  }
  if(!body.trim()||/^正在加载页面/.test(body))return wait()
  function detailId(path){
    const suffix=r.detailSuffix||''
    if(!path.startsWith(detailPrefix)||!path.endsWith(suffix))return null
    const id=path.slice(detailPrefix.length,path.length-suffix.length)
    const pattern=r.videoParts===2?/^\d{1,20}\/\d{1,20}$/:/^\d{1,20}$/
    return pattern.test(id)?id:null
  }
  if(operation==='search'){
    const items=new Map()
    for(const anchor of document.querySelectorAll(r.card)){
      const row=r.link?anchor.closest(r.link):anchor
      if(!row)continue
      const u=allowed(anchor.getAttribute('href'),[host])
      const id=u&&detailId(u.pathname)
      if(!id||u.search||items.has(id))continue
      const image=pick(row,r.cover)
      const parts=(anchor.innerText||'').split('\n').map(s=>small(s)).filter(Boolean)
      const title=text(pick(row,r.name))||small(image?.alt)||
           parts.findLast(x=>!/^(\d+(\.\d+)?|已完结|更新至\d+集|\d+集全)$/.test(x))
      const remark=text(pick(row,r.remark))||parts.find(x=>/已完结|更新至|集全|\|周/.test(x))
      const year=Number(/\b((?:19|20)\d\d)\b/.exec(text(pick(row,r.year)))?.[1])
      if(!title)continue
      items.set(id,{id,title,detailUrl:u.href,...poster(image),...(remark?{remark}:{}),...(year?{year}:{})})
      if(items.size>=50)break
    }
    if(!items.size){
      if(/找到\s*0\s*部|暂无[相关]*[影片资源数据内容结果]+|没有找到|没有搜索到|没有相关结果|未找到相关/.test(body))
        return success({page:1,items:[],hasMore:false})
      return wait()
    }
    return success({page:1,items:[...items.values()],hasMore:null})
  }
  if(operation!=='detail')return fail('INVALID_ARGUMENT')
  const videoId=detailId(page.pathname)
  if(!videoId)return fail('PAGE_CHANGED')
  const title=text(document.querySelector(r.heading))
  if(!title)return wait()
  const groups=new Map(),panelNames=new Map()
  let invalid=false
  if(r.tabs)for(const tab of document.querySelectorAll(r.tabs)){
    const panel=tab.getAttribute('aria-controls'),name=text(pick(tab,r.tabName))
    if(panel&&name)panelNames.set(panel,name)
  }
  const template=r.episodePath.replace('{video}',videoId).split('/')
  for(const a of document.querySelectorAll(r.episode)){
    const u=allowed(a.getAttribute('href'),[host])
    if(!u){invalid=true;continue}
    const segments=u.pathname.split('/')
    if(segments.length!==template.length)continue
    let line='main',ep='',ok=true
    for(let i=0;i<segments.length;i++){
      const t=template[i],s=segments[i]
      if(t===videoId+'-{line}-{episode}.html'){
        const pair=/^(\d{1,20})-(\d{1,20})-(\d{1,20})\.html$/.exec(s)
        if(!pair||pair[1]!==videoId){ok=false;break}
        line=pair[2];ep=pair[3]
      }else if(t==='{line}')line=s
      else if(t.startsWith('{episode}')){
        const suffix=t.slice(9)
        if(!s.endsWith(suffix)){ok=false;break}
        ep=s.slice(0,s.length-suffix.length)
      }else if(t!==s){ok=false;break}
    }
    if(!ok||!ep||ep===r.skipEpisode)continue
    if(u.search){
      if(!r.lineParam||[...u.searchParams.keys()].length!==1||!u.searchParams.has(r.lineParam)){invalid=true;continue}
      line=u.searchParams.get(r.lineParam)
    }
    if(!/^[a-zA-Z0-9_-]{1,64}$/.test(line)||!/^[a-zA-Z0-9_-]{1,64}$/.test(ep)){invalid=true;continue}
    if(r.singleList){ep=line+'-'+ep;line='main'}
    let name=line==='main'?'主线路':line
    if(r.panel){
      const panel=a.closest(r.panel)?.id
      const expected=r.linePanelKey?.replace('{video}',videoId).replace('{line}',line)
      if(panel!==expected||!panelNames.has(panel)){invalid=true;continue}
      name=panelNames.get(panel)
    }
    const label=(r.labelFromText?text(a):small(a.getAttribute('title')))||text(a)
    if(!label||/立即播放|开始观看/.test(label))continue
    const number=Number(/^(?:第\s*)?(\d{1,6})(?:\s*[集话話](?:完结)?)?(?:\s.*)?$/.exec(label)?.[1])
    if(!groups.has(line))groups.set(line,{id:line,name,episodes:new Map()})
    const list=groups.get(line).episodes
    if(!list.has(ep))list.set(ep,{id:ep,title:label,pageUrl:u.href,...(number>0?{number}:{})})
  }
  if(!groups.size)return invalid?fail('PAGE_CHANGED'):wait()
  const lines=[...groups.values()].map(g=>{
    const episodes=[...g.episodes.values()]
    if(episodes.every(e=>e.number>0)&&new Set(episodes.map(e=>e.number)).size===episodes.length)
      episodes.sort((a,b)=>a.number-b.number)
    return {id:g.id,name:g.name,episodes}
  })
  const preferred=lines.findIndex(l=>l.id===r.preferredLine)
  if(preferred>0)lines.unshift(...lines.splice(preferred,1))
  const image=pick(document,r.poster)||[...document.querySelectorAll('img[alt]')].find(i=>small(i.alt)===title)
  const count=Number(/(?:共|全)\s*(\d+)\s*[集话]|(\d+)集全/.exec(body.slice(0,1800))?.slice(1).find(Boolean))
  const description=small(pick(document,r.description)?.textContent,500)
  const complete=!invalid&&(!r.tabs||lines.length===panelNames.size)&&(!count||lines.every(l=>l.episodes.length===count))
  return success({id:videoId,title,detailUrl:page.href,complete,lines,...poster(image,true),...(description?{description}:{})})
}

export function pageScript(config){
  return 'JSON.stringify(('+inspectSite.toString()+')('+JSON.stringify(config)+'))'
}
