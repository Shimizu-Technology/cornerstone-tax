import { act, render, screen, waitFor } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'

const clerk = vi.hoisted(() => ({ user: { id: 'user_a' } as { id: string } | null, signedIn: true }))
const getCurrentUserMock = vi.hoisted(() => vi.fn())
const denialHandlerHolder = vi.hoisted(() => ({
  handler: null as ((event: { status: number; code: string; error?: string }) => void) | null,
}))
const setAuthDenialHandlerMock = vi.hoisted(() =>
  vi.fn((handler: ((event: { status: number; code: string; error?: string }) => void) | null) => {
    denialHandlerHolder.handler = handler
  }),
)

vi.mock('@clerk/clerk-react', () => ({
  useAuth: () => ({ getToken: async () => 'token', isLoaded: true, isSignedIn: clerk.signedIn }),
  useUser: () => ({ user: clerk.user }),
}))
vi.mock('../lib/api', () => ({
  setAuthTokenGetter: vi.fn(),
  setAuthDenialHandler: setAuthDenialHandlerMock,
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
    setAuthDenialHandlerMock.mockClear()
    denialHandlerHolder.handler = null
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

  it('cleans up obsolete cst_role_* localStorage keys on mount while keeping unrelated keys', async () => {
    window.localStorage.setItem('cst_role_user_a', JSON.stringify({ role: 'admin' }))
    window.localStorage.setItem('cst_role_user_b', JSON.stringify({ role: 'employee' }))
    window.localStorage.setItem('cornerstone-admin-sidebar-collapsed', 'true')

    render(
      <AuthProvider isClerkEnabled>
        <AuthStateProbe />
      </AuthProvider>,
    )

    await waitFor(() => expect(screen.getByTestId('loading').textContent).toBe('false'))
    expect(window.localStorage.getItem('cst_role_user_a')).toBeNull()
    expect(window.localStorage.getItem('cst_role_user_b')).toBeNull()
    expect(window.localStorage.getItem('cornerstone-admin-sidebar-collapsed')).toBe('true')
  })

  it('refreshes auth once and clears stale role on mid-session shared-auth denial without looping', async () => {
    getCurrentUserMock
      .mockResolvedValueOnce({ data: { user: { role: 'admin' } } })
      .mockResolvedValueOnce({
        status: 403,
        code: 'tax_grant_revoked',
        error: 'Your Cornerstone Tax staff access grant has been revoked.',
      })

    render(
      <AuthProvider isClerkEnabled authEntrance="payroll_staff">
        <AuthStateProbe />
      </AuthProvider>,
    )

    await waitFor(() => expect(screen.getByTestId('role').textContent).toBe('admin'))
    expect(denialHandlerHolder.handler).toBeTypeOf('function')

    act(() => {
      denialHandlerHolder.handler?.({ status: 403, code: 'tax_grant_revoked' })
      denialHandlerHolder.handler?.({ status: 403, code: 'tax_grant_revoked' })
    })

    await waitFor(() => expect(screen.getByTestId('code').textContent).toBe('tax_grant_revoked'))
    expect(screen.getByTestId('role').textContent).toBe('null')
    expect(getCurrentUserMock).toHaveBeenCalledTimes(2)

    // Subsequent denial events while already denied do not trigger an infinite refresh loop
    act(() => {
      denialHandlerHolder.handler?.({ status: 403, code: 'tax_grant_revoked' })
    })
    expect(getCurrentUserMock).toHaveBeenCalledTimes(2)
  })
})
