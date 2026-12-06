import { useEffect, useState } from 'react'
import { api } from '../../lib/api'

// Points staff at Payroll Agency Notices when a Notice Response is for an
// employer payroll notice. Shows nothing until the backend reports the
// destination as turned on and reachable, so practice notice records and the
// form behave as before when Payroll isn't set up or is down.
export default function PayrollNoticeCue() {
  const [destinationUrl, setDestinationUrl] = useState<string | null>(null)

  useEffect(() => {
    let cancelled = false
    api.getPayrollNoticeDestination().then(result => {
      if (cancelled) return
      const url = result.data?.enabled ? result.data.url : null
      setDestinationUrl(url ?? null)
    }).catch(() => {
      if (!cancelled) setDestinationUrl(null)
    })
    return () => {
      cancelled = true
    }
  }, [])

  if (!destinationUrl) return null

  return (
    <div role="note" aria-label="Employer payroll notices" className="rounded-xl border border-primary/30 bg-primary/5 px-4 py-3 text-sm text-gray-700">
      <p className="font-medium text-gray-900">Employer payroll notice (941, W-1, SSA, W-2)?</p>
      <p className="mt-1">
        File it in Payroll Agency Notices instead.{' '}
        <a
          href={destinationUrl}
          target="_blank"
          rel="noopener noreferrer"
          className="font-medium text-primary underline hover:text-primary-dark"
        >
          Open Agency Notices in Payroll
        </a>
      </p>
      <p className="mt-1 text-gray-600">
        Income-tax and GRT notices stay here. If one letter covers both, file each part in its own app and enter the same notice number in the Form field here and on the Payroll notice.
      </p>
    </div>
  )
}
