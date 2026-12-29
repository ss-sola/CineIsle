// Small v1 adapter for an operator-owned catalog. No external dependencies.
// Serve only content you are authorised to provide to every viewer.
import {createServer} from 'node:http'
import {readFileSync} from 'node:fs'
import {pathToFileURL} from 'node:url'
import {validateDetail,validateManifest,validateMediaTarget,
 validateResponse,isSafeCatalogId} from '../../sdk/javascript/source-api.mjs'

export function adapter(manifestInput,catalog){
 const manifest=validateManifest(manifestInput)
 if(manifest.type!=='http')throw new TypeError('HTTP manifest required')
 const details=new Map(), targets=new Map()
 const key=(videoId,lineId,episodeId)=>JSON.stringify([videoId,lineId,episodeId])
 const fail=code=>({ok:false,error:{code}})
 for(const row of catalog){
  if(details.has(row.id))throw new Error('Duplicate video ID')
  const item={id:row.id,title:row.title,complete:true,lines:row.lines.map(l=>({
    id:l.id,name:l.name,episodes:l.episodes.map(e=>{
     targets.set(key(row.id,l.id,e.id),validateMediaTarget(e.media,manifest))
     return {id:e.id,title:e.title,...(e.number==null?{}:{number:e.number})}
    })
  }))}
  details.set(row.id,validateDetail(item,manifest))
 }
 return (operation,input)=>{
  if(!input||typeof input!=='object'||Array.isArray(input))return fail('INVALID_ARGUMENT')
  if(operation==='search'){
   const {keyword,page}=input
   if(typeof keyword!=='string'||!keyword.trim()||[...keyword].length>100||
      !Number.isSafeInteger(page)||page<1||page>2147483647)return fail('INVALID_ARGUMENT')
   const hits=[...details.values()].filter(v=>v.title.toLowerCase().includes(keyword.trim().toLowerCase()))
   const items=hits.slice((page-1)*25,page*25).map(({id,title})=>({id,title}))
   return validateResponse({ok:true,data:{items,page,hasMore:hits.length>page*25}},operation,manifest,page)
  }
  const {videoId,lineId,episodeId}=input
  if(!isSafeCatalogId(videoId))return fail('INVALID_ARGUMENT')
  if(operation==='detail')return details.has(videoId)?{ok:true,data:details.get(videoId)}:fail('NOT_FOUND')
  if(operation!=='play')return fail('NOT_FOUND')
  if(!isSafeCatalogId(lineId)||!isSafeCatalogId(episodeId))return fail('INVALID_ARGUMENT')
  const target=targets.get(key(videoId,lineId,episodeId))
  if(!target)return fail('NOT_FOUND')
  if(target.expiresAt && Date.parse(target.expiresAt)<=Date.now())return fail('ACCESS_DENIED')
  return {ok:true,data:target}
 }
}

export function server(manifest,catalog){
 const call=adapter(manifest,catalog)
 const base=new URL(manifest.baseUrl).pathname
 return createServer(async(req,res)=>{
  res.setHeader('Content-Type','application/json; charset=utf-8')
  res.setHeader('Cache-Control','no-store')
  const send=(status,payload)=>{res.statusCode=status;res.end(JSON.stringify(payload))}
  if(req.method==='GET'&&req.url===base+'manifest.json')return send(200,manifest)
  const op=['search','detail','play'].find(x=>req.url===base+x)
  if(!op||req.method!=='POST')return send(404,{ok:false,error:{code:'NOT_FOUND'}})
  if(req.headers['content-type']?.split(';')[0].trim().toLowerCase()!=='application/json')return send(415,{ok:false,error:{code:'INVALID_ARGUMENT'}})
  try{
   let size=0;const parts=[]
   for await(const part of req){
    size+=part.length
    if(size>8192)return send(413,{ok:false,error:{code:'INVALID_ARGUMENT'}})
    parts.push(part)
   }
   const result=call(op,JSON.parse(Buffer.concat(parts).toString('utf8')))
   send(result.ok?200:({NOT_FOUND:404,ACCESS_DENIED:403}[result.error.code]??400),result)
  }catch{send(400,{ok:false,error:{code:'INVALID_ARGUMENT'}})}
 })
}
if(process.argv[1]&&pathToFileURL(process.argv[1]).href===import.meta.url){
 const read=path=>JSON.parse(readFileSync(path,'utf8'))
 if(!process.argv[2]||!process.argv[3])throw new Error('Usage: node server.mjs manifest.json catalog.json')
 const api=server(read(process.argv[2]),read(process.argv[3]))
 api.listen(8175,'127.0.0.1',()=>console.log('Local source adapter listening on 127.0.0.1:8175'))
}
