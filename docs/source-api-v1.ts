/** CineIsle Source API v1 · 宿主与片源适配器的边界。 */
export type ID = string
export type HttpsUrl = `https://${string}`
export interface WebManifest {
  apiVersion: 1
  id: ID
  name: string
  version: string
  type: 'web'
  baseUrl: HttpsUrl
  /** Search, episode details and direct playable media are mandatory. */
  capabilities: ['search','detail','play']
  search: {path: string, queryKey: string, mode: 'dynamic'|'document'|'verification'}
  detail: {prefix: string}
  play: {kind: 'media', prefix: string}
}
/** Owned HTTPS JSON API. POST search/detail/play relative to baseUrl. */
export interface HttpManifest {
  apiVersion: 1
  id: ID
  name: string
  version: string
  type: 'http'
  baseUrl: HttpsUrl
  capabilities: ['search','detail','play'] | ['search','detail','play','download']
}
export type SourceManifest = WebManifest | HttpManifest

/** Declarative only. The reader does not accept arbitrary code. */
export interface WebRules {
  card: string
  heading: string
  episode: string
  episodePath: string
  link?: string
  name?: string
  cover?: string
  poster?: string
  remark?: string
  year?: string
  description?: string
  videoParts?: 1|2
  detailSuffix?: ''|'.html'|'.htm'
  searchSuffix?: ''|'.html'|'.htm'|'-------------.html'
  tabs?: string
  tabName?: string
  panel?: string
  linePanelKey?: string
  lineParam?: string
  preferredLine?: string
  skipEpisode?: string
  labelFromText?: boolean
  firstPartyFrames?: boolean
  loginPath?: string
  loginForm?: string
  verificationForm?: string
  captchaPaths?: string[]
  autoSearch?: boolean
  /** Optional HTTPS port 65 support for segments only. */
  segmentOrigins?: HttpsUrl[]
  documentPlayback?: 'playerJson'|'frameUrl'
  framePath?: string
  singleList?: boolean
}
export type InstalledPlugin = HttpManifest | {manifest:WebManifest, rules: WebRules}

export interface Summary {
  id: ID
  title: string
  detailUrl?: HttpsUrl
  cover?: HttpsUrl
  year?: number
  region?: string
  kind?: 'movie'|'series'|'other'
  status?: 'ongoing'|'completed'|'unknown'
  remark?: string
  rating?: {label: string, value: number}
  tags?: string[]
}
export interface SearchPage {
  page: number
  items: Summary[]
  hasMore: boolean | null
}
export interface Episode {
  id: ID
  title: string
  number?: number
  pageUrl?: HttpsUrl
}
export interface Line {
  id: ID
  name: string
  qualityLabel?: string
  episodes: Episode[]
}
export interface Detail extends Summary {
  aliases?: string[]
  description?: string
  directors?: string[]
  cast?: string[]
  complete: boolean
  lines: Line[]
}
// 0.8 host saves may use a normal validated play response. An explicit
// false refuses saving. True remains the legacy HTTP/MP4 grant only.
export type PlayTarget = {
  kind:'media', url:HttpsUrl, expiresAt?:string|null,
  subtitles?:{language:string,name:string,url:HttpsUrl}[]
} & (
  | {type:'mp4', downloadAllowed?:boolean}
  | {type:'hls'|'dash', downloadAllowed?:false}
)
export type Failure =
  | {code:'LOGIN_REQUIRED'|'VERIFICATION_REQUIRED',pageUrl:HttpsUrl}
  | {code:'RATE_LIMITED',retryAfterSeconds?:number}
  | {code:'NO_MEDIA'|'MEDIA_UNPLAYABLE'|'INVALID_ARGUMENT'|'NOT_FOUND'|'ACCESS_DENIED'|'UNAVAILABLE'|
           'TIMEOUT'|'CANCELLED'|'PAGE_CHANGED'|'INVALID_RESPONSE'|
           'POLICY_DENIED'|'UNSUPPORTED_MEDIA'}
export type Result<T> = {ok:true,data:T}|{ok:false,error:Failure}
export interface SourceProvider {
  search(input:{keyword:string,page:number}): Promise<Result<SearchPage>>
  detail(input:{videoId:ID}): Promise<Result<Detail>>
  play(input:{videoId:ID,lineId:ID,episodeId:ID}): Promise<Result<PlayTarget>>
}
export interface SampleBundle<M extends SourceManifest = WebManifest> {
  manifests: M[]
  samples: (Detail & {pluginId: ID})[]
}
