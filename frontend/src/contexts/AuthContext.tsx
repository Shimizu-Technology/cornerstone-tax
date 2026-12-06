/* eslint-disable react-refresh/only-export-components */
import { createContext, useContext, useEffect, useLayoutEffect, useState, useCallback, useRef } from 'react'
import type { ReactNode } from 'react'
import { useAuth, useUser } from '@clerk/clerk-react'
import { setAuthTokenGetter, setAuthDenialHandler, api } from '../lib/api'
import { purgeTimeDrafts } from '../components/time-tracking/logMyDayDrafts'
import type { AuthEntrance } from '../lib/authConfiguration'

function purgeObsoleteRoleCache(): void {
  if (typeof window === 'undefined') return
  try {
    const keysToRemove: string[] = []
    for (let i = 0; i < window.localStorage.length; i += 1) {
      const key = window.localStorage.key(i)
      if (key?.startsWith('cst_role_')) {
        keysToRemove.push(key)
      }
    }
    for (const key of keysToRemove) {
      window.localStorage.removeItem(key)
    }
  } catch {
    // Storage can be unavailable in private or locked-down browser contexts.
  }
}

type UserRole = 'admin' | 'employee' | 'client' | null

interface AuthContextType {
  isClerkEnabled: boolean
  isSignedIn: boolean
  isLoading: boolean
  userRole: UserRole
  isClient: boolean
  isStaff: boolean
  authErrorCode: string | null
  authErrorMessage: string | null
  authEntrance: AuthEntrance
  refreshAuth: () => void
}

const AuthContext = createContext<AuthContextType>({
  isClerkEnabled: false,
  isSignedIn: false,
  isLoading: true,
  userRole: null,
  isClient: false,
  isStaff: false,
  authErrorCode: null,
  authErrorMessage: null,
  authEntrance: 'legacy',
  refreshAuth: () => {},
})

export function useAuthContext() {
  return useContext(AuthContext)
}

interface AuthProviderProps {
  children: ReactNode
  isClerkEnabled: boolean
  authEntrance?: AuthEntrance
}

