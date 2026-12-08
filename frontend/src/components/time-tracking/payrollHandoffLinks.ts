import type { TimekeepingHandoffRoutes } from '../../lib/api'

export type RouteKey = keyof TimekeepingHandoffRoutes

export const WORKER_ROUTE_LINKS: Array<{ key: RouteKey; label: string }> = [
  { key: 'clock', label: 'Payroll Clock' },
  { key: 'log_my_day', label: 'Log my day' },
  { key: 'work_summary', label: 'My work summary' },
  { key: 'my_schedule', label: 'My schedule' },
]

export const REVIEW_ROUTE_LINKS: Array<{ key: RouteKey; label: string }> = [
  { key: 'time_review', label: 'Time review & approvals' },
  { key: 'work_details', label: 'Work details & unassigned time' },
  { key: 'hours_report', label: 'Staff hours report & exports' },
  { key: 'team_schedule', label: 'Team schedule' },
  { key: 'live_team', label: "Who's working" },
]
