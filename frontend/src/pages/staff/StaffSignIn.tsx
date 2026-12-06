import { SignIn } from '@clerk/clerk-react'
import { Navigate, useSearchParams } from 'react-router-dom'
import { useAuthContext } from '../../contexts/AuthContext'
import AuthDenialScreen from '../../components/auth/AuthDenialScreen'
import {
  isSharedStaffLoginFlagEnabled,
  resolveSafeStaffReturnUrl,
} from '../../lib/authConfiguration'

export default function StaffSignIn() {
  const [searchParams] = useSearchParams()
  const sharedStaffFlagEnabled = isSharedStaffLoginFlagEnabled(
    import.meta.env.VITE_STAFF_SHARED_LOGIN_ENABLED,
  )
  const returnTo = resolveSafeStaffReturnUrl(
    searchParams.get('return_to') ?? searchParams.get('redirect_url'),
  )
  const {
    isClerkEnabled,
    isSignedIn,
    isLoading,
    isStaff,
    authErrorCode,
    authErrorMessage,
    refreshAuth,
  } = useAuthContext()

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
            href="/"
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
          <a href="/portal" className="inline-flex items-center min-h-11 text-primary font-medium hover:underline">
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
