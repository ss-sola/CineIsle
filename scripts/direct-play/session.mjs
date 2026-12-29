import {execFile,spawn} from 'node:child_process'
import {createInterface} from 'node:readline'
import {setTimeout as sleep} from 'node:timers/promises'
import {play,observePage} from '../../sdk/javascript/direct-play.mjs'

// Local IPC: the user-facing window lives across changes. Only a selection
// number and a request epoch come back from the window. URLs stay in memory.
export function makeSession({manifest,detail,line,send,observe}) {
  let current,closed=false
  function cancel(){
    current?.controller.abort()
    current?.complete?.(false)
    current=undefined
  }
  async function select(epoch,number) {
    const ep=line.episodes[number-1]
    if(closed || !ep || !Number.isSafeInteger(epoch))return
    cancel()
    const session={epoch,controller:new AbortController()}
    current=session
    const result=await play({videoId:detail.id,lineId:line.id,episodeId:ep.id},{
      manifest,detail,observe,signal:session.controller.signal,
      openFirstFrame:async item=>{
        if(session!==current || /[\t\n\r]/.test(item.url))return false
        return new Promise(resolve=>{
          session.complete=ready=>{session.complete=null;resolve(ready)}
          send(['MEDIA',epoch,item.url])
        })
      }
    })
    if(session!==current || closed)return
    if(!result.ok)send(['FAIL',epoch,result.error.code])
    current=undefined
  }
  return {
    receive(message) {
      const [verb,nonce,n]=message.trim().split(' ')
      const epoch=Number(nonce)
      if(verb==='LOAD') return select(epoch,Number(n))
      if(!current || epoch!==current.epoch)return
      if(verb==='CANCEL')cancel()
      if(verb==='READY'||verb==='REJECT')current.complete?.(verb==='READY')
    },
    close(){closed=true;cancel()}
  }
}

function browser(args,signal) {
  return new Promise(resolve=>{
    if(signal.aborted){resolve('');return}
    execFile(process.env.CINE_BROWSE,args,{encoding:'utf8',windowsHide:true,timeout:23000,
      maxBuffer:256*1024,signal},(error,stdout)=>resolve(error?'':stdout.trim()))
  })
}

async function* liveObservation(url,signal){
  const start=Date.now()
  await browser(['goto',url],signal)
  let matched=false
  const query='JSON.stringify(('+observePage.toString()+')())'
  while(!signal.aborted && Date.now()-start<52000){
    const raw=await browser(['js',query],signal)
    let observed
    try{observed=JSON.parse(raw)}catch{}
    if(observed?.page===url){matched=true;yield observed}
    await sleep(420,undefined,{signal})
  }
  if(!matched)throw new Error('Page unavailable')
}

export function launch(manifest,detail,line,episode){
  if(!line?.episodes[episode-1])throw new RangeError('Unknown episode')
  const native=spawn('C:/Windows/SysWOW64/WindowsPowerShell/v1.0/powershell.exe',[
    '-NoProfile','-STA','-File',import.meta.dirname+'/cinema.ps1',
    '-Count',String(line.episodes.length),'-Initial',String(episode),
    '-DisplayTitle',detail.title+' · '+manifest.name+' · '+line.name
  ],{windowsHide:true,stdio:['pipe','pipe','pipe']})
  const session=makeSession({manifest,detail,line,observe:liveObservation,
    send:words=>{if(native.stdin.writable)native.stdin.write(words.join('\t')+'\n')}})
  native.stdin.on('error',()=>session.close())
  // Protect signed addresses even when the underlying player logs an error.
  native.stderr.resume()
  const input=createInterface({input:native.stdout})
  input.on('line',msg=>session.receive(msg))
  return new Promise((resolve,reject)=>{
    native.on('error',()=>{session.close();reject(new Error('Could not launch the x86 player'))})
    native.on('close',code=>{
      session.close()
      if(code)console.error('VLC host failed. Verify 32-bit VLC 3 and local PowerShell configuration.')
      resolve(code??1)
    })
  })
}
