import test from 'node:test'
import assert from 'node:assert/strict'
import {runInNewContext} from 'node:vm'
import {readFileSync} from 'node:fs'
import {pageScript} from './site-extractor.mjs'
import {route} from '../cli/site.mjs'
import {validateResponse} from './source-api.mjs'

// Replay minimal, structured DOM observations through the *serialized* script,
// without executing website code, opening pages, or requiring browser packages.
const {samples,manifests}=JSON.parse(readFileSync(new URL('../../docs/CineIsle-sources.json',import.meta.url),'utf8'))
const node=(t,attrs={},q={},parents={})=>({
  id:attrs.id,textContent:t,innerText:t,alt:attrs.alt,
  querySelector:s=>q[s],closest:s=>parents[s],getAttribute:k=>attrs[k]||null,
})
function evaluate({index,operation,url,href=url,body='作品列表',title='站点',single={},all={},resources=[]}){
  const name=['cycani','yhdmtv','mutedm'][index]
  const {rules}=JSON.parse(readFileSync(new URL('../../plugins/'+name+'/plugin.json',import.meta.url),'utf8'))
  const script=pageScript({operation,url,rules,host:new URL(manifests[index].baseUrl).hostname,detailPrefix:manifests[index].detail.prefix})
  const document={title,body:{innerText:body},querySelector:s=>single[s],querySelectorAll:s=>all[s]??[]}
  const raw=runInNewContext(script,{URL,document,location:{href},performance:{getEntriesByType:()=>resources}})
  const result=JSON.parse(raw)
  if(result.error?.code!=='PENDING')validateResponse(result,operation,manifests[index])
  return result
}
test('three site profiles expose all 112 verified episode URLs and their actual IDs',()=>{
  for(let index=0;index<3;index++){
    const d=samples[index]
    const selector=['a[href*="/play/"][title]','a.module-play-list-link[href]','.episode-panel a[href]'][index]
    const tabs=[],anchors=[]
    for(const l of d.lines){
      const panel='video-'+d.id+'-source-'+l.id
      if(index===2)tabs.push(node('',{'aria-controls':panel},{'.episode-source-name':node(l.name)}))
      for(const ep of l.episodes){
        anchors.push(node(ep.title,{href:ep.pageUrl,title:ep.title},{},{'.episode-panel':node('',{id:panel})}))
      }
    }
    if(index===1)anchors.reverse()
    anchors.push(anchors[0])
    const response=evaluate({index,operation:'detail',url:d.detailUrl,
      single:{h1:node(d.title)},
      all:{[selector]:anchors,'a[data-source-tab][aria-controls]':tabs}})
    assert.equal(response.ok,true)
    assert.equal(response.data.id,d.id)
    for(let l=0;l<d.lines.length;l++){
      assert.equal(response.data.lines[l].id,d.lines[l].id)
      const simplify=x=>[x.id,x.number,x.pageUrl]
      assert.deepEqual(response.data.lines[l].episodes.map(simplify),d.lines[l].episodes.map(simplify))
    }
  }
})
test('樱花 search identifies /v/ anchors, not play actions, and keeps separately listed seasons',()=>{
  const url=route('yhdmtv','search','葬送的芙莉莲')
  const result=(id)=>node('详情',{href:'/v/'+id},{},{'.module-card-item':node('',{},{
    img:node('',{alt:'假封面','data-original':'https://unapproved.example/cover.jpg'}),
    '.module-card-item-title a':node('葬送的芙莉莲 第二季'),
    '.module-item-note':node('10 集'),
  })})
  const a=evaluate({index:1,operation:'search',url,
    all:{'.module-card-item a[href*="/v/"]':[result('906826/153'),result('932515/153'),result('906826/153')]}})
  assert.deepEqual(a.data.items.map(i=>i.id),['906826/153','932515/153'])
  assert.equal(a.data.items[0].cover,'https://unapproved.example/cover.jpg')
  assert.equal(a.data.items[0].title,'葬送的芙莉莲 第二季')
})
test('次元城 dynamic page loading, explicit empty and result are distinct states',()=>{
  const input={index:0,operation:'search',url:route('cycani','search','测试')}
  assert.equal(evaluate({...input,body:'正在加载页面'}).error.code,'PENDING')
  assert.equal(evaluate({...input,body:'加载失败'}).error.code,'PENDING')
  assert.deepEqual(evaluate({...input,body:'没有找到相关结果'}).data.items,[])
  const output=evaluate({...input,all:{'a[href^="/anime/"]':[
    node('8.5\n已完结\n海岸',{href:'/anime/41'}),
    node('不可信内容',{href:'https://other.example/anime/43'}),
    node('不是详情',{href:'/anime/41/play/1?from=cychub'}),
  ]}})
  assert.deepEqual(output.data.items,[{id:'41',title:'海岸',detailUrl:'https://www.cycani.org/anime/41',remark:'已完结'}])
})
test('login and challenge are explicit and do not fall back to a page',()=>{
  const url=route('mutedm','search','测试')
  assert.equal(evaluate({index:2,operation:'search',url,title:'安全验证 - MuteFun动漫'}).error.code,'VERIFICATION_REQUIRED')
  const page=samples[0].lines[0].episodes[0].pageUrl
  assert.equal(evaluate({index:0,operation:'play',url:page,body:'登录后观看'}).error.code,'LOGIN_REQUIRED')
})
test('rotating public CDNs are eligible on the matching page only',()=>{
  const page=samples[1].lines[0].episodes[0].pageUrl
  const media='https://media.example.org/sample.m3u8'
  const base={index:1,operation:'play',url:page,all:{video:[{currentSrc:'blob:'+page}]}}
  assert.equal(evaluate({...base,resources:[{name:media,responseStatus:500}]}).error.code,'PENDING')
  const moved='https://fresh.example.org/new.m3u8'
  assert.equal(evaluate({...base,resources:[{name:moved,responseStatus:200}]}).data.url,moved)
  assert.equal(evaluate({...base,resources:[{name:moved,responseStatus:200},{name:media,responseStatus:200}]}).data.url,moved)
  for(const name of ['https://localhost/v.m3u8','https://local.lan/v.m3u8','https://127.0.0.1/clip.m3u8','https://user@cdn.org/v.m3u8','https://cdn.org:9090/x.m3u8'])
    assert.equal(evaluate({...base,resources:[{name,responseStatus:200}]}).error.code,'PENDING')
  assert.equal(evaluate({...base,href:'https://www.yhdmtv.cc/v/1/2'}).error.code,'PAGE_CHANGED')
  assert.equal(evaluate({...base,resources:[{name:media,responseStatus:200}]}).data.type,'hls')
  const u='https://media.example.org/movie.mp4'
  assert.equal(evaluate({index:2,operation:'play',url:samples[2].lines[0].episodes[0].pageUrl,
      all:{video:[{currentSrc:u}]}}).data.url,u)
})
test('routes preserve user text safely and refuse arbitrary hosts or traversal',()=>{
  const keyword='海&风 #1/二'
  assert.equal(new URL(route('cycani','search',keyword)).searchParams.get('q'),keyword)
  assert.equal(route('yhdmtv','detail','3959/153'),samples[1].detailUrl)
  assert.equal(route('mutedm','detail','../redirect'),null)
  assert.equal(route('toString','detail','1'),null)
  assert.equal(route('yhdmtv','search','\n'),null)
})
test('gstack and Dart evaluate the same bundled function',()=>{
  const dart=readFileSync(new URL('../../packages/plugin_engine/lib/src/site_script.dart',import.meta.url),'utf8')
  const fn=dart.split("'''")[1].replaceAll('\r\n','\n')
  assert.ok(pageScript({}).replaceAll('\r\n','\n').includes(fn))
})

