import { describe, expect, it } from 'vitest'

import {
  buildStaffSignInUrl,
  clearSafeStaffReturnUrl,
  crossesAuthEntrance,
  isClerkConfigured,
  isProductionAuthUnavailable,
  isSharedStaffPath,
  normalizeOrigin,
  readSafeStaffReturnUrl,
  resolveAllowedRedirectOrigins,
  resolveSplitOrigins,
  resolveClientHomeUrl,
  resolveClientPortalUrl,
  resolveCrossOriginRedirect,
  resolveStaffSignInTargetUrl,
  resolveClerkRuntimeConfig,
  resolveSafeStaffReturnUrl,
  saveSafeStaffReturnUrl,
} from './authConfiguration'

describe('authentication deployment configuration', () => {
  it.each([
    undefined,
    '',
    '   ',
    'YOUR_PUBLISHABLE_KEY',
    'pk_live_...',
    'pk_test_xxxxx',
    'pk_test_abc123',
  ])(
    'treats %p as an unconfigured Clerk key',
    (publishableKey) => {
      expect(isClerkConfigured(publishableKey)).toBe(false)
    },
  )

  it('accepts a configured Clerk publishable key', () => {
    expect(isClerkConfigured('pk_live_Y29ybmVyc3RvbmUuZXhhbXBsZSQ')).toBe(true)
  })

  it('fails closed when production is missing Clerk', () => {
    expect(isProductionAuthUnavailable({ isClerkEnabled: false, isProduction: true })).toBe(true)
  })

  it('retains the local development bypass only outside production', () => {
    expect(isProductionAuthUnavailable({ isClerkEnabled: false, isProduction: false })).toBe(false)
  })

  it('does not block a production deployment with Clerk configured', () => {
    expect(isProductionAuthUnavailable({ isClerkEnabled: true, isProduction: true })).toBe(false)
  })

  describe('shared Payroll staff entrance issuer selection', () => {
    const taxKey = 'pk_live_dGF4LmNvcm5lcnN0b25lLmV4YW1wbGUk'
    const payrollKey = 'pk_live_cGF5cm9sbC5jb3JuZXJzdG9uZS5leGFtcGxlJA'

    it('matches only /staff and /admin path boundaries case-insensitively', () => {
      expect(isSharedStaffPath('/staff')).toBe(true)
      expect(isSharedStaffPath('/staff/sign-in')).toBe(true)
      expect(isSharedStaffPath('/admin')).toBe(true)
      expect(isSharedStaffPath('/admin/users')).toBe(true)
      expect(isSharedStaffPath('/ADMIN')).toBe(true)
      expect(isSharedStaffPath('/ADMIN/returns/123')).toBe(true)
      expect(isSharedStaffPath('/STAFF')).toBe(true)
      expect(isSharedStaffPath('/STAFF/sign-in')).toBe(true)

      expect(isSharedStaffPath('/')).toBe(false)
      expect(isSharedStaffPath('/portal')).toBe(false)
      expect(isSharedStaffPath('/portal/returns')).toBe(false)
      expect(isSharedStaffPath('/staffing')).toBe(false)
      expect(isSharedStaffPath('/administrator')).toBe(false)
    })

    it('validates safe staff return URLs and falls back to /admin for invalid or external URLs', () => {
      expect(resolveSafeStaffReturnUrl('/admin/returns/123?tab=documents#files')).toBe(
        '/admin/returns/123?tab=documents#files',
      )
      expect(resolveSafeStaffReturnUrl('/admin/time?date=2026-12-06#active')).toBe(
        '/admin/time?date=2026-12-06#active',
      )
      expect(resolveSafeStaffReturnUrl('/ADMIN/clients?search=doe')).toBe('/ADMIN/clients?search=doe')
      expect(resolveSafeStaffReturnUrl(null)).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('https://evil.example.com/admin')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('//evil.example.com/admin')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('/\\evil.com')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('/\t/evil.com')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('/admin\r\nSet-Cookie:x=1')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('/admin/../portal')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('/admin/%2e%2e/portal')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('/portal/returns')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('/staff/sign-in')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('javascript:alert(1)')).toBe('/admin')
    })

    it('builds safe /staff/sign-in URLs and persists validated return_to across MFA substeps', () => {
      expect(buildStaffSignInUrl('/admin')).toBe('/staff/sign-in')
      expect(buildStaffSignInUrl('//evil.com')).toBe('/staff/sign-in')
      expect(buildStaffSignInUrl('/portal/returns')).toBe('/staff/sign-in')
      expect(buildStaffSignInUrl('/admin/time?date=2026-12-06#active')).toBe(
        '/staff/sign-in?return_to=%2Fadmin%2Ftime%3Fdate%3D2026-12-06%23active',
      )

      clearSafeStaffReturnUrl()
      expect(readSafeStaffReturnUrl()).toBe('/admin')

      saveSafeStaffReturnUrl('/admin/time?date=2026-12-06#active')
      expect(readSafeStaffReturnUrl()).toBe('/admin/time?date=2026-12-06#active')

      // Invalid values clear stored return_to instead of retaining stale/unsafe targets
      saveSafeStaffReturnUrl('//evil.com')
      expect(readSafeStaffReturnUrl()).toBe('/admin')
    })

    it('detects cross-entrance navigation only when shared staff login is enabled', () => {
      expect(
        crossesAuthEntrance({
          fromPathname: '/',
          toPathname: '/admin',
          sharedStaffLoginFlag: 'true',
        }),
      ).toBe(true)
      expect(
        crossesAuthEntrance({
          fromPathname: '/admin/clients',
          toPathname: '/',
          sharedStaffLoginFlag: 'true',
        }),
      ).toBe(true)
      expect(
        crossesAuthEntrance({
          fromPathname: '/',
          toPathname: '/portal',
          sharedStaffLoginFlag: 'true',
        }),
      ).toBe(false)
      expect(
        crossesAuthEntrance({
          fromPathname: '/admin',
          toPathname: '/admin/users',
          sharedStaffLoginFlag: 'true',
        }),
      ).toBe(false)
      expect(
        crossesAuthEntrance({
          fromPathname: '/',
          toPathname: '/admin',
          sharedStaffLoginFlag: 'false',
        }),
      ).toBe(false)
    })

    it('keeps all routes on the legacy Tax Clerk key when the feature flag is off', () => {
      const config = resolveClerkRuntimeConfig({
        pathname: '/admin',
        taxPublishableKey: taxKey,
        payrollPublishableKey: payrollKey,
        sharedStaffLoginFlag: undefined,
      })

      expect(config.authEntrance).toBe('legacy')
      expect(config.publishableKey).toBe(taxKey)
      expect(config.isClerkEnabled).toBe(true)
      expect(config.afterSignOutUrl).toBe('/')
    })

    it('uses the Payroll Clerk key for /staff and /admin when enabled', () => {
      for (const pathname of ['/staff', '/staff/sign-in', '/admin', '/admin/clients']) {
        const config = resolveClerkRuntimeConfig({
          pathname,
          taxPublishableKey: taxKey,
          payrollPublishableKey: payrollKey,
          sharedStaffLoginFlag: 'true',
        })

        expect(config.authEntrance).toBe('payroll_staff')
        expect(config.publishableKey).toBe(payrollKey)
        expect(config.isClerkEnabled).toBe(true)
        expect(config.afterSignOutUrl).toBe('/staff/sign-in')
        expect(config.signInUrl).toBe('/staff/sign-in')
      }
    })

    it('keeps public and /portal routes strictly on the Tax Clerk key when enabled', () => {
      for (const pathname of ['/', '/contact', '/portal', '/portal/documents']) {
        const config = resolveClerkRuntimeConfig({
          pathname,
          taxPublishableKey: taxKey,
          payrollPublishableKey: payrollKey,
          sharedStaffLoginFlag: 'true',
        })

        expect(config.authEntrance).toBe('legacy')
        expect(config.publishableKey).toBe(taxKey)
        expect(config.isClerkEnabled).toBe(true)
        expect(config.afterSignOutUrl).toBe('/')
      }
    })

    it('fails closed on /staff and /admin if Payroll key is missing when enabled', () => {
      const config = resolveClerkRuntimeConfig({
        pathname: '/staff/sign-in',
        taxPublishableKey: taxKey,
        payrollPublishableKey: undefined,
        sharedStaffLoginFlag: 'true',
      })

      expect(config.authEntrance).toBe('payroll_staff')
      expect(config.publishableKey).toBeUndefined()
      expect(config.isClerkEnabled).toBe(false)
    })
  })
})

