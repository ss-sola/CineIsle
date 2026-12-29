import type {HttpManifest, PlayTarget, Result, SearchPage, WebManifest} from '../../docs/source-api-v1'

export const authorizedSource: HttpManifest = {
  apiVersion: 1, id:'org.example.films', name:'Private library', version:'1.2.3', type:'http',
  baseUrl:'https://api.example.org/v1/', 
  capabilities:['search','detail','play','download'],
}

export const ok: Result<PlayTarget> = {
  ok:true, data:{kind:'media',type:'mp4',url:'https://media.example.org/clip.mp4',downloadAllowed:true}
}
export const unknownPages: SearchPage = {items:[{id:'3959/153',title:'Example'}],page:1,hasMore:null}
export const denied: Result<PlayTarget> = {
  ok:false, error:{code:'LOGIN_REQUIRED',pageUrl:'https://example.org/account'}
}
// These negative cases must stay unassignable. A contract regression would
// leave an unused @ts-expect-error directive and fail the type check.
// @ts-expect-error web providers cannot directly authorize offline copies
export const webDownload: WebManifest['capabilities'] = ['search','detail','play','download']
// @ts-expect-error external page is not a playable result
export const external: PlayTarget = {kind:'external',pageUrl:'https://example.org/video/12'}
// @ts-expect-error never expose local browser object URLs
export const browserObject: PlayTarget = {kind:'media',type:'mp4',url:'blob:https://example.org/object'}
// @ts-expect-error version 1 uses opaque string IDs, including numeric-looking ones
export const numericId: SearchPage = {items:[{id:12, title:'Example'}],page:1,hasMore:false}

export const stream: PlayTarget = {kind:'media',type:'dash',url:'https://media.example.org/master.mpd'}
// @ts-expect-error the DASH profile only supports streaming
export const invalidDownload: PlayTarget = {kind:'media',type:'dash',url:'https://media.example.org/master.mpd',downloadAllowed:true}
