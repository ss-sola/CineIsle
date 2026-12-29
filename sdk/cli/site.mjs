#!/usr/bin/env node
import {readFileSync} from 'node:fs'
import {spawn,execFile} from 'node:child_process'
import {readFile,mkdtemp,rm} from 'node:fs/promises'
import {tmpdir,homedir} from 'node:os'
import {join,dirname} from 'node:path'
import {fileURLToPath} from 'node:url'
import {setTimeout as sleep} from 'node:timers/promises'
import {promisify} from 'node:util'
import {pageScript} from '../javascript/site-extractor.mjs'
import {validateManifest,validateResponse} from '../javascript/source-api.mjs'

const errors=code=>({ok:false,error:{code}})
const command=promisify(execFile)
function definition(source){
  if(!/^[a-z][a-z0-9-]{1,40}$/.test(source))return null
  try{
    const data=JSON.parse(readFileSync(new URL('../../plugins/'+source+'/plugin.json',import.meta.url),'utf8'))
    const manifest=validateManifest(data.manifest)
    if(!data.rules||manifest.type!=='web')return null
    return {manifest,rules:data.rules}
  }catch{return null}
}
export function route(source,op,value){
  const data=definition(source)
  if(!data||!['search','detail'].includes(op)||typeof value!=='string'||
    /[\u0000-\u001f\u007f]/.test(value)||!value.trim()||Array.from(value.trim()).length>100)return null
  const {manifest:m,rules:r}=data
  if(op==='detail'){
    if(!(r.videoParts===2?/^\d{1,20}\/\d{1,20}$/:/^\d{1,20}$/).test(value))return null
    if(!['','.html','.htm'].includes(r.detailSuffix||''))return null
    return new URL(m.detail.prefix+value+(r.detailSuffix||''),m.baseUrl).href
  }
  const u=new URL(m.search.path,m.baseUrl)
  if(r.searchSuffix!=null){
    if(!['','.html','.htm','-------------.html'].includes(r.searchSuffix)||/[\\/]/.test(value)||['.','..'].includes(value.trim()))return null
    u.pathname+=encodeURIComponent(value.trim())+r.searchSuffix
  }else u.searchParams.set(m.search.queryKey,value.trim())
  return u.href
}

// Each read owns a browser process/state directory. Never attach to a user's tab.
export async function inspect(source,op,value,{timeout=42000,signal}={}){
  const url=route(source,op,value)
  if(!url)return errors('INVALID_ARGUMENT')
  const {manifest,rules}=definition(source)
  const dir=await mkdtemp(join(tmpdir(),'cineisle-read-'))
  const executable=process.env.CINE_BROWSE||join(homedir(),'.agents','skills','browse','dist',
      process.platform==='win32'?'browse.exe':'browse')
  const env={...process.env,BROWSE_STATE_FILE:join(dir,'browse.json')}
  if(process.platform==='win32'&&!env.PLAYWRIGHT_BROWSERS_PATH)
    env.PLAYWRIGHT_BROWSERS_PATH=join(env.LOCALAPPDATA,'ms-playwright')
  const server=spawn(process.execPath,[join(dirname(executable),'server-node.mjs')],
    {cwd:dir,env,windowsHide:true,stdio:'ignore'})
  const exit=new Promise(resolve=>{server.once('exit',resolve);server.once('error',resolve)})
  const end=Date.now()+timeout
  const run=async (...args)=>{
    const {stdout}=await command(executable,args,{env,cwd:dir,windowsHide:true,signal,
      timeout:Math.max(1,Math.min(22500,end-Date.now())),maxBuffer:2*1024*1024})
    return stdout.trim()
  }
  try{
    for(let i=0;i<50;i++){
      if(server.exitCode!=null)return errors('UNAVAILABLE')
      try {if((await readFile(env.BROWSE_STATE_FILE,'utf8')).length>0)break}catch{}
      await sleep(100,undefined,{signal})
    }
    let navigation=''
    try{navigation=await run('goto',url)}catch{ /* the DOM can still arrive after page timeout */ }
    const status=Number(/\((\d+)\)/.exec(navigation)?.[1])
    if(status===404)return errors('NOT_FOUND')
    if(status===429)return errors('RATE_LIMITED')
    if(status>=500)return errors('UNAVAILABLE')
    const script=pageScript({operation:op,url,host:new URL(manifest.baseUrl).host,detailPrefix:manifest.detail.prefix,rules})
    let pending=0
    while(Date.now()<end && !signal?.aborted){
      const raw=await run('js',script).catch(()=>'')
      if(raw) {
        let outcome
        try {outcome=JSON.parse(raw)}catch{}
        if(outcome?.ok===true && status!==403)return validateResponse(outcome,op,manifest,op==='search'?1:value)
        if(outcome?.ok===false){
          if(outcome.error?.code==='VERIFICATION_REQUIRED'||outcome.error?.code==='LOGIN_REQUIRED')return validateResponse(outcome,op,manifest)
          if(outcome.error?.code==='PENDING')pending++
          if(status===403 && pending>=3)return errors('ACCESS_DENIED')
          if(outcome.error?.code==='PAGE_CHANGED' && navigation.includes('Navigated'))return outcome
          if(outcome.error?.code==='POLICY_DENIED')return errors(navigation.includes('Navigated')?'POLICY_DENIED':'UNAVAILABLE')
          if(['ACCESS_DENIED','RATE_LIMITED','NOT_FOUND'].includes(outcome.error?.code))return outcome
        }
      }
      await sleep(450,undefined,{signal})
    }
    return errors(signal?.aborted?'CANCELLED':status===403?'ACCESS_DENIED':'TIMEOUT')
  }catch{return errors(signal?.aborted?'CANCELLED':'UNAVAILABLE')}
  finally{
    if(server.exitCode==null)server.kill()
    await Promise.race([exit,sleep(800)])
    // Only the unique temporary directory created above is owned by this invocation.
    await rm(dir,{recursive:true,force:true,maxRetries:2}).catch(()=>{})
  }
}

if(process.argv[1]===fileURLToPath(import.meta.url)){
  const [op,source,value]=process.argv.slice(2)
  const result=await inspect(source,op,value).catch(()=>errors('UNAVAILABLE'))
  process.stdout.write(JSON.stringify(result)+'\n')
  if(!result.ok)process.exitCode=1
}


