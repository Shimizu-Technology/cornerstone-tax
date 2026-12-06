/* eslint-disable react-refresh/only-export-components */
import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import { ClerkProvider } from '@clerk/clerk-react'
import './index.css'
import App from './App.tsx'
import { AuthProvider } from './contexts/AuthContext'
import {
  readCrossOriginConfig,
  resolveAllowedRedirectOrigins,
  resolveClerkRuntimeConfig,
  resolveCrossOriginRedirect,
} from './lib/authConfiguration'
import { PostHogProvider } from './providers/PostHogProvider'

// Staff and client routes run on separate hosts with separate Clerk instances. Move to the
// right host BEFORE any Clerk provider mounts so a publishable key never loads on the wrong
// domain. Null (no redirect) unless VITE_STAFF_SHARED_LOGIN_ORIGIN differs from the client origin.
const crossOriginRedirectUrl = resolveCrossOriginRedirect({
  ...readCrossOriginConfig(),
  pathname: window.location.pathname,
  search: window.location.search,
  hash: window.location.hash,
})

// Lets Clerk hand off between the two hosts after sign-out. Undefined (prop omitted) unless
// split origins are active, so the flag-off ClerkProvider is unchanged.
const allowedRedirectOrigins = resolveAllowedRedirectOrigins()

const clerkRuntime = resolveClerkRuntimeConfig({
  pathname: window.location.pathname,
  taxPublishableKey: import.meta.env.VITE_CLERK_PUBLISHABLE_KEY,
  payrollPublishableKey: import.meta.env.VITE_PAYROLL_CLERK_PUBLISHABLE_KEY,
  sharedStaffLoginFlag: import.meta.env.VITE_STAFF_SHARED_LOGIN_ENABLED,
})

if (!crossOriginRedirectUrl && !clerkRuntime.isClerkEnabled && import.meta.env.PROD) {
  console.error(
    clerkRuntime.authEntrance === 'payroll_staff'
      ? 'VITE_PAYROLL_CLERK_PUBLISHABLE_KEY is not set. Shared staff routes are unavailable until Payroll Clerk is configured.'
      : 'VITE_CLERK_PUBLISHABLE_KEY is not set. Staff and client routes are unavailable until Clerk is configured.',
  )
}

if (!crossOriginRedirectUrl && !clerkRuntime.isClerkEnabled && import.meta.env.DEV) {
  console.warn(
    clerkRuntime.authEntrance === 'payroll_staff'
      ? 'Payroll Clerk not configured for shared staff entrance. Add VITE_PAYROLL_CLERK_PUBLISHABLE_KEY to .env.local'
      : 'Clerk not configured - development auth bypass is active. Add VITE_CLERK_PUBLISHABLE_KEY to .env.local',
  )
}

function Root() {
  if (clerkRuntime.isClerkEnabled && clerkRuntime.publishableKey) {
    return (
      <PostHogProvider>
        <ClerkProvider
          publishableKey={clerkRuntime.publishableKey}
          afterSignOutUrl={clerkRuntime.afterSignOutUrl}
          signInUrl={clerkRuntime.signInUrl}
          allowedRedirectOrigins={allowedRedirectOrigins}
        >
          <AuthProvider isClerkEnabled={true} authEntrance={clerkRuntime.authEntrance}>
            <App />
          </AuthProvider>
        </ClerkProvider>
      </PostHogProvider>
    )
  }

  return (
    <PostHogProvider>
      <AuthProvider isClerkEnabled={false} authEntrance={clerkRuntime.authEntrance}>
        <App />
      </AuthProvider>
    </PostHogProvider>
  )
}

function CrossOriginRedirecting({ href }: { href: string }) {
  return (
    <div className="min-h-screen flex items-center justify-center bg-gray-50 px-6 text-center">
      <p className="text-sm text-gray-600">
        Redirecting… <a href={href} className="underline">Continue</a>
      </p>
    </div>
  )
}

if (crossOriginRedirectUrl) {
  window.location.replace(crossOriginRedirectUrl)
}

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    {crossOriginRedirectUrl ? <CrossOriginRedirecting href={crossOriginRedirectUrl} /> : <Root />}
  </StrictMode>,
)
