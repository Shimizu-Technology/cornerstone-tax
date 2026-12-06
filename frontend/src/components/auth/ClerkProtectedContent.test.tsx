import { fireEvent, render, screen } from '@testing-library/react'
import { MemoryRouter, Route, Routes, useLocation } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const authMocks = vi.hoisted(() => ({
  isLoaded: true,
  isSignedIn: true,
  userRole: null as 'admin' | 'employee' | 'client' | null,
  isLoading: false,
  isStaff: false,
  authErrorCode: null as string | null,
  authErrorMessage: null as string | null,
  authEntrance: 'payroll_staff' as 'legacy' | 'payroll_staff',
  signOut: vi.fn(),
  refreshAuth: vi.fn(),
}))

vi.mock('@clerk/clerk-react', () => ({
  useAuth: () => ({ isLoaded: authMocks.isLoaded, isSignedIn: authMocks.isSignedIn }),
  useUser: () => ({ user: { primaryEmailAddress: { emailAddress: 'alex@example.com' } } }),
  useClerk: () => ({ signOut: authMocks.signOut }),
  RedirectToSignIn: () => <div>Legacy Clerk Redirect</div>,
}))

vi.mock('../../contexts/AuthContext', () => ({
  useAuthContext: () => ({
    userRole: authMocks.userRole,
    isLoading: authMocks.isLoading,
    isStaff: authMocks.isStaff,
    authErrorCode: authMocks.authErrorCode,
    authErrorMessage: authMocks.authErrorMessage,
    authEntrance: authMocks.authEntrance,
    refreshAuth: authMocks.refreshAuth,
  }),
}))

import ClerkProtectedContent from './ClerkProtectedContent'

