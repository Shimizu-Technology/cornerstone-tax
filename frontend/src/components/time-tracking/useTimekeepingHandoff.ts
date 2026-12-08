import { useCallback, useEffect, useState } from 'react'
import { api } from '../../lib/api'
import type { TimekeepingHandoffStatus } from '../../lib/api'

async function fetchStatus(): Promise<TimekeepingHandoffStatus | null> {
  const result = await Promise.resolve().then(() => api.getTimekeepingHandoffStatus())
  const data = result?.data
  return data?.enabled ? data : null
}

// Moved-to-Payroll status for the practice time screens, plus a reload for
// screens that change handoffs themselves. status is null while loading, when
// the rollout is off, and when the status can't be read, so the screens render
// exactly as before until the backend reports it as switched on. A failed
// reload keeps the last status instead of blanking the screen.
export function useTimekeepingHandoffState(): { status: TimekeepingHandoffStatus | null; reload: () => Promise<void> } {
  const [status, setStatus] = useState<TimekeepingHandoffStatus | null>(null)

  useEffect(() => {
    let cancelled = false
    fetchStatus()
      .then(next => {
        if (!cancelled) setStatus(next)
      })
      .catch(() => {
        if (!cancelled) setStatus(null)
      })
    return () => {
      cancelled = true
    }
  }, [])

  const reload = useCallback(async () => {
    try {
      setStatus(await fetchStatus())
    } catch {
      // Keep what is on screen.
    }
  }, [])

  return { status, reload }
}

export function useTimekeepingHandoff(): TimekeepingHandoffStatus | null {
  return useTimekeepingHandoffState().status
}
