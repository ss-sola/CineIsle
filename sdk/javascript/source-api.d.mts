import type {
  SourceManifest, SearchPage, Detail, PlayTarget, Result,
} from '../../docs/source-api-v1.js'

export class ProtocolError extends Error {
  constructor(code: string, field: string)
  readonly code: string
  readonly field: string
}

/** Pass a validated manifest to enforce per-resource URL and offline permissions. */
export function isSafeCatalogId(value: unknown): value is string
export function validateManifest(input: unknown): SourceManifest
export function validateSearchPage(
  input: unknown, manifest?: SourceManifest, expectedPage?: number
): SearchPage
export function validateDetail(
  input: unknown, manifest?: SourceManifest, expectedId?: string
): Detail
export function validateMediaTarget(
  input: unknown, manifest?: SourceManifest
): PlayTarget
export function validateResponse(
  input: unknown, operation: 'search', manifest?: SourceManifest, expectedPage?: number
): Result<SearchPage>
export function validateResponse(
  input: unknown, operation: 'detail', manifest?: SourceManifest, expectedId?: string
): Result<Detail>
export function validateResponse(
  input: unknown, operation: 'play', manifest?: SourceManifest
): Result<PlayTarget>

