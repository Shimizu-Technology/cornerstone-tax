import { useEffect, useState } from 'react'
import { api } from '../../lib/api'

// Only link to an https address, or plain http to this machine while developing.
function safeDestination(value: string | null | undefined): string | null {
  if (!value) return null
  try {
    const parsed = new URL(value)
    const local = parsed.hostname === 'localhost' || parsed.hostname === '127.0.0.1'
    if (parsed.protocol === 'https:' || (import.meta.env.DEV && parsed.protocol === 'http:' && local)) {
      return parsed.href
    }
  } catch {
    // not a URL
  }
  return null
}

// Points staff at Payroll Agency Notices when a Notice Response is for an
// employer payroll notice. Shows nothing until the backend reports the
// destination as turned on and reachable, so practice notice records and the
// form behave as before when Payroll isn't set up or is down.
export default function PayrollNoticeCue({ className = '' }: { className?: string }) {
  const [destinationUrl, setDestinationUrl] = useState<string | null>(null)

  useEffect(() => {
    let cancelled = false
    api.getPayrollNoticeDestination().then(result => {
      if (cancelled) return
      setDestinationUrl(result.data?.enabled ? safeDestination(result.data.url) : null)
    }).catch(() => {
      if (!cancelled) setDestinationUrl(null)
    })
    return () => {
      cancelled = true
    }
  }, [])

  if (!destinationUrl) return null

  return (
    <div role="note" aria-label="Employer payroll notices" className={`rounded-xl border border-primary/30 bg-primary/5 px-4 py-3 text-sm text-gray-700 ${className}`.trim()}>
      <p className="font-medium text-gray-900">Employer payroll notice (941, 940/FTD, W-1, W-2/W-2GU, SSA, CAWR, Form 500, SWICA, Guam DOL)?</p>
      <p className="mt-1">
        This and other employer payroll notices belong in Payroll Agency Notices instead.{' '}
        <a
          href={destinationUrl}
          target="_blank"
          rel="noopener noreferrer"
          className="inline-flex min-h-[44px] items-center font-medium text-primary underline hover:text-primary-dark focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary focus-visible:ring-offset-2"
        >
          Open Agency Notices in Payroll
          <span className="sr-only"> (opens in new tab)</span>
        </a>
      </p>
      <p className="mt-1 text-gray-600">
        Income-tax and GRT notices stay here. If one letter covers both, file each part in its own app. Keep the notice or form type here and add the shared notice number to it (for example, CP2000 · #12345) or to the return notes, then enter the same number in Notice code (or Initial internal note) on the Payroll notice.
      </p>
    </div>
  )
}
