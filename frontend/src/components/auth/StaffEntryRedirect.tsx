import { Navigate, useLocation, useSearchParams } from 'react-router-dom'
import {
  buildStaffSignInUrl,
  isSharedStaffLoginFlagEnabled,
  resolveSafeStaffReturnUrl,
} from '../../lib/authConfiguration'

export default function StaffEntryRedirect() {
  const location = useLocation()
  const [searchParams] = useSearchParams()
  const sharedStaffEntranceEnabled = isSharedStaffLoginFlagEnabled(
    import.meta.env.VITE_STAFF_SHARED_LOGIN_ENABLED,
  )
  const rawReturnParam = searchParams.get('return_to') ?? searchParams.get('redirect_url')
  const rawReturnTo =
    rawReturnParam !== null && !rawReturnParam.includes('#') && location.hash
      ? `${rawReturnParam}${location.hash}`
      : rawReturnParam

  const target = sharedStaffEntranceEnabled
    ? buildStaffSignInUrl(rawReturnTo)
    : resolveSafeStaffReturnUrl(rawReturnTo)

  return <Navigate to={target} replace />
}
