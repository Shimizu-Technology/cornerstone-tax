/* eslint-disable react-refresh/only-export-components */
import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import { ClerkProvider } from '@clerk/clerk-react'
import './index.css'
import App from './App.tsx'
import { AuthProvider } from './contexts/AuthContext'
import { resolveClerkRuntimeConfig } from './lib/authConfiguration'
import { PostHogProvider } from './providers/PostHogProvider'

const clerkRuntime = resolveClerkRuntimeConfig({
  pathname: window.location.pathname,
  taxPublishableKey: import.meta.env.VITE_CLERK_PUBLISHABLE_KEY,
  payrollPublishableKey: import.meta.env.VITE_PAYROLL_CLERK_PUBLISHABLE_KEY,
  sharedStaffLoginFlag: import.meta.env.VITE_STAFF_SHARED_LOGIN_ENABLED,
})

if (!clerkRuntime.isClerkEnabled && import.meta.env.PROD) {
  console.error(
    clerkRuntime.authEntrance === 'payroll_staff'
      ? 'VITE_PAYROLL_CLERK_PUBLISHABLE_KEY is not set. Shared staff routes are unavailable until Payroll Clerk is configured.'
      : 'VITE_CLERK_PUBLISHABLE_KEY is not set. Staff and client routes are unavailable until Clerk is configured.',
  )
}

if (!clerkRuntime.isClerkEnabled && import.meta.env.DEV) {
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

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <Root />
  </StrictMode>,
)
