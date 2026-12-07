import { useClerk, useUser } from '@clerk/clerk-react'
import { useAuthContext } from '../../contexts/AuthContext'
import {
  clearSafeStaffReturnUrl,
  isAbsoluteHttpUrl,
  resolveClientHomeUrl,
  resolveStaffSignInTargetUrl,
} from '../../lib/authConfiguration'

interface AuthDenialScreenProps {
  code: string | null
  message: string | null
  returnTo?: string | null
  onRetry?: () => void
}

interface DenialGuidance {
  title: string
  description: string
  showStaffSignInLink?: boolean
  showRetry?: boolean
}

function getDenialGuidance(code: string | null, message: string | null): DenialGuidance {
  switch (code) {
    case 'mfa_enrollment_required':
      return {
        title: 'Two-factor authentication setup required',
        description:
          'Cornerstone Tax staff access requires multi-factor authentication on your Cornerstone Payroll account. Enroll in two-factor authentication in Cornerstone Payroll, then sign in again.',
        showRetry: true,
      }
    case 'mfa_required':
      return {
        title: 'Multi-factor verification required',
        description:
          'Your current session has not been verified with multi-factor authentication. Sign out and sign back in with your second factor to access Cornerstone Tax.',
        showRetry: true,
      }
    case 'legacy_staff_auth_fenced':
      return {
        title: 'Staff sign-in has moved',
        description:
          'Your staff account now uses the shared Cornerstone Payroll staff entrance. Sign out of the legacy Tax session and sign in through the dedicated staff entrance.',
        showStaffSignInLink: true,
      }
    case 'tax_role_mismatch':
      return {
        title: 'Tax role mismatch',
        description:
          message ||
          'Your Cornerstone Payroll staff grant role does not match your Cornerstone Tax role. Contact an administrator to align both roles, then try again.',
        showRetry: true,
      }
    case 'tax_grant_revoked':
    case 'tax_grant_missing':
    case 'tax_staff_link_missing':
    case 'tax_staff_link_mismatch':
    case 'tax_staff_role_required':
      return {
        title: 'Tax staff access unavailable',
        description:
          message ||
          'Your Cornerstone Tax staff access has been revoked or is not linked to an active Tax staff account. Contact an administrator if you believe this is a mistake.',
      }
    case 'account_inactive':
    case 'account_terminated':
    case 'session_revoked':
    case 'session_predates_reactivation':
      return {
        title: 'Session or account inactive',
        description:
          message ||
          'Your account or session is no longer active. Sign out and contact an administrator if you need access restored.',
      }
    case 'payroll_account_unbound':
      return {
        title: 'Payroll account not linked',
        description:
          message ||
          'Your Cornerstone Payroll account is not linked to an active login. Sign in to Cornerstone Payroll first or contact an administrator for help.',
      }
    case 'staging_tester_required':
      return {
        title: 'Staging access restricted',
        description:
          message ||
          'Staging staff access is restricted to approved testers. Contact an administrator if you need staging access.',
      }
    case 'access_denied':
      return {
        title: 'Access Denied',
        description:
          message ||
          'Your Cornerstone Payroll staff authorization was denied. Contact an administrator if you believe this is a mistake.',
      }
    case 'shared_staff_login_disabled':
      return {
        title: 'Shared staff sign-in unavailable',
        description:
          message ||
          'Shared Cornerstone Payroll staff sign-in is currently disabled. Sign out and return through the legacy Cornerstone Tax entrance.',
      }
    case 'payroll_verification_unavailable':
    case 'verification_not_configured':
    case 'auth_verification_failed':
      return {
        title: 'Unable to verify access',
        description:
          message ||
          'We could not verify your authorization right now. Please try again in a moment.',
        showRetry: true,
      }
    default:
      return {
        title: 'Access Denied',
        description:
          message || 'You do not have permission to access this area. Contact an administrator for help.',
        showRetry: true,
      }
  }
}

export default function AuthDenialScreen({ code, message, returnTo, onRetry }: AuthDenialScreenProps) {
  const { signOut } = useClerk()
  const { user: clerkUser } = useUser()
  const { authEntrance } = useAuthContext()
  const guidance = getDenialGuidance(code, message)
  const email = clerkUser?.primaryEmailAddress?.emailAddress
  const staffSignInUrl = resolveStaffSignInTargetUrl(returnTo)
  const homeUrl = resolveClientHomeUrl('/')
  const signOutRedirectUrl =
    authEntrance === 'payroll_staff' || code === 'legacy_staff_auth_fenced'
      ? staffSignInUrl
      : homeUrl

  const handleSignOut = () => {
    clearSafeStaffReturnUrl()
    if (isAbsoluteHttpUrl(signOutRedirectUrl)) {
      // Cross-host hand-off (Tax Clerk session -> staff host): navigate ourselves once Clerk has
      // cleared the session rather than relying on Clerk's redirectUrl origin allow-list.
      void signOut(() => {
        window.location.assign(signOutRedirectUrl)
      })
      return
    }
    void signOut({ redirectUrl: signOutRedirectUrl })
  }

  return (
    <div className="min-h-screen flex items-center justify-center bg-gray-50 px-6">
      <div className="max-w-md w-full text-center p-8 bg-white rounded-xl border border-gray-200 shadow-sm">
        <div className="w-16 h-16 bg-red-100 rounded-full flex items-center justify-center mx-auto mb-4">
          <svg className="w-8 h-8 text-red-600" fill="none" stroke="currentColor" viewBox="0 0 24 24" aria-hidden="true">
            <path
              strokeLinecap="round"
              strokeLinejoin="round"
              strokeWidth={2}
              d="M12 9v2m0 4h.01m-6.938 4h13.856c1.54 0 2.502-1.667 1.732-3L13.732 4c-.77-1.333-2.694-1.333-3.464 0L3.34 16c-.77 1.333.192 3 1.732 3z"
            />
          </svg>
        </div>
        <h2 className="text-2xl font-bold text-gray-900 mb-2">{guidance.title}</h2>
        <p className="text-gray-600 mb-6 text-sm leading-relaxed">{guidance.description}</p>
        {email && <p className="text-xs text-gray-500 mb-6">Signed in as: {email}</p>}

        <div className="flex flex-col sm:flex-row items-center justify-center gap-3">
          {guidance.showStaffSignInLink && (
            <a
              href={staffSignInUrl}
              className="w-full sm:w-auto !min-h-12 inline-flex items-center justify-center px-5 py-2.5 bg-primary text-white rounded-lg hover:bg-primary-dark transition-colors text-sm font-medium"
            >
              Go to Staff Sign-In
            </a>
          )}
          {guidance.showRetry && onRetry && (
            <button
              type="button"
              onClick={onRetry}
              className="w-full sm:w-auto !min-h-12 inline-flex items-center justify-center px-5 py-2.5 bg-primary text-white rounded-lg hover:bg-primary-dark transition-colors text-sm font-medium"
            >
              Try Again
            </button>
          )}
          <button
            type="button"
            onClick={handleSignOut}
            className="w-full sm:w-auto min-h-11 inline-flex items-center justify-center px-5 py-2.5 border border-gray-300 text-gray-700 rounded-lg hover:bg-gray-50 transition-colors text-sm font-medium"
          >
            Sign Out
          </button>
        </div>

        <a
          href={homeUrl}
          className="mt-6 min-h-11 inline-flex items-center justify-center px-3 text-xs text-gray-500 hover:text-gray-700 underline"
        >
          Return to Home
        </a>
      </div>
    </div>
  )
}
