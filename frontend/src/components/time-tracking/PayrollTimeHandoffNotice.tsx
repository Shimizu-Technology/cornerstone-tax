import type { ReactNode } from 'react'
import type { TimekeepingHandoffRoutes, TimekeepingHandoffStatus } from '../../lib/api'
import { formatWorkDate } from '../../lib/dateUtils'
import { getSafeExternalUrl } from '../../lib/safeExternalUrl'

import { REVIEW_ROUTE_LINKS, WORKER_ROUTE_LINKS, type RouteKey } from './payrollHandoffLinks'

const linkClass =
  'inline-flex min-h-[44px] items-center font-medium text-primary underline hover:text-primary-dark focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary focus-visible:ring-offset-2'

// Payroll links come from the backend, built from its validated Payroll
// address. They are checked again here before they become a link.
export function PayrollLinks({
  routes,
  links,
  label,
}: {
  routes: TimekeepingHandoffRoutes | null | undefined
  links: Array<{ key: RouteKey; label: string }>
  label: string
}) {
  const safe = links
    .map(link => ({ ...link, href: getSafeExternalUrl(routes?.[link.key]) }))
    .filter((link): link is { key: RouteKey; label: string; href: string } => Boolean(link.href))
  if (safe.length === 0) return null

  return (
    <ul aria-label={label} className="mt-2 flex flex-wrap gap-x-5 gap-y-1">
      {safe.map(link => (
        <li key={link.key}>
          <a href={link.href} target="_blank" rel="noopener noreferrer" className={linkClass}>
            {link.label}
            <span className="sr-only"> (opens in new tab)</span>
          </a>
        </li>
      ))}
    </ul>
  )
}

function Card({ label, className, children }: { label: string; className?: string; children: ReactNode }) {
  return (
    <div role="note" aria-label={label} className={`rounded-xl border border-primary/30 bg-primary/5 px-4 py-3 text-sm text-gray-700 ${className ?? ''}`.trim()}>
      {children}
    </div>
  )
}

// For a worker who moved: live time now belongs in Payroll. Old Tax time stays
// readable on this screen. Before the moved date arrives (a scheduled move) it
// is only a heads-up: Tax clock-in and Log my day keep working until then.
export function MovedWorkerNotice({
  status,
  className,
  historyHint = 'Your earlier Tax time, with its linked clients, tasks and returns, stays here to read.',
}: {
  status: TimekeepingHandoffStatus | null
  className?: string
  historyHint?: string
}) {
  if (!status?.enabled || !status.moved_on) return null

  if (!status.current_user_moved) {
    return (
      <Card label="Time moving to Payroll" className={className}>
        <p className="font-medium text-gray-900">Your time moves to Cornerstone Payroll on {formatWorkDate(status.moved_on)}.</p>
        <p className="mt-1">Keep clocking in and logging your day in Tax until then. From that date on, use Payroll.</p>
        <PayrollLinks routes={status.routes} links={WORKER_ROUTE_LINKS} label="Payroll replacements for your time" />
      </Card>
    )
  }

  return (
    <Card label="Time moved to Payroll" className={className}>
      <p className="font-medium text-gray-900">Your time moved to Cornerstone Payroll on {formatWorkDate(status.moved_on)}.</p>
      <p className="mt-1">Clock in, log your day and see your schedule in Payroll from that date. {historyHint}</p>
      <PayrollLinks routes={status.routes} links={WORKER_ROUTE_LINKS} label="Payroll replacements for your time" />
      {!status.payroll_configured && (
        <p className="mt-1 text-gray-600">Ask an admin for the Payroll link if it does not show here.</p>
      )}
    </Card>
  )
}

// For admins: who moved and when, with the Payroll screens that replace the
// review, schedule and live-team views for them. rangeStart/rangeEnd add a note
// when the selected report range includes time that now lives in Payroll.
export function MovedWorkersAdminNotice({
  status,
  className,
  rangeEnd,
}: {
  status: TimekeepingHandoffStatus | null
  className?: string
  rangeEnd?: string
}) {
  if (!status?.enabled || status.moved_workers.length === 0) return null
  const inRange = rangeEnd ? status.moved_workers.filter(worker => worker.moved_on <= rangeEnd) : status.moved_workers
  const inEffect = (worker: { in_effect?: boolean }) => worker.in_effect !== false
  const headline = status.all_active_staff_moved
    ? 'All active staff have moved their time to Payroll.'
    : status.moved_workers.some(inEffect)
      ? 'Some staff have moved their time to Payroll.'
      : 'Some staff are scheduled to move their time to Payroll.'

  return (
    <Card label="Workers moved to Payroll" className={className}>
      <p className="font-medium text-gray-900">{headline}</p>
      <ul className="mt-1 list-disc pl-5">
        {status.moved_workers.map(worker => (
          <li key={worker.user_id}>
            {worker.name}: {inEffect(worker) ? 'Moved' : 'Moves'} to Payroll on {formatWorkDate(worker.moved_on)}
          </li>
        ))}
      </ul>
      {rangeEnd && inRange.length > 0 && (
        <p className="mt-1 text-gray-600">
          This range includes {inRange.map(worker => worker.name).join(', ')}. Their time from the moved date on is in Payroll; their earlier Tax time is unchanged here. Other staff are unaffected.
        </p>
      )}
      <PayrollLinks routes={status.routes} links={REVIEW_ROUTE_LINKS} label="Payroll replacements for review" />
      {status.payroll_configured === false && (
        <p className="mt-1 text-gray-600">The Payroll link is not set up yet. Set PAYROLL_APP_URL so these links show here.</p>
      )}
    </Card>
  )
}

// Both notices for a screen: the worker's own when they moved, and the admin
// view when any worker moved. Renders nothing with the rollout off.
export default function PayrollTimeHandoffNotice({
  status,
  className,
  showAdmin = true,
}: {
  status: TimekeepingHandoffStatus | null
  className?: string
  showAdmin?: boolean
}) {
  if (!status?.enabled) return null
  return (
    <>
      <MovedWorkerNotice status={status} className={className} />
      {showAdmin && <MovedWorkersAdminNotice status={status} className={className} />}
    </>
  )
}
