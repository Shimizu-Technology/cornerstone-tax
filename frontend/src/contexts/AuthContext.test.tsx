import { render, screen, waitFor } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'

const clerk = vi.hoisted(() => ({ user: { id: 'user_a' } as { id: string } | null, signedIn: true }))
const getCurrentUserMock = vi.hoisted(() => vi.fn())

vi.mock('@clerk/clerk-react', () => ({
  useAuth: () => ({ getToken: async () => 'token', isLoaded: true, isSignedIn: clerk.signedIn }),
  useUser: () => ({ user: clerk.user }),
}))
vi.mock('../lib/api', () => ({
  setAuthTokenGetter: vi.fn(),
  api: { getCurrentUser: getCurrentUserMock },
}))

import { AuthProvider, useAuthContext } from './AuthContext'

function AuthStateProbe() {
  const { userRole, isLoading, authErrorCode, authErrorMessage } = useAuthContext()
  return (
    <div>
      <span data-testid="loading">{String(isLoading)}</span>
      <span data-testid="role">{userRole ?? 'null'}</span>
      <span data-testid="code">{authErrorCode ?? 'none'}</span>
      <span data-testid="message">{authErrorMessage ?? 'none'}</span>
    </div>
  )
}

describe('AuthProvider', () => {
  beforeEach(() => {
    window.sessionStorage.clear()
    window.localStorage.clear()
    clerk.user = { id: 'user_a' }
    clerk.signedIn = true
    getCurrentUserMock.mockReset()
    getCurrentUserMock.mockResolvedValue({ data: { user: { role: 'employee' } } })
  })

  it('purges unsaved time drafts when the user signs out', () => {
    const { rerender } = render(<AuthProvider isClerkEnabled><p>app</p></AuthProvider>)
    window.sessionStorage.setItem('cst.logMyDay.drafts.7', JSON.stringify({ '7:2026-11-16:day-log': { lines: [{ description: 'Private' }] } }))
    window.sessionStorage.setItem('cst.logMyDay.owner', '7')
    window.sessionStorage.setItem('unrelated', 'kept')

    clerk.user = null
    clerk.signedIn = false
    rerender(<AuthProvider isClerkEnabled><p>app</p></AuthProvider>)

    expect(window.sessionStorage.getItem('cst.logMyDay.drafts.7')).toBeNull()
    expect(window.sessionStorage.getItem('cst.logMyDay.owner')).toBeNull()
    expect(window.sessionStorage.getItem('unrelated')).toBe('kept')
  })

  it('purges them when a different person signs in', () => {
    const { rerender } = render(<AuthProvider isClerkEnabled><p>app</p></AuthProvider>)
    window.sessionStorage.setItem('cst.logMyDay.drafts.7', '{}')

    clerk.user = { id: 'user_b' }
    rerender(<AuthProvider isClerkEnabled><p>app</p></AuthProvider>)

    expect(window.sessionStorage.getItem('cst.logMyDay.drafts.7')).toBeNull()
  })

  it('fails closed on 403 denial without ever falling back to cached roles', async () => {
    window.localStorage.setItem('cst_role_user_a', JSON.stringify({ role: 'admin', ts: Date.now() }))
    getCurrentUserMock.mockResolvedValue({
      status: 403,
      code: 'tax_grant_revoked',
      error: 'Tax staff grant has been revoked',
    })

    render(
      <AuthProvider isClerkEnabled>
        <AuthStateProbe />
      </AuthProvider>,
    )

    await waitFor(() => expect(screen.getByTestId('loading').textContent).toBe('false'))
    expect(screen.getByTestId('role').textContent).toBe('null')
    expect(screen.getByTestId('code').textContent).toBe('tax_grant_revoked')
    expect(screen.getByTestId('message').textContent).toBe('Tax staff grant has been revoked')
    expect(getCurrentUserMock).toHaveBeenCalledTimes(1)
  })

  it('fails closed to userRole=null after retries fail and never reads localStorage role cache', async () => {
    vi.useFakeTimers()
    try {
      window.localStorage.setItem('cst_role_user_a', JSON.stringify({ role: 'admin', ts: Date.now() }))
      getCurrentUserMock.mockResolvedValue({
        status: 503,
        code: 'payroll_verification_unavailable',
        error: 'Unable to verify Payroll staff authorization',
      })

      render(
        <AuthProvider isClerkEnabled>
          <AuthStateProbe />
        </AuthProvider>,
      )

      await vi.advanceTimersByTimeAsync(1500)
      await vi.advanceTimersByTimeAsync(3000)
      await vi.runAllTimersAsync()

      expect(screen.getByTestId('loading').textContent).toBe('false')
      expect(screen.getByTestId('role').textContent).toBe('null')
      expect(screen.getByTestId('code').textContent).toBe('payroll_verification_unavailable')
    } finally {
      vi.useRealTimers()
    }
  })
})
