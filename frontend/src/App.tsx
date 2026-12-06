import { lazy, Suspense } from "react"
import { BrowserRouter, Routes, Route, Navigate } from "react-router-dom"
import { isSharedStaffLoginFlagEnabled } from "./lib/authConfiguration"

// Analytics
import { PostHogPageView } from "./providers/PostHogProvider"

// Layouts
import PublicLayout from "./components/layouts/PublicLayout"
import AdminLayout from "./components/layouts/AdminLayout"
import PortalLayout from "./components/layouts/PortalLayout"

// Auth
import ProtectedRoute from "./components/auth/ProtectedRoute"

// Public Pages (not lazy — needed on first paint)
import Home from "./pages/public/Home"
import About from "./pages/public/About"
import Services from "./pages/public/Services"
import Contact from "./pages/public/Contact"
import Form2848 from "./pages/public/Form2848"

// Intake (not lazy — public-facing)
import IntakeForm from "./pages/intake/IntakeForm"

// Portal Pages - loaded eagerly so tab navigation does not flash the large route fallback.
import PortalDashboard from "./pages/portal/PortalDashboard"
import PortalReturns from "./pages/portal/PortalReturns"
import PortalReturnDetail from "./pages/portal/PortalReturnDetail"
import PortalDocuments from "./pages/portal/PortalDocuments"
import PortalSettings from "./pages/portal/PortalSettings"

// Admin Pages — lazy loaded (CST-12: code splitting)
const Dashboard = lazy(() => import("./pages/admin/Dashboard"))
const ClientList = lazy(() => import("./pages/admin/ClientList"))
const ClientDetail = lazy(() => import("./pages/admin/ClientDetail"))
const TaxReturns = lazy(() => import("./pages/admin/TaxReturns"))
const TaxReturnDetail = lazy(() => import("./pages/admin/TaxReturnDetail"))
const Activity = lazy(() => import("./pages/admin/Activity"))
const Users = lazy(() => import("./pages/admin/Users"))
const Settings = lazy(() => import("./pages/admin/Settings"))
const TimeTracking = lazy(() => import("./pages/admin/TimeTracking"))
const Schedule = lazy(() => import("./pages/admin/Schedule"))
const Operations = lazy(() => import("./pages/admin/Operations"))
const DailyTaskBoard = lazy(() => import("./pages/admin/DailyTaskBoard"))
const StaffSignIn = lazy(() => import("./pages/staff/StaffSignIn"))

const sharedStaffEntranceEnabled = isSharedStaffLoginFlagEnabled(
  import.meta.env.VITE_STAFF_SHARED_LOGIN_ENABLED,
)

// Loading fallback for lazy routes
function AdminLoadingFallback() {
  return (
    <div className="min-h-[60vh] flex items-center justify-center">
      <div className="text-center">
        <div className="animate-spin w-8 h-8 border-4 border-primary border-t-transparent rounded-full mx-auto mb-4" />
        <p className="text-gray-500 text-sm">Loading...</p>
      </div>
    </div>
  )
}

function App() {
  return (
    <BrowserRouter>
      <PostHogPageView />
      <Routes>
        {/* Public Marketing Pages */}
        <Route element={<PublicLayout />}>
          <Route path="/" element={<Home />} />
          <Route path="/about" element={<About />} />
          <Route path="/services" element={<Services />} />
          <Route path="/form-2848" element={<Form2848 />} />
          <Route path="/contact" element={<Contact />} />
        </Route>

        {/* Client Intake Form - CST-19: Support /intake/personal and /intake/business */}
        <Route path="/intake" element={<IntakeForm />} />
        <Route path="/intake/personal" element={<IntakeForm />} />
        <Route path="/intake/business" element={<IntakeForm />} />

        {/* Dedicated Staff Entrance (Payroll Clerk when VITE_STAFF_SHARED_LOGIN_ENABLED=true) */}
        <Route
          path="/staff"
          element={<Navigate to={sharedStaffEntranceEnabled ? "/staff/sign-in" : "/admin"} replace />}
        />
        <Route
          path="/staff/sign-in/*"
          element={
            <Suspense fallback={<AdminLoadingFallback />}>
              <StaffSignIn />
            </Suspense>
          }
        />

        {/* Admin Dashboard - Protected (staff = admin or employee) */}
        <Route
          path="/admin"
          element={
            <ProtectedRoute requiredRole="staff">
              <AdminLayout />
            </ProtectedRoute>
          }
        >
          <Route index element={<Suspense fallback={<AdminLoadingFallback />}><Dashboard /></Suspense>} />
          <Route path="clients" element={<Suspense fallback={<AdminLoadingFallback />}><ClientList /></Suspense>} />
          <Route path="clients/:id" element={<Suspense fallback={<AdminLoadingFallback />}><ClientDetail /></Suspense>} />
          <Route path="returns" element={<Suspense fallback={<AdminLoadingFallback />}><TaxReturns /></Suspense>} />
          <Route path="returns/:id" element={<Suspense fallback={<AdminLoadingFallback />}><TaxReturnDetail /></Suspense>} />
          <Route path="activity" element={<Suspense fallback={<AdminLoadingFallback />}><Activity /></Suspense>} />
          {/* CST-27: Admin-only routes require admin role */}
          <Route path="users" element={
            <ProtectedRoute requiredRole="admin">
              <Suspense fallback={<AdminLoadingFallback />}><Users /></Suspense>
            </ProtectedRoute>
          } />
          <Route path="settings" element={
            <ProtectedRoute requiredRole="admin">
              <Suspense fallback={<AdminLoadingFallback />}><Settings /></Suspense>
            </ProtectedRoute>
          } />
          <Route path="time" element={<Suspense fallback={<AdminLoadingFallback />}><TimeTracking /></Suspense>} />
          <Route path="operations" element={<Suspense fallback={<AdminLoadingFallback />}><Operations /></Suspense>} />
          <Route path="tasks" element={<Suspense fallback={<AdminLoadingFallback />}><DailyTaskBoard /></Suspense>} />
          <Route path="schedule" element={<Suspense fallback={<AdminLoadingFallback />}><Schedule /></Suspense>} />
        </Route>

        {/* Client Portal - Protected (client role only) */}
        <Route
          path="/portal"
          element={
            <ProtectedRoute requiredRole="client">
              <PortalLayout />
            </ProtectedRoute>
          }
        >
          <Route index element={<PortalDashboard />} />
          <Route path="returns" element={<PortalReturns />} />
          <Route path="returns/:id" element={<PortalReturnDetail />} />
          <Route path="documents" element={<PortalDocuments />} />
          <Route path="settings" element={<PortalSettings />} />
        </Route>
      </Routes>
    </BrowserRouter>
  )
}

export default App
