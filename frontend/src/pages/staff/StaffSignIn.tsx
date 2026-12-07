import { useEffect } from 'react'
import { SignIn } from '@clerk/clerk-react'
import { Navigate, useLocation, useSearchParams } from 'react-router-dom'
import { useAuthContext } from '../../contexts/AuthContext'
import AuthDenialScreen from '../../components/auth/AuthDenialScreen'
import {
  appendNonClerkHash,
  clearSafeStaffReturnUrl,
  isSharedStaffLoginFlagEnabled,
  readSafeStaffReturnUrl,
  resolveClientHomeUrl,
  resolveClientPortalUrl,
  resolveSafeStaffReturnUrl,
  saveSafeStaffReturnUrl,
} from '../../lib/authConfiguration'

function resolveStaffSignInReturnTo({
  rawParam,
  hash,
  isSubpath,
}: {
  rawParam: string | null
  hash: string
  isSubpath: boolean
}): string {
  if (rawParam !== null) {
    return resolveSafeStaffReturnUrl(appendNonClerkHash(rawParam, hash))
  }

  if (isSubpath) {
    return readSafeStaffReturnUrl()
  }

  return '/admin'
}

export default function StaffSignIn() {
  const location = useLocation()
  const [searchParams] = useSearchParams()
  const sharedStaffFlagEnabled = isSharedStaffLoginFlagEnabled(
    import.meta.env.VITE_STAFF_SHARED_LOGIN_ENABLED,
  )
  const rawReturnParam = searchParams.get('return_to') ?? searchParams.get('redirect_url')
  const isSubpath = location.pathname.replace(/\/+$/, '').toLowerCase() !== '/staff/sign-in'
  const returnTo = resolveStaffSignInReturnTo({
    rawParam: rawReturnParam,
    hash: location.hash,
    isSubpath,
  })
  const {
    isClerkEnabled,
    isSignedIn,
    isLoading,
    isStaff,
    authErrorCode,
    authErrorMessage,
    refreshAuth,
  } = useAuthContext()

  useEffect(() => {
    if (!sharedStaffFlagEnabled || (isSignedIn && isStaff)) {
      clearSafeStaffReturnUrl()
      return
    }

    if (rawReturnParam !== null) {
      saveSafeStaffReturnUrl(returnTo)
      return
    }

    if (!isSubpath) {
      clearSafeStaffReturnUrl()
    }
  }, [sharedStaffFlagEnabled, isSignedIn, isStaff, rawReturnParam, returnTo, isSubpath])

  // When the shared staff entrance is switched OFF (default), preserve existing /admin flow.
  if (!sharedStaffFlagEnabled) {
    return <Navigate to={returnTo} replace />
  }

  if (!isClerkEnabled) {
    return (
      <div className="flex min-h-screen items-center justify-center bg-slate-950 px-6 text-center text-white">
        <div className="max-w-md">
          <h1 className="text-2xl font-semibold">Staff sign-in is not configured</h1>
          <p className="mt-3 text-sm text-slate-300">
            The shared Cornerstone Payroll staff entrance requires the Payroll Clerk publishable key to be configured for this deployment.
          </p>
          <a
            href={resolveClientHomeUrl('/')}
            className="mt-6 inline-flex items-center justify-center min-h-11 rounded-lg bg-white px-5 py-2.5 text-sm font-medium text-slate-950 hover:bg-slate-200 transition-colors"
          >
            Return to Home
          </a>
        </div>
      </div>
    )
  }

  if (isLoading) {
    return (
      <div className="min-h-screen flex items-center justify-center bg-gray-50">
        <div className="animate-spin w-8 h-8 border-4 border-primary border-t-transparent rounded-full" />
      </div>
    )
  }

  if (isSignedIn && isStaff) {
    return <Navigate to={returnTo} replace />
  }

  if (isSignedIn && !isStaff) {
    return (
      <AuthDenialScreen
        code={authErrorCode}
        message={authErrorMessage}
        returnTo={returnTo}
        onRetry={refreshAuth}
      />
    )
  }

  return (
    <div className="min-h-screen flex flex-col items-center justify-center bg-gray-50 px-4 py-12">
      <div className="w-full max-w-md text-center mb-6">
        <p className="text-xs font-semibold uppercase tracking-wider text-primary mb-2">
          Cornerstone Tax Staff Entrance
        </p>
        <h1 className="text-2xl font-bold text-gray-900">Sign in with your Cornerstone Payroll account</h1>
        <p className="mt-2 text-sm text-gray-600">
          Authorized staff only. Clients should continue using the{' '}
          <a href={resolveClientPortalUrl()} className="inline-flex items-center min-h-11 text-primary font-medium hover:underline">
            Client Portal
          </a>
          .
        </p>
      </div>
      <SignIn
        routing="path"
        path="/staff/sign-in"
        fallbackRedirectUrl={returnTo}
        forceRedirectUrl={returnTo}
      />
    </div>
  )
}