describe('split staff/client origins', () => {
  const staffOrigin = 'https://tax.shimizu-technology.com'
  const clientOrigin = 'https://cornerstone-accounting.tax'

  const redirect = (
    overrides: Partial<Parameters<typeof resolveCrossOriginRedirect>[0]> & { currentOrigin: string },
  ) =>
    resolveCrossOriginRedirect({
      pathname: '/',
      search: '',
      hash: '',
      sharedStaffLoginFlag: 'true',
      staffOrigin,
      clientOrigin,
      ...overrides,
    })

  describe('normalizeOrigin', () => {
    it.each([
      ['https://tax.shimizu-technology.com', 'https://tax.shimizu-technology.com'],
      ['https://tax.shimizu-technology.com/', 'https://tax.shimizu-technology.com'],
      ['  http://localhost:5173  ', 'http://localhost:5173'],
      ['HTTPS://Tax.Example.com:443', 'https://tax.example.com'],
    ])('normalizes %p', (raw, expected) => {
      expect(normalizeOrigin(raw)).toBe(expected)
    })

    it.each([
      undefined,
      null,
      '',
      '   ',
      'tax.shimizu-technology.com',
      'ftp://tax.example.com',
      'javascript:alert(1)',
      'https://tax.example.com/staff',
      'https://tax.example.com?x=1',
      'https://tax.example.com/#hash',
      'https://tax.example.com#',
      'https://user:pw@tax.example.com',
      'https://',
      '*',
    ])('rejects %p', (raw) => {
      expect(normalizeOrigin(raw)).toBeUndefined()
    })
  })

  describe('resolveCrossOriginRedirect with the flag ON', () => {
    it('sends a client-origin /admin bookmark to the staff origin sign-in, preserving query and hash', () => {
      expect(
        redirect({
          currentOrigin: clientOrigin,
          pathname: '/admin/time',
          search: '?date=2026-12-06',
          hash: '#active',
        }),
      ).toBe(
        `${staffOrigin}/staff/sign-in?return_to=${encodeURIComponent('/admin/time?date=2026-12-06#active')}`,
      )
    })

    it('uses the bare sign-in URL for /admin and /staff bookmarks', () => {
      expect(redirect({ currentOrigin: clientOrigin, pathname: '/admin' })).toBe(`${staffOrigin}/staff/sign-in`)
      expect(redirect({ currentOrigin: clientOrigin, pathname: '/staff' })).toBe(`${staffOrigin}/staff/sign-in`)
    })

    it('carries a safe return_to from /staff/sign-in (with non-Clerk hash) to the staff origin', () => {
      expect(
        redirect({
          currentOrigin: clientOrigin,
          pathname: '/staff/sign-in',
          search: '?return_to=%2Fadmin%2Freturns%2F7%3Ftab%3Ddocuments',
          hash: '#files',
        }),
      ).toBe(
        `${staffOrigin}/staff/sign-in?return_to=${encodeURIComponent('/admin/returns/7?tab=documents#files')}`,
      )
      expect(
        redirect({
          currentOrigin: clientOrigin,
          pathname: '/staff/sign-in',
          search: '?redirect_url=%2Fadmin%2Ftime',
        }),
      ).toBe(`${staffOrigin}/staff/sign-in?return_to=${encodeURIComponent('/admin/time')}`)
    })

    it.each([
      '//evil.example.com',
      'https://evil.example.com/admin',
      '/portal/returns',
      '/admin/../portal',
      '\\evil.example.com',
      'javascript:alert(1)',
    ])('rejects invalid return_to %p back to /admin', (badReturnTo) => {
      expect(
        redirect({
          currentOrigin: clientOrigin,
          pathname: '/staff/sign-in',
          search: `?return_to=${encodeURIComponent(badReturnTo)}`,
        }),
      ).toBe(`${staffOrigin}/staff/sign-in`)
    })

    it('does not forward Clerk-internal hashes', () => {
      expect(
        redirect({
          currentOrigin: clientOrigin,
          pathname: '/staff/sign-in',
          search: '?return_to=%2Fadmin%2Ftime',
          hash: '#__clerk_ticket=abc',
        }),
      ).toBe(`${staffOrigin}/staff/sign-in?return_to=${encodeURIComponent('/admin/time')}`)
    })

    it('redirects / on the staff origin to /staff/sign-in', () => {
      expect(redirect({ currentOrigin: staffOrigin, pathname: '/' })).toBe(`${staffOrigin}/staff/sign-in`)
    })

    it('bounces /portal and public routes on the staff origin to the client origin', () => {
      expect(
        redirect({ currentOrigin: staffOrigin, pathname: '/portal/returns/9', search: '?a=1', hash: '#b' }),
      ).toBe(`${clientOrigin}/portal/returns/9?a=1#b`)
      expect(redirect({ currentOrigin: staffOrigin, pathname: '/contact' })).toBe(`${clientOrigin}/contact`)
    })

    it('does not redirect at all when no client origin is configured (partial config)', () => {
      expect(redirect({ currentOrigin: staffOrigin, pathname: '/portal', clientOrigin: undefined })).toBeNull()
      expect(redirect({ currentOrigin: staffOrigin, pathname: '/', clientOrigin: undefined })).toBeNull()
      expect(redirect({ currentOrigin: clientOrigin, pathname: '/admin', clientOrigin: undefined })).toBeNull()
    })

    it('does not redirect at all when no staff origin is configured (partial config)', () => {
      expect(redirect({ currentOrigin: clientOrigin, pathname: '/admin', staffOrigin: undefined })).toBeNull()
      expect(redirect({ currentOrigin: staffOrigin, pathname: '/portal', staffOrigin: undefined })).toBeNull()
    })

    it('strips Clerk-internal hashes from /admin bookmarks too', () => {
      expect(
        redirect({
          currentOrigin: clientOrigin,
          pathname: '/admin/time',
          search: '?x=1',
          hash: '#__clerk_ticket=abc',
        }),
      ).toBe(`${staffOrigin}/staff/sign-in?return_to=${encodeURIComponent('/admin/time?x=1')}`)
      expect(
        redirect({ currentOrigin: clientOrigin, pathname: '/admin/time', search: '', hash: '#notes' }),
      ).toBe(`${staffOrigin}/staff/sign-in?return_to=${encodeURIComponent('/admin/time#notes')}`)
    })

    it('keeps staff routes on the staff origin and client routes on the client origin', () => {
      expect(redirect({ currentOrigin: staffOrigin, pathname: '/staff/sign-in' })).toBeNull()
      expect(redirect({ currentOrigin: staffOrigin, pathname: '/admin/time', search: '?x=1' })).toBeNull()
      expect(redirect({ currentOrigin: clientOrigin, pathname: '/' })).toBeNull()
      expect(redirect({ currentOrigin: clientOrigin, pathname: '/portal/returns' })).toBeNull()
    })
  })

  describe('resolveCrossOriginRedirect with the flag OFF (rollback)', () => {
    const off = { sharedStaffLoginFlag: 'false' as string | undefined }

    it('sends /staff and /staff/sign-in on the staff origin back to the client origin /admin destination', () => {
      expect(redirect({ ...off, currentOrigin: staffOrigin, pathname: '/staff' })).toBe(`${clientOrigin}/admin`)
      expect(redirect({ ...off, currentOrigin: staffOrigin, pathname: '/staff/sign-in' })).toBe(
        `${clientOrigin}/admin`,
      )
      expect(
        redirect({
          ...off,
          currentOrigin: staffOrigin,
          pathname: '/staff/sign-in',
          search: '?return_to=%2Fadmin%2Ftime%3Fdate%3D2026-12-06',
          hash: '#active',
        }),
      ).toBe(`${clientOrigin}/admin/time?date=2026-12-06#active`)
      expect(
        redirect({
          ...off,
          currentOrigin: staffOrigin,
          pathname: '/staff/sign-in',
          search: '?return_to=https%3A%2F%2Fevil.example.com',
        }),
      ).toBe(`${clientOrigin}/admin`)
    })

    it('recovers the saved return_to for queryless sign-in substeps, but a fresh /staff/sign-in still defaults to /admin', () => {
      try {
        saveSafeStaffReturnUrl('/admin/time?date=2026-12-06')
        expect(
          redirect({ ...off, currentOrigin: staffOrigin, pathname: '/staff/sign-in/factor-two' }),
        ).toBe(`${clientOrigin}/admin/time?date=2026-12-06`)
        expect(
          redirect({ ...off, currentOrigin: staffOrigin, pathname: '/staff/sign-in/factor-two/' }),
        ).toBe(`${clientOrigin}/admin/time?date=2026-12-06`)
        // An explicit return_to on the substep wins over storage.
        expect(
          redirect({
            ...off,
            currentOrigin: staffOrigin,
            pathname: '/staff/sign-in/factor-two',
            search: '?return_to=%2Fadmin%2Freturns',
          }),
        ).toBe(`${clientOrigin}/admin/returns`)
        // The bare entrance does not read storage.
        expect(redirect({ ...off, currentOrigin: staffOrigin, pathname: '/staff/sign-in' })).toBe(
          `${clientOrigin}/admin`,
        )
        expect(redirect({ ...off, currentOrigin: staffOrigin, pathname: '/staff' })).toBe(`${clientOrigin}/admin`)

        // Unsafe stored values fall back to /admin.
        window.sessionStorage.setItem('cst_staff_return_to', 'https://evil.example.com')
        expect(
          redirect({ ...off, currentOrigin: staffOrigin, pathname: '/staff/sign-in/factor-two' }),
        ).toBe(`${clientOrigin}/admin`)
      } finally {
        clearSafeStaffReturnUrl()
      }
    })

    it('preserves /admin bookmarks, /, and /portal on the client origin', () => {
      expect(
        redirect({ ...off, currentOrigin: staffOrigin, pathname: '/admin/time', search: '?d=1', hash: '#x' }),
      ).toBe(`${clientOrigin}/admin/time?d=1#x`)
      expect(redirect({ ...off, currentOrigin: staffOrigin, pathname: '/' })).toBe(`${clientOrigin}/`)
      expect(redirect({ ...off, currentOrigin: staffOrigin, pathname: '/portal/returns' })).toBe(
        `${clientOrigin}/portal/returns`,
      )
    })

    it('never redirects on the client origin, so live cornerstone-accounting.tax is untouched', () => {
      for (const flag of [undefined, '', 'false', 'FALSE', '1']) {
        for (const pathname of ['/', '/portal/returns', '/admin', '/admin/time', '/staff', '/staff/sign-in']) {
          expect(
            redirect({ currentOrigin: clientOrigin, pathname, sharedStaffLoginFlag: flag }),
          ).toBeNull()
        }
      }
    })

    it('does nothing without a client origin to return to', () => {
      expect(redirect({ ...off, currentOrigin: staffOrigin, pathname: '/staff', clientOrigin: undefined })).toBeNull()
    })
  })

  describe('zero redirect loops', () => {
    const paths = [
      '/',
      '/contact',
      '/portal',
      '/portal/returns/9',
      '/staff',
      '/staff/sign-in',
      '/staff/sign-in?return_to=%2Fadmin%2Ftime',
      '/admin',
      '/admin/time?d=1#x',
    ]

    it.each(['true', 'false'])('settles after at most one hop with the flag %s', (flag) => {
      for (const startOrigin of [clientOrigin, staffOrigin]) {
        for (const path of paths) {
          const first = new URL(path, startOrigin)
          const hop1 = redirect({
            currentOrigin: first.origin,
            pathname: first.pathname,
            search: first.search,
            hash: first.hash,
            sharedStaffLoginFlag: flag,
          })
          if (!hop1) continue
          const next = new URL(hop1)
          const hop2 = redirect({
            currentOrigin: next.origin,
            pathname: next.pathname,
            search: next.search,
            hash: next.hash,
            sharedStaffLoginFlag: flag,
          })
          expect(hop2, `${startOrigin}${path} -> ${hop1} must be terminal`).toBeNull()
        }
      }
    })
  })

  describe('http/https scheme mismatch (Netlify upgrades http to https)', () => {
    const httpStaff = 'http://tax.shimizu-technology.com'

    it('never redirects to an http: staff origin whose host is the https page we are already on', () => {
      for (const pathname of ['/', '/admin', '/admin/time', '/staff/sign-in', '/portal']) {
        for (const flag of ['true', 'false']) {
          expect(
            redirect({
              currentOrigin: 'https://tax.shimizu-technology.com',
              staffOrigin: httpStaff,
              pathname,
              sharedStaffLoginFlag: flag,
            }),
          ).toBeNull()
        }
      }
    })

    it('rejects an http: client origin on an https page as well', () => {
      expect(
        redirect({
          currentOrigin: staffOrigin,
          clientOrigin: 'http://cornerstone-accounting.tax',
          pathname: '/portal',
        }),
      ).toBeNull()
    })

    it('still allows http split origins on an http page (local dev)', () => {
      expect(
        redirect({
          currentOrigin: 'http://localhost:5173',
          staffOrigin: 'http://localhost:5174',
          clientOrigin: 'http://localhost:5173',
          pathname: '/admin',
        }),
      ).toBe('http://localhost:5174/staff/sign-in')
    })

    it('treats the link helpers and allowed origins as split-off for a scheme mismatch', () => {
      const mismatched = {
        currentOrigin: 'https://tax.shimizu-technology.com',
        sharedStaffLoginFlag: 'true',
        staffOrigin: httpStaff,
        clientOrigin,
      }
      expect(resolveClientHomeUrl('/', mismatched)).toBe('/')
      expect(resolveStaffSignInTargetUrl('/admin/time', { ...mismatched, currentOrigin: clientOrigin })).toBe(
        buildStaffSignInUrl('/admin/time'),
      )
      expect(resolveAllowedRedirectOrigins(mismatched)).toBeUndefined()
    })
  })

  describe('same-origin and unset configuration (unchanged behavior)', () => {
    it.each([
      ['unset', undefined, undefined],
      ['invalid staff origin', 'not-a-url', clientOrigin],
      ['staff origin with a path', `${staffOrigin}/staff`, clientOrigin],
      ['staff origin equal to client origin', clientOrigin, clientOrigin],
      ['staff origin equal to client origin (trailing slash)', `${clientOrigin}/`, clientOrigin],
      ['staff origin only (client unset)', staffOrigin, undefined],
      ['client origin only (staff unset)', undefined, clientOrigin],
      ['staff origin set, client invalid', staffOrigin, 'not-a-url'],
    ])('returns null for %s', (_label, staff, client) => {
      for (const flag of ['true', 'false', undefined]) {
        for (const pathname of ['/', '/portal', '/staff/sign-in', '/admin/time']) {
          for (const currentOrigin of [clientOrigin, staffOrigin, 'http://localhost:5173']) {
            expect(
              resolveCrossOriginRedirect({
                currentOrigin,
                pathname,
                search: '?a=1',
                hash: '#b',
                sharedStaffLoginFlag: flag,
                staffOrigin: staff,
                clientOrigin: client,
              }),
            ).toBeNull()
          }
        }
      }
    })
  })

  describe('cross-origin-safe link helpers', () => {
    const config = (overrides: Partial<Parameters<typeof resolveClientHomeUrl>[1] & object> = {}) => ({
      currentOrigin: clientOrigin,
      sharedStaffLoginFlag: 'true' as string | undefined,
      staffOrigin: staffOrigin as string | undefined,
      clientOrigin: clientOrigin as string | undefined,
      ...overrides,
    })

    it('points home/portal links at the client origin when running on the staff origin', () => {
      const onStaff = config({ currentOrigin: staffOrigin })
      expect(resolveClientHomeUrl('/', onStaff)).toBe(`${clientOrigin}/`)
      expect(resolveClientPortalUrl(onStaff)).toBe(`${clientOrigin}/portal`)
    })

    it('keeps home/portal links relative on the client origin and when unset', () => {
      expect(resolveClientHomeUrl('/', config())).toBe('/')
      expect(resolveClientPortalUrl(config())).toBe('/portal')
      expect(resolveClientPortalUrl(config({ staffOrigin: undefined, currentOrigin: staffOrigin }))).toBe('/portal')
    })

    it('points the staff sign-in link at the staff origin only when flag-on and on another host', () => {
      expect(resolveStaffSignInTargetUrl('/admin/time', config())).toBe(
        `${staffOrigin}/staff/sign-in?return_to=${encodeURIComponent('/admin/time')}`,
      )
      expect(resolveStaffSignInTargetUrl(null, config())).toBe(`${staffOrigin}/staff/sign-in`)
    })

    it('keeps every helper relative when only one of the two origins is configured', () => {
      const staffOnly = config({ clientOrigin: undefined })
      const clientOnly = config({ staffOrigin: undefined })
      expect(resolveStaffSignInTargetUrl('/admin/time', staffOnly)).toBe(buildStaffSignInUrl('/admin/time'))
      expect(resolveStaffSignInTargetUrl('/admin/time', clientOnly)).toBe(buildStaffSignInUrl('/admin/time'))
      expect(resolveClientHomeUrl('/', { ...staffOnly, currentOrigin: staffOrigin })).toBe('/')
      expect(resolveClientHomeUrl('/', { ...clientOnly, currentOrigin: staffOrigin })).toBe('/')
    })

    it('keeps the staff sign-in link relative on the staff origin, flag-off, unset, or same-origin', () => {
      expect(resolveStaffSignInTargetUrl('/admin/time', config({ currentOrigin: staffOrigin }))).toBe(
        buildStaffSignInUrl('/admin/time'),
      )
      expect(resolveStaffSignInTargetUrl('/admin/time', config({ sharedStaffLoginFlag: 'false' }))).toBe(
        buildStaffSignInUrl('/admin/time'),
      )
      expect(resolveStaffSignInTargetUrl('/admin/time', config({ staffOrigin: undefined }))).toBe(
        buildStaffSignInUrl('/admin/time'),
      )
      expect(resolveStaffSignInTargetUrl('/admin/time', config({ staffOrigin: clientOrigin }))).toBe(
        buildStaffSignInUrl('/admin/time'),
      )
    })
  })
})