function ClerkAuthProvider({
  children,
  authEntrance,
}: {
  children: ReactNode
  authEntrance: AuthEntrance
}) {
  const { getToken, isLoaded, isSignedIn } = useAuth()
  const { user: clerkUser } = useUser()
  const [userRole, setUserRole] = useState<UserRole>(null)
  const [roleFetched, setRoleFetched] = useState(false)
  const [authErrorCode, setAuthErrorCode] = useState<string | null>(null)
  const [authErrorMessage, setAuthErrorMessage] = useState<string | null>(null)
  const fetchedRef = useRef(false)
  const denialRefreshInFlightRef = useRef(false)
  const authDeniedRef = useRef(false)
  const fetchRoleRef = useRef<((retryCount?: number) => Promise<void>) | undefined>(undefined)
  const retryTimerRef = useRef<ReturnType<typeof setTimeout> | undefined>(undefined)
  const lastClerkIdRef = useRef<string | null>(null)

  useEffect(() => {
    const currentClerkId = clerkUser?.id ?? null
    if (currentClerkId !== lastClerkIdRef.current) {
      // Signed out, or a different person signed in: unsaved time drafts
      // (descriptions, client ids) must not outlive the session.
      if (lastClerkIdRef.current) purgeTimeDrafts()
      lastClerkIdRef.current = currentClerkId
      fetchedRef.current = false
      denialRefreshInFlightRef.current = false
      authDeniedRef.current = false
      clearTimeout(retryTimerRef.current)
    }
  }, [clerkUser?.id])

  useEffect(() => {
    setAuthTokenGetter(async () => {
      try {
        const token = await getToken()
        return token
      } catch (error) {
        console.error('Error getting auth token:', error)
        return null
      }
    })
  }, [getToken])

  const clerkUserId = clerkUser?.id

  const fetchRole = useCallback(async (retryCount = 0) => {
    if (!isLoaded || !isSignedIn || !clerkUserId) {
      denialRefreshInFlightRef.current = false
      authDeniedRef.current = false
      setUserRole(null)
      setAuthErrorCode(null)
      setAuthErrorMessage(null)
      setRoleFetched(true)
      return
    }

    if (fetchedRef.current) return
    fetchedRef.current = true

    try {
      const response = await api.getCurrentUser()
      if (response.data?.user) {
        denialRefreshInFlightRef.current = false
        authDeniedRef.current = false
        setUserRole(response.data.user.role)
        setAuthErrorCode(null)
        setAuthErrorMessage(null)
        setRoleFetched(true)
      } else if (response.status === 401 || response.status === 403) {
        // Explicit authorization denial: fail closed immediately without retrying or cached-role fallback.
        denialRefreshInFlightRef.current = false
        authDeniedRef.current = true
        setUserRole(null)
        setAuthErrorCode(response.code ?? null)
        setAuthErrorMessage(response.error ?? 'Access denied')
        setRoleFetched(true)
      } else {
        const error = new Error(response.error || 'No user in response') as Error & { code?: string }
        error.code = response.code
        throw error
      }
    } catch (error) {
      fetchedRef.current = false
      if (retryCount < 2) {
        const delay = (retryCount + 1) * 1500
        retryTimerRef.current = setTimeout(() => fetchRoleRef.current?.(retryCount + 1), delay)
      } else {
        // Never fall back to cached roles on error: fail closed to userRole = null.
        denialRefreshInFlightRef.current = false
        authDeniedRef.current = true
        const err = error as Error & { code?: string }
        setUserRole(null)
        setAuthErrorCode(err?.code ?? 'auth_verification_failed')
        setAuthErrorMessage(err?.message || 'Unable to verify your session right now. Please try again.')
        setRoleFetched(true)
      }
    }
  }, [isLoaded, isSignedIn, clerkUserId])

  const refreshAuth = useCallback(() => {
    clearTimeout(retryTimerRef.current)
    fetchedRef.current = false
    authDeniedRef.current = false
    setUserRole(null)
    setRoleFetched(false)
    setAuthErrorCode(null)
    setAuthErrorMessage(null)
    void fetchRoleRef.current?.(0)
  }, [])

  useLayoutEffect(() => {
    fetchRoleRef.current = fetchRole
  }, [fetchRole])

  useEffect(() => {
    setAuthDenialHandler(() => {
      if (denialRefreshInFlightRef.current || authDeniedRef.current) return
      denialRefreshInFlightRef.current = true
      refreshAuth()
    })
    return () => setAuthDenialHandler(null)
  }, [refreshAuth])

  useEffect(() => {
    if (isLoaded && isSignedIn) {
      fetchRole()
    } else if (isLoaded && !isSignedIn) {
      clearTimeout(retryTimerRef.current)
      fetchedRef.current = false
      denialRefreshInFlightRef.current = false
      authDeniedRef.current = false
      setUserRole(null)
      setAuthErrorCode(null)
      setAuthErrorMessage(null)
      setRoleFetched(true)
    }
    return () => clearTimeout(retryTimerRef.current)
  }, [isLoaded, isSignedIn, fetchRole])

  return (
    <AuthContext.Provider value={{
      isClerkEnabled: true,
      isSignedIn: isSignedIn ?? false,
      isLoading: !isLoaded || (isSignedIn === true && !roleFetched),
      userRole,
      isClient: userRole === 'client',
      isStaff: userRole === 'admin' || userRole === 'employee',
      authErrorCode,
      authErrorMessage,
      authEntrance,
      refreshAuth,
    }}>
      {children}
    </AuthContext.Provider>
  )
}

function NoAuthProvider({
  children,
  authEntrance,
}: {
  children: ReactNode
  authEntrance: AuthEntrance
}) {
  useEffect(() => {
    setAuthTokenGetter(async () => null)
  }, [])

  return (
    <AuthContext.Provider value={{
      isClerkEnabled: false,
      isSignedIn: false,
      isLoading: false,
      userRole: null,
      isClient: false,
      isStaff: false,
      authErrorCode: null,
      authErrorMessage: null,
      authEntrance,
      refreshAuth: () => {},
    }}>
      {children}
    </AuthContext.Provider>
  )
}

export function AuthProvider({
  children,
  isClerkEnabled,
  authEntrance = 'legacy',
}: AuthProviderProps) {
  useEffect(() => {
    purgeObsoleteRoleCache()
  }, [])

  if (isClerkEnabled) {
    return <ClerkAuthProvider authEntrance={authEntrance}>{children}</ClerkAuthProvider>
  }

  return <NoAuthProvider authEntrance={authEntrance}>{children}</NoAuthProvider>
}