describe('ClerkProtectedContent', () => {
  beforeEach(() => {
    authMocks.isLoaded = true
    authMocks.isSignedIn = true
    authMocks.userRole = null
    authMocks.isLoading = false
    authMocks.isStaff = false
    authMocks.authErrorCode = null
    authMocks.authErrorMessage = null
    authMocks.authEntrance = 'payroll_staff'
    authMocks.signOut.mockReset()
    authMocks.refreshAuth.mockReset()
  })

  it.each([
    ['mfa_enrollment_required', 'Two-factor authentication setup required'],
    ['mfa_required', 'Multi-factor verification required'],
    ['legacy_staff_auth_fenced', 'Staff sign-in has moved'],
    ['tax_grant_revoked', 'Tax staff access unavailable'],
    ['tax_role_mismatch', 'Tax role mismatch'],
    ['tax_staff_role_required', 'Tax staff access unavailable'],
  ])('surfaces actionable UI for denial code %s', (code, expectedHeading) => {
    authMocks.authErrorCode = code

    render(
      <MemoryRouter>
        <ClerkProtectedContent requiredRole="staff">
          <div>Protected Admin</div>
        </ClerkProtectedContent>
      </MemoryRouter>,
    )

    expect(screen.getByText(expectedHeading)).toBeInTheDocument()
    expect(screen.queryByText('Protected Admin')).not.toBeInTheDocument()
  })

  it('signs out legacy/client denials to / and payroll_staff denials to /staff/sign-in with 44px touch targets', () => {
    authMocks.authEntrance = 'legacy'
    authMocks.authErrorCode = 'account_terminated'

    const { unmount } = render(
      <MemoryRouter>
        <ClerkProtectedContent requiredRole="client">
          <div>Protected Portal</div>
        </ClerkProtectedContent>
      </MemoryRouter>,
    )

    const legacySignOutBtn = screen.getByRole('button', { name: 'Sign Out' })
    const returnHomeLink = screen.getByRole('link', { name: 'Return to Home' })
    expect(legacySignOutBtn.className).toContain('min-h-11')
    expect(legacySignOutBtn.className).toContain('inline-flex')
    expect(returnHomeLink.className).toContain('min-h-11')
    expect(returnHomeLink.className).toContain('inline-flex')

    fireEvent.click(legacySignOutBtn)
    expect(authMocks.signOut).toHaveBeenCalledWith({ redirectUrl: '/' })

    unmount()
    authMocks.signOut.mockReset()
    authMocks.authEntrance = 'payroll_staff'
    authMocks.authErrorCode = 'account_terminated'

    render(
      <MemoryRouter>
        <ClerkProtectedContent requiredRole="staff">
          <div>Protected Admin</div>
        </ClerkProtectedContent>
      </MemoryRouter>,
    )

    fireEvent.click(screen.getByRole('button', { name: 'Sign Out' }))
    expect(authMocks.signOut).toHaveBeenCalledWith({ redirectUrl: '/staff/sign-in' })
  })

  it('redirects unauthenticated payroll_staff sessions to /staff/sign-in', () => {
    authMocks.isSignedIn = false
    authMocks.authEntrance = 'payroll_staff'

    render(
      <MemoryRouter initialEntries={['/admin']}>
        <Routes>
          <Route
            path="/admin"
            element={
              <ClerkProtectedContent requiredRole="staff">
                <div>Protected Admin</div>
              </ClerkProtectedContent>
            }
          />
          <Route path="/staff/sign-in" element={<div>Staff Sign-In Page</div>} />
        </Routes>
      </MemoryRouter>,
    )

    expect(screen.getByText('Staff Sign-In Page')).toBeInTheDocument()
  })

  it('preserves deep-link pathname, search, and hash through /staff/sign-in', () => {
    authMocks.isSignedIn = false
    authMocks.authEntrance = 'payroll_staff'

    function StaffSignInLocationProbe() {
      const location = useLocation()
      return <div data-testid="signin-location">{`${location.pathname}${location.search}`}</div>
    }

    render(
      <MemoryRouter initialEntries={['/admin/returns/123?tab=documents#files']}>
        <Routes>
          <Route
            path="/admin/returns/:id"
            element={
              <ClerkProtectedContent requiredRole="staff">
                <div>Return 123</div>
              </ClerkProtectedContent>
            }
          />
          <Route path="/staff/sign-in" element={<StaffSignInLocationProbe />} />
        </Routes>
      </MemoryRouter>,
    )

    expect(screen.getByTestId('signin-location')).toHaveTextContent(
      '/staff/sign-in?return_to=%2Fadmin%2Freturns%2F123%3Ftab%3Ddocuments%23files',
    )
  })

  describe('split staff/client origins', () => {
    const staffOrigin = 'https://tax.shimizu-technology.com'
    const clientOrigin = 'https://cornerstone-accounting.tax'

    afterEach(() => {
      vi.unstubAllEnvs()
    })

    function renderDenied(code: string, requiredRole: 'staff' | 'client' = 'staff', initialEntry = '/admin/time') {
      authMocks.authErrorCode = code
      return render(
        <MemoryRouter initialEntries={[initialEntry]}>
          <ClerkProtectedContent requiredRole={requiredRole}>
            <div>Protected</div>
          </ClerkProtectedContent>
        </MemoryRouter>,
      )
    }

    it('hands the legacy_staff_auth_fenced screen off to the staff origin when running on the client origin', () => {
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ENABLED', 'true')
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ORIGIN', staffOrigin)
      vi.stubEnv('VITE_TAX_CLIENT_ORIGIN', window.location.origin)
      authMocks.authEntrance = 'legacy'

      renderDenied('legacy_staff_auth_fenced')

      const expected = `${staffOrigin}/staff/sign-in?return_to=${encodeURIComponent('/admin/time')}`
      expect(screen.getByRole('link', { name: 'Go to Staff Sign-In' })).toHaveAttribute('href', expected)

      // Cross-host hand-off goes through Clerk's post-sign-out callback, not redirectUrl.
      const assign = vi.fn()
      const originalLocation = window.location
      Object.defineProperty(window, 'location', {
        configurable: true,
        value: { ...originalLocation, origin: originalLocation.origin, assign },
      })
      try {
        fireEvent.click(screen.getByRole('button', { name: 'Sign Out' }))
        expect(authMocks.signOut).toHaveBeenCalledTimes(1)
        const [arg] = authMocks.signOut.mock.calls[0]
        expect(typeof arg).toBe('function')
        expect(assign).not.toHaveBeenCalled()
        arg()
        expect(assign).toHaveBeenCalledWith(expected)
      } finally {
        Object.defineProperty(window, 'location', { configurable: true, value: originalLocation })
      }
      expect(screen.getByRole('link', { name: 'Return to Home' })).toHaveAttribute('href', '/')
    })

    it('keeps staff sign-in relative and sends home to the client origin when running on the staff origin', () => {
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ENABLED', 'true')
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ORIGIN', window.location.origin)
      vi.stubEnv('VITE_TAX_CLIENT_ORIGIN', clientOrigin)
      authMocks.authEntrance = 'payroll_staff'

      renderDenied('account_terminated')

      fireEvent.click(screen.getByRole('button', { name: 'Sign Out' }))
      expect(authMocks.signOut).toHaveBeenCalledWith({
        redirectUrl: `/staff/sign-in?return_to=${encodeURIComponent('/admin/time')}`,
      })
      expect(screen.getByRole('link', { name: 'Return to Home' })).toHaveAttribute('href', `${clientOrigin}/`)
    })

    it('sends a client who wandered into /admin to the portal on the client origin', () => {
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ORIGIN', window.location.origin)
      vi.stubEnv('VITE_TAX_CLIENT_ORIGIN', clientOrigin)
      authMocks.userRole = 'client'

      render(
        <MemoryRouter initialEntries={['/admin']}>
          <ClerkProtectedContent requiredRole="staff">
            <div>Protected</div>
          </ClerkProtectedContent>
        </MemoryRouter>,
      )

      expect(screen.getByRole('link', { name: 'Go to My Portal' })).toHaveAttribute('href', `${clientOrigin}/portal`)
    })

    it('keeps every link relative when the split origins are unset (unchanged behavior)', () => {
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ENABLED', 'true')
      authMocks.authEntrance = 'legacy'

      renderDenied('legacy_staff_auth_fenced')

      expect(screen.getByRole('link', { name: 'Go to Staff Sign-In' })).toHaveAttribute(
        'href',
        `/staff/sign-in?return_to=${encodeURIComponent('/admin/time')}`,
      )
      expect(screen.getByRole('link', { name: 'Return to Home' })).toHaveAttribute('href', '/')
    })

    it('keeps every link relative with the flag off, even if the split origins are pre-staged', () => {
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ENABLED', 'false')
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ORIGIN', staffOrigin)
      vi.stubEnv('VITE_TAX_CLIENT_ORIGIN', window.location.origin)
      authMocks.authEntrance = 'legacy'

      renderDenied('legacy_staff_auth_fenced')

      expect(screen.getByRole('link', { name: 'Go to Staff Sign-In' })).toHaveAttribute(
        'href',
        `/staff/sign-in?return_to=${encodeURIComponent('/admin/time')}`,
      )
      expect(screen.getByRole('link', { name: 'Return to Home' })).toHaveAttribute('href', '/')
    })
  })
})

