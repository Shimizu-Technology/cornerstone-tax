import { describe, expect, it } from 'vitest'
import { getSafeExternalUrl, isSafeExternalUrl } from './safeExternalUrl'

describe('safeExternalUrl', () => {
  it('allows https URLs in both dev and production modes', () => {
    expect(isSafeExternalUrl('https://payroll.cornerstone.example/app/client-inbox?client=88', false)).toBe(true)
    expect(getSafeExternalUrl('  https://payroll.cornerstone.example/app/client-inbox  ', false)).toBe(
      'https://payroll.cornerstone.example/app/client-inbox'
    )
  })

  it('allows http localhost and 127.0.0.1 only in dev mode and rejects them in production mode', () => {
    expect(isSafeExternalUrl('http://localhost:5174/app/client-inbox', true)).toBe(true)
    expect(isSafeExternalUrl('http://127.0.0.1:5174/app/client-inbox', true)).toBe(true)

    expect(isSafeExternalUrl('http://localhost:5174/app/client-inbox', false)).toBe(false)
    expect(isSafeExternalUrl('http://127.0.0.1:5174/app/client-inbox', false)).toBe(false)
    expect(getSafeExternalUrl('http://localhost:5174/app/client-inbox', false)).toBeNull()
  })

  it('rejects javascript:, data:, non-local http:, and blank or malformed URLs', () => {
    expect(isSafeExternalUrl('javascript:alert(1)', true)).toBe(false)
    expect(isSafeExternalUrl('javascript:alert(1)', false)).toBe(false)
    expect(isSafeExternalUrl('data:text/html,<script>alert(1)</script>', true)).toBe(false)
    expect(isSafeExternalUrl('http://payroll.cornerstone.example/app/client-inbox', true)).toBe(false)
    expect(isSafeExternalUrl('', true)).toBe(false)
    expect(isSafeExternalUrl(null, true)).toBe(false)
    expect(isSafeExternalUrl(undefined, false)).toBe(false)
    expect(isSafeExternalUrl('not-a-url', true)).toBe(false)
  })
})