test('first-party gate forms are errors even without fixed page text',()=>{
  const url=route('mutedm','search','demo')
  const g=evaluate({index:2,operation:'search',url,body:'',single:{'form[action="/captcha/verify"]':{}}})
  assert.equal(g.error.code,'VERIFICATION_REQUIRED')
  assert.equal(g.error.pageUrl,url)
  const start=samples[0].lines[0].episodes[0].pageUrl
  const l=evaluate({index:0,operation:'play',url:start,single:{'form input[type="password"]':{}}})
  assert.equal(l.error.code,'LOGIN_REQUIRED')
  assert.equal(l.error.pageUrl,start)
  const candidate=evaluate({index:0,operation:'play',url:start,all:{video:[{src:'https://unapproved.invalid/a.mp4'}]}})
  assert.equal(candidate.error.code,'PENDING')
  assert.equal(candidate.data,undefined)
})

test('initial WebView documents never yield media or masquerade as a plugin denial',()=>{
  const query={index:1,operation:'search',url:'https://www.yhdmtv.cc/search/index.html?keyword=JOJO'}
  assert.equal(evaluate({...query,href:'about:blank'}).error.code,'PENDING')
  assert.equal(evaluate({...query,href:'chrome-error://chromewebdata/'}).error.code,'UNAVAILABLE')
  for(const href of ['file:///about:blank','https://example.com/about:blank','https://example.com/','http://www.yhdmtv.cc/']){
    assert.equal(evaluate({...query,href}).error.code,'POLICY_DENIED')
  }
})

test('new public website schemes preserve current IDs and deny gated media',()=>{
  const raw=JSON.parse(readFileSync(new URL('../../plugins/fcdm/plugin.json',import.meta.url),'utf8'))
  const {manifest:m,rules}=raw
  const url=new URL('/p/21-1-9.html',m.baseUrl).href
  const play=(obj,opts=rules,frame=null)=>{
    const js=pageScript({operation:'play',url,host:new URL(m.baseUrl).hostname,rules:opts})
    const document={body:{innerText:'测试'},title:'测试',querySelector:()=>null,querySelectorAll:s=>
      s.startsWith('script')?[node('var player_aaaa='+JSON.stringify(obj))]:s.startsWith('iframe')&&frame?[node('',{src:frame})]:[]}
    return JSON.parse(runInNewContext(js,{URL,location:{href:url},document}))
  }
  const link='https://media.example.org/clip.m3u8'
  const good={flag:'play',id:'21',sid:1,nid:9,encrypt:0,points:0,trysee:0,url:link}
  assert.equal(play(good).data.url,link)
  const rotating='https://dynamic.cdn.example.org/clip.m3u8'
  assert.equal(play({...good,url:rotating}).data.url,rotating)
  for(const change of [{sid:2},{nid:8},{encrypt:1},{points:2},{trysee:10},{url:'https://unlisted.invalid/c.m3u8'}]){
    assert.equal(play({...good,...change}).ok,false)
  }
  const frame={...rules,documentPlayback:'frameUrl',framePath:'/embed'}
  assert.equal(play(null,frame,'/embed?url='+encodeURIComponent(link)).data.url,link)
  assert.equal(play(null,frame,'https://external.invalid/embed?url='+encodeURIComponent(link)).ok,false)
})