describe('resolveSplitOrigins / resolveAllowedRedirectOrigins', () => {
  const staffOrigin = 'https://tax.shimizu-technology.com'
  const clientOrigin = 'https://cornerstone-accounting.tax'
  const base = { currentOrigin: clientOrigin, staffOrigin, clientOrigin }

  it('returns both normalized origins only when both are valid and distinct', () => {
    expect(resolveSplitOrigins({ ...base, staffOrigin: `${staffOrigin}/` })).toEqual({ staffOrigin, clientOrigin })
    expect(resolveAllowedRedirectOrigins({ ...base, sharedStaffLoginFlag: 'true' })).toEqual([
      staffOrigin,
      clientOrigin,
    ])
  })

  it.each([
    ['staff unset', undefined, clientOrigin],
    ['client unset', staffOrigin, undefined],
    ['equal', clientOrigin, clientOrigin],
    ['invalid staff', 'nope', clientOrigin],
  ])('omits allowedRedirectOrigins when %s so flag-off ClerkProvider is unchanged', (_l, staff, client) => {
    const cfg = { currentOrigin: clientOrigin, sharedStaffLoginFlag: 'true', staffOrigin: staff, clientOrigin: client }
    expect(resolveSplitOrigins(cfg)).toBeNull()
    expect(resolveAllowedRedirectOrigins(cfg)).toBeUndefined()
  })
})
