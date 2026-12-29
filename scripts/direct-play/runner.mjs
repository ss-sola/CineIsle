import {execFileSync,spawnSync} from 'node:child_process'
import {readFileSync} from 'node:fs'
import {play,observePage} from '../../sdk/javascript/direct-play.mjs'
const bundle=JSON.parse(readFileSync(new URL('../../docs/CineIsle-sources.json',import.meta.url),'utf8'))
const b=process.env.CINE_BROWSE
const run=(...args)=>{try{return execFileSync(b,args,{encoding:'utf8',windowsHide:true,timeout:26000,stdio:['ignore','pipe','pipe']})}catch{return ''}}
const pause=n=>new Promise(r=>setTimeout(r,n))
for(const spec of process.argv.slice(2)){
 const [index,which,episode]=spec.split(':').map(Number)
 const manifest=bundle.manifests[index],detail=bundle.samples[index],line=detail.lines[which]
 if(process.env.CINE_PLAY==='1'){const {launch}=await import('./session.mjs');process.exitCode=await launch(manifest,detail,line,episode);continue}
 const ep=line.episodes[episode-1]
 const begin=Date.now()
 console.log(manifest.name,line.name,ep.title)
 const result=await play({videoId:detail.id,lineId:line.id,episodeId:ep.id},{manifest,detail,
 async *observe(url){
  run('goto',url)
  let matched=false
  for(let j=0;j<70 && Date.now()-begin<52000;j++){
   const raw=run('js','JSON.stringify(('+observePage.toString()+')())')
   try{const o=JSON.parse(raw.trim());if(o.page===url){matched=true;yield o}}catch{}
   await pause(400)
  }
  if(!matched)throw new Error("Navigation failed")
 },
 async openFirstFrame(item){
  console.log('candidate',item.type,new URL(item.url).hostname,'after',Date.now()-begin,'ms')
  const res=spawnSync('C:/Windows/SysWOW64/WindowsPowerShell/v1.0/powershell.exe',['-NoProfile','-File',import.meta.dirname+'/native.ps1',...(process.env.CINE_PLAY==='1'?[]:['-Probe'])],{input:JSON.stringify(item),encoding:'utf8',windowsHide:process.env.CINE_PLAY!=='1',timeout:process.env.CINE_PLAY==='1'?0:33000})
  console.log('native',res.stdout?.trim()||('exit '+res.status))
  return res.status===0
 }})
 console.log(result.ok?'decoded':result.error.code);if(!result.ok)process.exitCode=1
}

