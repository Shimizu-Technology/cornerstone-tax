import { useEffect, useState } from 'react'
import { api } from '../../lib/api'
import type { TimekeepingHandoffStatus } from '../../lib/api'

// Moved-to-Payroll status for the practice time screens. Resolves to null while
// loading, when the rollout is off, and when the status can't be read, so the
// screens render exactly as before until the backend reports it as switched on.
export function useTimekeepingHandoff(): TimekeepingHandoffStatus | null {
  const [status, setStatus] = useState<TimekeepingHandoffStatus | null>(null)

  useEffect(() => {
    let cancelled = false
    Promise.resolve()
      .then(() => api.getTimekeepingHandoffStatus())
      .then(result => {
        if (cancelled) return
        const data = result?.data
        setStatus(data?.enabled ? data : null)
      })
      .catch(() => {
        if (!cancelled) setStatus(null)
      })
    return () => {
      cancelled = true
    }
  }, [])

  return status
}
