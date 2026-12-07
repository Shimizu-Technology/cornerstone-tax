// API client for backend communication
// Updated: Phase 5 - Workflow Tracking

const API_BASE_URL = import.meta.env.VITE_API_URL || 'http://localhost:3000';

interface ApiResponse<T> {
  data?: T;
  error?: string;
  errors?: string[];
  status?: number;
  code?: string;
  export_references?: string[];
  /** On a 409 version_conflict: the entry as it is now on the server. */
  current_entry?: TimeEntry;
  /** On a 409 payroll_checklist_retired: Payroll Run Board pointer and retirement summary. */
  payroll_run_board_url?: string | null;
  payroll_run_board_label?: string;
  retirement?: PayrollChecklistRetirementSummary | null;
}

// Store for the auth token getter function
let getAuthToken: (() => Promise<string | null>) | null = null;

// Set the auth token getter (called from AuthProvider)
export function setAuthTokenGetter(getter: () => Promise<string | null>) {
  getAuthToken = getter;
}

export const SHARED_AUTH_DENIAL_CODES = new Set([
  'tax_grant_revoked',
  'tax_grant_missing',
  'tax_role_mismatch',
  'tax_staff_role_required',
  'account_inactive',
  'account_terminated',
  'session_predates_reactivation',
  'session_revoked',
  'mfa_required',
  'mfa_enrollment_required',
  'legacy_staff_auth_fenced',
  'tax_staff_link_mismatch',
  'tax_staff_link_missing',
  'shared_staff_login_disabled',
  'payroll_account_unbound',
  'staging_tester_required',
  'access_denied',
]);

export interface AuthDenialEvent {
  status: number;
  code: string;
  error?: string;
}

type AuthDenialHandler = (event: AuthDenialEvent) => void;
let authDenialHandler: AuthDenialHandler | null = null;

// Register a handler invoked when a protected API call returns a shared-auth denial (401/403).
export function setAuthDenialHandler(handler: AuthDenialHandler | null) {
  authDenialHandler = handler;
}

function notifyAuthDenialIfApplicable(
  endpoint: string,
  status: number,
  code: unknown,
  error?: string,
) {
  if (endpoint === '/api/v1/auth/me') return;
  if (status !== 401 && status !== 403) return;
  if (typeof code !== 'string' || !SHARED_AUTH_DENIAL_CODES.has(code)) return;
  authDenialHandler?.({ status, code, error });
}

async function fetchApi<T>(
  endpoint: string,
  options: RequestInit = {},
  requireAuth: boolean = true
): Promise<ApiResponse<T>> {
  try {
    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
      ...(options.headers as Record<string, string>),
    };

    // Add auth token if available and required
    if (requireAuth && getAuthToken) {
      const token = await getAuthToken();
      if (token) {
        headers['Authorization'] = `Bearer ${token}`;
      }
    }

    const response = await fetch(`${API_BASE_URL}${endpoint}`, {
      ...options,
      headers,
    });

    // Handle 204 No Content (empty response body)
    if (response.status === 204) {
      return { data: undefined as unknown as T };
    }

    // Safely parse JSON — guard against empty or non-JSON responses
    let data;
    const responseText = await response.text();
    try {
      data = responseText ? JSON.parse(responseText) : null;
    } catch {
      console.error('API Error: Failed to parse response as JSON', {
        status: response.status,
        body: responseText.substring(0, 200),
      });
      return {
        error: `Server returned an invalid response (${response.status})`,
        errors: ['The server may be temporarily unavailable. Please try again.'],
      };
    }

    if (data === null && !responseText) {
      return {
        error: `Server returned an empty response (${response.status})`,
        errors: ['The server may be temporarily unavailable. Please try again.'],
      };
    }

    if (!response.ok) {
      if (requireAuth) {
        notifyAuthDenialIfApplicable(endpoint, response.status, data?.code, data?.error);
      }
      // Handle 401 specifically
      if (response.status === 401) {
        return {
          error: data.error || 'Authentication required',
          errors: data.errors || ['Please sign in to continue'],
          status: response.status,
          code: data.code,
        };
      }
      // CST-28: Handle 403 Forbidden properly
      if (response.status === 403) {
        return {
          error: data.error || 'Access denied',
          errors: data.errors || ['You do not have permission to perform this action'],
          status: response.status,
          code: data.code,
        };
      }
      return {
        error: data.error || 'Something went wrong',
        errors: data.errors || [],
        status: response.status,
        code: data.code,
        export_references: data.export_references,
        ...(response.status === 409 && data.time_entry ? { current_entry: data.time_entry } : {}),
        ...(response.status === 409 && data.code === 'payroll_checklist_retired'
          ? {
              payroll_run_board_url: data.payroll_run_board_url ?? data.retirement?.payroll_run_board_url ?? null,
              payroll_run_board_label: data.payroll_run_board_label ?? data.retirement?.payroll_run_board_label,
              retirement: data.retirement ?? null,
            }
          : {}),
      };
    }

    return { data };
  } catch (error) {
    console.error('API Error:', error);
    return {
      error: error instanceof Error ? error.message : 'Network error',
      errors: [],
    };
  }
}

// Fetch without auth (for public endpoints)
async function fetchApiPublic<T>(
  endpoint: string,
  options: RequestInit = {}
): Promise<ApiResponse<T>> {
  return fetchApi(endpoint, options, false);
}

export interface ReportDownloadResponse {
  blob?: Blob;
  filename?: string;
  error?: string;
  code?: string;
  issues?: Record<string, number>;
  status?: number;
}

export type HoursReportDownloadType = 'pdf' | 'timesheet_pdf' | 'detailed_csv' | 'summary_csv';

async function fetchDownload(endpoint: string): Promise<ReportDownloadResponse> {
  try {
    const headers: Record<string, string> = {};
    if (getAuthToken) {
      const token = await getAuthToken();
      if (token) headers.Authorization = `Bearer ${token}`;
    }

    const response = await fetch(`${API_BASE_URL}${endpoint}`, { headers });
    if (!response.ok) {
      const data = await response.json().catch(() => ({}));
      notifyAuthDenialIfApplicable(endpoint, response.status, data?.code, data?.error);
      return {
        error: data.error || 'Unable to download report',
        code: data.code,
        issues: data.issues,
        status: response.status,
      };
    }

    const disposition = response.headers.get('Content-Disposition') || '';
    const encodedFilename = disposition.match(/filename\*=UTF-8''([^;]+)/i)?.[1];
    const plainFilename = disposition.match(/filename="?([^";]+)"?/i)?.[1];
    return {
      blob: await response.blob(),
      filename: encodedFilename ? decodeURIComponent(encodedFilename) : plainFilename || 'Cornerstone_Report',
      status: response.status,
    };
  } catch (error) {
    return { error: error instanceof Error ? error.message : 'Network error' };
  }
}

async function fetchApiMultipart<T>(
  endpoint: string,
  formData: FormData
): Promise<ApiResponse<T>> {
  try {
    const headers: Record<string, string> = {};
    if (getAuthToken) {
      const token = await getAuthToken();
      if (token) headers['Authorization'] = `Bearer ${token}`;
    }

    const response = await fetch(`${API_BASE_URL}${endpoint}`, {
      method: 'POST',
      headers,
      body: formData,
    });

    const responseText = await response.text();
    let data;
    try {
      data = responseText ? JSON.parse(responseText) : null;
    } catch {
      return { error: `Server returned an invalid response (${response.status})`, errors: [] };
    }
    if (!response.ok) {
      notifyAuthDenialIfApplicable(endpoint, response.status, data?.code, data?.error);
      return {
        error: data?.error || 'Something went wrong',
        errors: data?.errors || [],
        status: response.status,
        code: data?.code,
      };
    }
    return { data };
  } catch (error) {
    return { error: error instanceof Error ? error.message : 'Network error', errors: [] };
  }
}

// Types
export interface IntakeSubmitResponse {
  message: string;
  client: {
    id: number;
    full_name: string;
    email: string;
  };
  tax_return: {
    id: number;
    tax_year: number;
    status: string;
  };
  document_upload: {
    upload_token: string;
    expires_in: number;
  };
}

export interface WorkflowStage {
  id: number;
  name: string;
  slug: string;
  position: number;
  color: string | null;
  notify_client: boolean;
}

export interface ClientServiceType {
  id: number;
  name: string;
  color: string | null;
  description?: string;
}

export interface ClientContact {
  id: number;
  first_name: string;
  last_name: string;
  full_name: string;
  email: string | null;
  phone: string | null;
  role: string | null;
  is_primary: boolean;
}

export interface ClientSummary {
  id: number;
  first_name: string;
  last_name: string;
  full_name: string;
  email: string;
  phone: string;
  is_new_client: boolean;
  client_type: 'individual' | 'business';
  business_name: string | null;
  is_service_only: boolean;
  archived_at: string | null;
  needs_intake_review?: boolean;
  service_types: ClientServiceType[];
  contacts: ClientContact[];
  created_at: string;
  tax_return: {
    id: number;
    tax_year: number;
    status: string;
    status_slug: string;
    status_color: string;
    assigned_to: string | null;
  } | null;
}

// A public intake whose email matched a client already on file. The intake
// lives on its own client until staff merge it or keep the two apart.
export interface ClientIntakeReview {
  id: number;
  submitted_at: string;
  role: 'submitted' | 'existing';
  other_client: { id: number; full_name: string } | null;
}

export interface IntakeReviewClientRef {
  id: number;
  full_name: string;
  email: string | null;
  archived: boolean;
}

export interface IntakeReviewField {
  key: string;
  label: string;
  submitted: string | number | boolean | null;
  existing: string | number | boolean | null;
  differs: boolean;
}

export interface IntakeReviewDependent {
  name: string;
  date_of_birth: string | null;
  relationship: string | null;
}

export interface IntakeSubmissionSummary {
  id: number;
  status: 'received' | 'needs_review' | 'reviewed' | 'linked' | 'archived';
  submitted_at: string;
  reviewed_at: string | null;
  tax_year: number | null;
  client: IntakeReviewClientRef | null;
  matched_client: IntakeReviewClientRef | null;
}

export interface IntakeSubmissionDetail extends IntakeSubmissionSummary {
  fields: IntakeReviewField[];
  submitted_dependents: IntakeReviewDependent[];
  existing_dependents: IntakeReviewDependent[];
  tax_return: {
    id: number;
    tax_year: number;
    documents_count: number;
    income_sources_count: number;
  } | null;
}

export interface ClientsResponse {
  clients: ClientSummary[];
  meta: {
    current_page: number;
    per_page: number;
    total_count: number;
    total_pages: number;
  };
}

export interface ClientDetailResponse {
  client: {
    id: number;
    first_name: string;
    last_name: string;
    full_name: string;
    date_of_birth: string;
    email: string;
    phone: string;
    mailing_address: string;
    filing_status: string;
    is_new_client: boolean;
    has_prior_year_return: boolean;
    changes_from_prior_year: string;
    spouse_name: string;
    spouse_dob: string;
    denied_eic_actc: boolean;
    denied_eic_actc_year: number | null;
    has_crypto_transactions: boolean;
    wants_direct_deposit: boolean;
    client_type: 'individual' | 'business';
    business_name: string | null;
    is_service_only: boolean;
    archived_at: string | null;
    notification_preference: string;
    has_portal_access: boolean;
    portal_invite_pending: boolean;
    payroll_checklist_retirement?: PayrollChecklistRetirementSummary | null;
    payroll_checklist_retirement_enabled?: boolean;
    intake_reviews?: ClientIntakeReview[];
    service_types: ClientServiceType[];
    contacts: ClientContact[];
    created_at: string;
    updated_at: string;
    dependents: Array<{
      id: number;
      name: string;
      date_of_birth: string;
      relationship: string;
      months_lived_with_client: number;
      is_student: boolean;
      is_disabled: boolean;
    }>;
    tax_returns: Array<{
      id: number;
      tax_year: number;
      status: string;
      status_slug: string;
      status_color: string;
      assigned_to: { id: number; name: string } | null;
      created_at: string;
      income_sources: Array<{ id: number; source_type: string; payer_name: string }>;
      workflow_events: Array<{
        id: number;
        event_type: string;
        old_value: string | null;
        new_value: string | null;
        description: string;
        actor: string;
        created_at: string;
      }>;
    }>;
  };
}

export interface TaxReturnSummary {
  id: number;
  tax_year: number;
  return_type: string;
  form_type: string | null;
  jurisdiction: string;
  source: string;
  priority: string;
  payment_status: string;
  filing_status: string;
  portal_visible: boolean;
  documents_enabled: boolean;
  signature_status: string;
  base_fee_cents: number;
  discount_amount_cents: number;
  amount_paid_cents: number;
  fee_line_items: Array<{
    label: string;
    amount_cents: number;
    notes?: string;
  }>;
  fee_line_items_total_cents: number;
  final_fee_cents: number;
  balance_due_cents: number;
  tax_outcome_status: string;
  tax_outcome_amount_cents: number;
  tax_outcome_notes: string | null;
  due_on: string | null;
  client: {
    id: number;
    full_name: string;
    email: string;
    phone?: string | null;
    client_type?: string;
    business_name?: string | null;
    has_portal_access?: boolean;
    portal_invite_pending?: boolean;
  };
  status: string;
  status_slug: string;
  status_color: string;
  assigned_to: { id: number; name: string } | null;
  created_at: string;
  updated_at: string;
}

export interface IncomeSource {
  id: number;
  source_type: string;
  payer_name: string;
  notes: string | null;
  created_at: string;
  updated_at: string;
}

export interface TaxReturnsResponse {
  tax_returns: TaxReturnSummary[];
  meta: {
    current_page: number;
    per_page: number;
    total_count: number;
    total_pages: number;
  };
}

export interface TaxReturnDetail {
  id: number;
  tax_year: number;
  return_type: string;
  form_type: string | null;
  jurisdiction: string;
  source: string;
  priority: string;
  notes: string | null;
  received_at: string | null;
  due_on: string | null;
  payment_status: string;
  base_fee_cents: number;
  discount_amount_cents: number;
  discount_reason: string | null;
  amount_paid_cents: number;
  fee_line_items: Array<{
    label: string;
    amount_cents: number;
    notes?: string;
  }>;
  fee_line_items_total_cents: number;
  final_fee_cents: number;
  balance_due_cents: number;
  paid_at: string | null;
  payment_notes: string | null;
  filing_status: string;
  filed_at: string | null;
  drt_confirmation: string | null;
  irs_confirmation: string | null;
  tax_outcome_status: string;
  tax_outcome_amount_cents: number;
  tax_outcome_notes: string | null;
  portal_visible: boolean;
  documents_enabled: boolean;
  signature_status: string;
  signature_requested_at: string | null;
  signed_at: string | null;
  completed_at: string | null;
  created_at: string;
  updated_at: string;
  client: {
    id: number;
    full_name: string;
    email: string;
    phone: string;
    filing_status: string;
    has_portal_access?: boolean;
    portal_invite_pending?: boolean;
  };
  workflow_stage: {
    id: number;
    name: string;
    slug: string;
    color: string;
  } | null;
  assigned_to: {
    id: number;
    name: string;
    email: string;
  } | null;
  reviewed_by: {
    id: number;
    name: string;
  } | null;
  income_sources: Array<{
    id: number;
    source_type: string;
    payer_name: string;
  }>;
  documents: Document[];
  workflow_events: Array<{
    id: number;
    event_type: string;
    old_value: string | null;
    new_value: string | null;
    description: string;
    actor: string;
    created_at: string;
  }>;
}

export interface CurrentUser {
  id: number;
  email: string;
  first_name: string | null;
  last_name: string | null;
  full_name: string;
  role: 'admin' | 'employee' | 'client';
  is_admin: boolean;
  is_staff: boolean;
  is_client: boolean;
  employment_status: 'active' | 'terminated';
  client_id: number | null;
  created_at: string;
}

export interface UserSummary {
  id: number;
  email: string;
  first_name: string | null;
  last_name: string | null;
  display_name: string;
  full_name: string;
  role: string;
  employment_status: 'active' | 'terminated';
  termination_effective_on: string | null;
}

export interface AdminWorkflowStage extends WorkflowStage {
  is_active: boolean;
  tax_returns_count: number;
  created_at: string;
  updated_at: string;
}

export interface AdminUser {
  id: number;
  email: string;
  first_name: string | null;
  last_name: string | null;
  display_name: string;
  full_name: string;
  role: 'admin' | 'employee' | 'client';
  /** Unscheduled clock-ins skip approval. */
  flexible_hours?: boolean;
  client_id: number | null;
  client_name: string | null;
  is_active: boolean;
  is_pending: boolean;
  identity_mode?: 'legacy' | 'payroll_migrated' | 'payroll_only';
  payroll_identity_linked?: boolean;
  awaiting_payroll_link?: boolean;
  shared_staff_migrated?: boolean;
  employment_status: 'active' | 'terminated';
  termination_effective_on: string | null;
  terminated_at: string | null;
  termination_reason: string | null;
  terminated_by: { id: number; full_name: string } | null;
  time_entries_count: number;
  schedules_count: number;
  created_at: string;
  updated_at: string;
}

export interface WorkflowEventItem {
  id: number;
  event_type: string;
  description: string;
  old_value: string | null;
  new_value: string | null;
  created_at: string;
  user: {
    id: number;
    name: string;
    email: string;
  } | null;
  tax_return: {
    id: number;
    tax_year: number;
    client: {
      id: number;
      name: string;
    };
    current_status: string | null;
  };
}

export interface WorkflowEventsResponse {
  events: WorkflowEventItem[];
  pagination: {
    current_page: number;
    per_page: number;
    total_count: number;
    total_pages: number;
  };
}

// Audit Log Types
export interface AuditLog {
  id: number;
  auditable_type: string;
  auditable_id: number;
  action: 'created' | 'updated' | 'deleted' | 'archived' | 'unarchived';
  description: string;
  changes_made: Record<string, { from: unknown; to: unknown }> | null;
  metadata: string | null;
  created_at: string;
  user: {
    id: number;
    email: string;
  } | null;
}

export interface AuditLogsResponse {
  audit_logs: AuditLog[];
  pagination: {
    current_page: number;
    per_page: number;
    total_count: number;
    total_pages: number;
  };
}

// Time Tracking Types
export interface TimeCategory {
  id: number;
  name: string;
  description: string | null;
}

export interface AdminTimeCategory extends TimeCategory {
  is_active: boolean;
  time_entries_count: number;
  created_at: string;
  updated_at: string;
}

export interface ApprovalReason {
  key: string;
  label: string;
}

export interface TimeEntry {
  id: number;
  work_date: string;
  start_time: string | null;
  end_time: string | null;
  formatted_start_time: string | null;
  formatted_end_time: string | null;
  hours: number;
  regular_hours?: number;
  overtime_hours?: number;
  break_minutes: number | null;
  description: string | null;
  entry_method: 'clock' | 'manual';
  status: 'clocked_in' | 'on_break' | 'completed';
  admin_override: boolean;
  attendance_status: 'early' | 'on_time' | 'late' | null;
  approval_status: 'pending' | 'approved' | 'denied' | null;
  overtime_status: 'none' | 'pending' | 'approved' | 'denied' | null;
  approval_reasons?: ApprovalReason[];
  clock_in_at: string | null;
  clock_out_at: string | null;
  approved_by: {
    id: number;
    full_name: string;
  } | null;
  approved_at: string | null;
  approval_note: string | null;
  overtime_approved_by: {
    id: number;
    full_name: string;
  } | null;
  overtime_approved_at: string | null;
  overtime_note: string | null;
  schedule: {
    id: number;
    start_time: string;
    end_time: string;
  } | null;
  breaks: Array<{
    id: number;
    start_time: string;
    end_time: string | null;
    duration_minutes: number | null;
    active: boolean;
  }>;
  user: {
    id: number;
    email: string;
    display_name: string;
    full_name: string;
  } | null;
  time_category: {
    id: number;
    name: string;
  } | null;
  client: {
    id: number;
    name: string;
  } | null;
  tax_return: {
    id: number;
    tax_year: number;
  } | null;
  service_type: {
    id: number;
    name: string;
    color: string | null;
  } | null;
  service_task: {
    id: number;
    name: string;
  } | null;
  period_type?: 'month' | 'quarter' | 'year' | null;
  period_start?: string | null;
  period_label?: string | null;
  /** Manual day log: no start/end times; hours are the sum of the work lines. */
  duration_only?: boolean;
  /** How the entry's hours were spent, by client. Sums to `hours`. */
  work_lines?: WorkLine[];
  linked_operation_task: {
    id: number;
    title: string;
  } | null;
  /** Exact change token; send it back as expected_version when editing. */
  version?: number;
  locked_at: string | null;
  created_at: string;
  updated_at: string;
  review_flags?: HoursReportReviewFlag[];
}

export interface WorkLine {
  id: number | null;
  position: number;
  client: { id: number; name: string; client_type?: string | null; system_kind?: string | null } | null;
  client_label: string;
  description: string | null;
  service_type: { id: number; name: string; color: string | null } | null;
  service_task: { id: number; name: string } | null;
  category_label: string | null;
  period_type: 'month' | 'quarter' | 'year' | null;
  period_start: string | null;
  period_label: string | null;
  hours: number;
  minutes: number;
}

/** A work line as sent to the API. Time is minutes (preferred) or hours. */
export interface WorkLineInput {
  client_id: number | null;
  description: string;
  service_type_id?: number | null;
  service_task_id?: number | null;
  period_type?: 'month' | 'quarter' | 'year' | null;
  period_start?: string | null;
  minutes?: number;
  hours?: number;
  /** An unchanged line's stored hours, kept exactly (never rescaled). */
  exact_hours?: number;
}

export interface WorkSummaryLine {
  entry_id: number;
  work_date: string;
  time_range: string | null;
  client_id: number | null;
  client_name: string;
  system_kind: string | null;
  description: string | null;
  category: string | null;
  task: string | null;
  period: string | null;
  minutes: number;
  hours: number;
  approval_state: 'approved' | 'pending' | 'clock';
}

export interface WorkSummaryResponse {
  user: { id: number; full_name: string; email: string };
  start_date: string;
  end_date: string;
  days: Array<{ work_date: string; lines: WorkSummaryLine[]; total_minutes: number; total_hours: number; total_label: string }>;
  clients: Array<{ client_id: number | null; client_name: string; system_kind: string | null; minutes: number; hours: number; label: string; lines_count: number }>;
  total_minutes: number;
  total_hours: number;
  total_label: string;
  counts: { entries: number; lines: number; pending_entries: number; denied_entries: number; open_clock_entries: number; unassigned_minutes: number };
}

export interface UnassignedTimeEntry extends TimeEntry {
  line_issues: Array<{ id: number; missing: Array<'client' | 'category' | 'task'> }>;
}

/** Pending entries held only because the person clocked in without a schedule. */
export interface UnscheduledOnlyPreview {
  entry_ids: number[];
  /** Sent back on confirm; an entry whose version moved is skipped. */
  entries: Array<{ id: number; version: number }>;
  count: number;
  hours: number;
  oldest_work_date: string | null;
  newest_work_date: string | null;
  by_user: Array<{ id: number; name: string; entry_count: number; hours: number }>;
  /** Also unscheduled-only, but missing required work details: left in the queue. */
  needs_work_details_count: number;
  /** Every qualifying entry; above `count` when the preview is one batch of `batch_limit`. */
  total_count: number;
  batch_limit: number;
}

export interface PayPeriod {
  start_date: string;
  end_date: string;
}

/** Settings > Pay schedule, resolved for today. */
export interface PayPeriods {
  schedule: 'semi_monthly' | 'biweekly' | 'weekly';
  label: string;
  current: PayPeriod;
  previous: PayPeriod;
}

export interface UnassignedTimeResponse {
  time_entries: UnassignedTimeEntry[];
  summary: {
    entry_count: number;
    hours: number;
    by_user: Array<{ id: number; name: string; entry_count: number; hours: number }>;
    cutover_date: string | null;
    /** Settings > "Require a task on every work line". */
    task_required?: boolean;
  };
  pagination: { current_page: number; per_page: number; total_count: number; total_pages: number };
}

export interface ClockOutWorkDetails {
  client_id?: number | null;
  service_type_id?: number | null;
  service_task_id?: number | null;
  period_type?: 'month' | 'quarter' | 'year' | null;
  period_start?: string | null;
}

export interface ClientPickerOption {
  id: number;
  name: string;
  client_type: 'individual' | 'business' | null;
  system_kind?: 'internal' | null;
  business_name: string | null;
  first_name: string;
  last_name: string;
}

export interface ClockStatus {
  clocked_in: boolean;
  status: 'clocked_in' | 'on_break' | 'completed' | null;
  entry_id: number | null;
  work_date?: string | null;
  work_details?: {
    client: { id: number; name: string } | null;
    service_type: { id: number; name: string } | null;
    service_task: { id: number; name: string } | null;
    time_category: { id: number; name: string } | null;
    period_type: 'month' | 'quarter' | 'year' | null;
    period_start: string | null;
    description: string | null;
  } | null;
  clock_in_at: string | null;
  elapsed_minutes: number | null;
  break_minutes: number;
  active_break: boolean;
  active_break_started_at: string | null;
  breaks: Array<{
    start_time: string;
    end_time: string | null;
    duration_minutes: number | null;
    active: boolean;
  }>;
  schedule: {
    id: number;
    start_time: string;
    end_time: string;
    hours: number;
  } | null;
  can_clock_in: boolean;
  /** ISO date from which every work line needs a client and a category; null when off. */
  work_details_required_from?: string | null;
  /** Settings > "Require a task on every work line". */
  work_task_required?: boolean;
  /** On flexible hours, an unscheduled clock-in doesn't need approval. */
  flexible_hours?: boolean;
  clock_in_blocked_reason: 'already_clocked_in' | 'no_schedule' | 'too_early' | 'shift_ended' | null;
  minutes_until?: number;
  is_admin?: boolean;
}

export interface WorkerBreak {
  start_time: string;
  end_time: string | null;
  duration_minutes: number | null;
  active: boolean;
}

export interface WorkerDayEntry {
  id: number;
  status: string;
  entry_method?: 'clock' | 'manual';
  clock_in_at: string | null;
  clock_out_at: string | null;
  hours: number;
  time_category?: {
    id: number;
    name: string;
  } | null;
  breaks: WorkerBreak[];
}

export interface WorkerStatus {
  user: {
    id: number;
    full_name: string;
    display_name: string;
    email: string;
  };
  schedule: {
    start_time: string;
    end_time: string;
    hours: number;
  } | null;
  status: string;
  clock_in_at: string | null;
  clock_out_at: string | null;
  completed_hours: number;
  active_break: boolean;
  break_started_at: string | null;
  total_break_minutes: number;
  breaks?: WorkerBreak[];
  time_category?: {
    id: number;
    name: string;
  } | null;
  day_entries?: WorkerDayEntry[];
}

export interface TimeEntriesResponse {
  time_entries: TimeEntry[];
  pagination: {
    current_page: number;
    per_page: number;
    total_count: number;
    total_pages: number;
    truncated?: boolean;
  };
  summary: {
    total_hours: number;
    total_break_hours: number;
    entry_count: number;
  };
}

export interface PaginationMeta {
  current_page: number;
  per_page: number;
  total_count: number;
  total_pages: number;
}

export interface PendingApprovalsSummary {
  total_hours: number;
  entry_count: number;
  oldest_work_date: string | null;
  newest_work_date: string | null;
  pending_time_entry_count: number;
  pending_overtime_count: number;
  manual_count: number;
  clock_count: number;
  counts_by_date: Array<{ work_date: string; count: number; hours: number }>;
  counts_by_client?: Array<{ id: number | null; name: string; count: number; hours: number }>;
}

export interface PendingApprovalsParams {
  date?: string;
  start_date?: string;
  end_date?: string;
  through_date?: string;
  since_date?: string;
  user_id?: number;
  time_category_id?: number;
  client_id?: number;
  service_type_id?: number;
  service_task_id?: number;
  approval_type?: 'time_entry' | 'overtime' | 'both';
  entry_method?: 'clock' | 'manual';
  sort?: 'work_date' | 'created_at' | 'employee' | 'hours' | 'approval_type' | 'category' | 'client' | 'service';
  direction?: 'asc' | 'desc';
  page?: number;
  per_page?: number;
}

export interface PendingApprovalsResponse {
  pending_entries: TimeEntry[];
  count: number;
  pagination?: PaginationMeta & { truncated?: boolean };
  summary?: PendingApprovalsSummary;
  filters?: Record<string, string | number>;
  sort?: { field: string; direction: 'asc' | 'desc' };
}

export interface HoursReportEntry {
  id: number;
  work_date: string;
  start_time: string | null;
  end_time: string | null;
  formatted_start_time: string | null;
  formatted_end_time: string | null;
  total_hours: number;
  regular_hours: number;
  overtime_hours: number;
  break_minutes: number;
  description: string | null;
  entry_method: string;
  approval_status: string | null;
  approved_by: { id: number; full_name: string } | null;
  approved_at: string | null;
  overtime_status: string | null;
  overtime_approved_by: { id: number; full_name: string } | null;
  overtime_approved_at: string | null;
  locked_at: string | null;
  review_flags: HoursReportReviewFlag[];
  time_category: { id: number; name: string } | null;
  client: { id: number; name: string } | null;
  tax_return: { id: number; tax_year: number } | null;
  service_type: { id: number; name: string; color?: string | null } | null;
  service_task: { id: number; name: string } | null;
  category_label?: string | null;
  period_type?: 'month' | 'quarter' | 'year' | null;
  period_start?: string | null;
  period_label?: string | null;
  breaks: Array<{ id: number; start_time: string | null; end_time: string | null; duration_minutes: number | null }>;
  /**
   * The entry's work lines within the report's filters (a client filter
   * returns only that client's lines). The entry-level fields mirror line 1,
   * so render from these when present.
   */
  work_lines?: HoursReportWorkLine[];
}

/** A work line in the hours report: a WorkLine with report hours instead of `hours`. */
export type HoursReportWorkLine = Omit<WorkLine, 'hours'> & {
  total_hours: number;
  regular_hours: number;
  overtime_hours: number;
};

/** Hours grouped by client -> category -> task -> period. */
export interface HoursReportWorkBreakdownRow {
  client_id: number | null;
  client_name: string;
  service_type_id: number | null;
  time_category_id: number | null;
  category_name: string;
  legacy_category: boolean;
  service_task_id: number | null;
  task_name: string;
  period_type: 'month' | 'quarter' | 'year' | null;
  period_start: string | null;
  period_label: string;
  total_hours: number;
  regular_hours: number;
  overtime_hours: number;
  entries_count: number;
}

export type HoursReportReviewFlag = 'uncategorized' | 'missing_client' | 'missing_category' | 'long_shift' | 'overlap';

export interface HoursReportQuality {
  status: 'clear' | 'needs_review';
  flagged_entries_count: number;
  uncategorized_count: number;
  missing_client_count: number;
  /** Lines dated from the work-details cutover without a category. */
  missing_category_count: number;
  long_shift_count: number;
  overlapping_entry_count: number;
  long_shift_threshold_hours: number;
}

export interface HoursReportDay {
  work_date: string;
  total_hours: number;
  regular_hours: number;
  overtime_hours: number;
  break_hours: number;
  entries: HoursReportEntry[];
}

export interface HoursReportGroup {
  id: number | null;
  name: string;
  total_hours: number;
  regular_hours: number;
  overtime_hours: number;
  break_hours: number;
  entries_count: number;
}

export interface HoursReportWeek {
  week_start: string;
  week_end: string;
  weekly_total_hours: number;
  period_hours: number;
  context_hours: number;
  regular_hours: number;
  overtime_hours: number;
  context_note: string | null;
}

export interface HoursReportEmployee {
  id: number;
  email: string | null;
  first_name: string | null;
  last_name: string | null;
  display_name: string;
  full_name: string;
  role: 'admin' | 'employee';
  status: 'active' | 'pending' | 'inactive' | string;
  total_hours: number;
  regular_hours: number;
  overtime_hours: number;
  break_hours: number;
  entries_count: number;
  days_worked: number;
  first_work_date: string | null;
  last_work_date: string | null;
  ready: boolean;
  issues: {
    pending_count: number;
    denied_count: number;
    pending_overtime_count: number;
    denied_overtime_count: number;
    open_clock_count: number;
  };
  quality: HoursReportQuality;
  excluded_entries: HoursReportEntry[];
  days: HoursReportDay[];
  categories: HoursReportGroup[];
  clients: HoursReportGroup[];
  services: HoursReportGroup[];
  work_breakdown?: HoursReportWorkBreakdownRow[];
  weeks: HoursReportWeek[];
}

// Present on a report only when the range includes workers who moved their
// live time to Payroll (rollout switched on).
export interface TimekeepingHandoffCoverage {
  moved_workers: Array<MovedTimekeepingWorker & { covered_until: string }>;
  note: string;
}

export interface HoursReportResponse {
  start_date: string;
  end_date: string;
  timekeeping_handoff?: TimekeepingHandoffCoverage;
  context_start_date: string;
  context_end_date: string;
  generated_at: string;
  ready: boolean;
  quality: HoursReportQuality;
  finalization: {
    status: 'finalized' | 'partially_finalized' | 'not_finalized';
    label: string;
    selected_days: number;
    finalized_days: number;
    locks: TimePeriodLock[];
  };
  filters: Record<string, string | number | boolean>;
  overtime_policy: {
    daily_threshold_hours: number;
    weekly_threshold_hours: number;
  };
  summary: {
    employee_count: number;
    total_hours: number;
    regular_hours: number;
    overtime_hours: number;
    break_hours: number;
    entries_count: number;
    pending_count: number;
    denied_count: number;
    pending_overtime_count: number;
    denied_overtime_count: number;
    open_clock_count: number;
  };
  employees: HoursReportEmployee[];
}

export interface HoursReportParams {
  start_date: string;
  end_date: string;
  user_id?: number;
  role?: 'admin' | 'employee';
  status?: 'active' | 'pending' | 'terminated';
  time_category_id?: number;
  client_id?: number;
  service_type_id?: number;
  service_task_id?: number;
  period_type?: 'month' | 'quarter' | 'year';
  period_start?: string;
  entry_method?: 'clock' | 'manual';
  approval_status?: 'pending' | 'approved' | 'denied' | 'approved_or_standard';
  overtime_status?: 'none' | 'pending' | 'approved' | 'denied';
  include_empty?: boolean;
}

export interface TimePeriodLock {
  id: number;
  start_date: string;
  end_date: string;
  locked_at: string;
  reason: string | null;
  locked_by: {
    id: number;
    full_name: string;
    email: string;
  };
}

export interface TimePeriodLockStatusResponse {
  week_start: string;
  week_end: string;
  locked: boolean;
  lock: TimePeriodLock | null;
}

// Schedule Types
export interface Schedule {
  id: number;
  user_id: number;
  user: {
    id: number;
    email: string;
    display_name: string;
    full_name: string;
    employment_status: 'active' | 'terminated';
  } | null;
  work_date: string;
  start_time: string;
  end_time: string;
  formatted_start_time: string;
  formatted_end_time: string;
  formatted_time_range: string;
  hours: number;
  notes: string | null;
  created_by: {
    id: number;
    email: string;
  } | null;
  created_at: string;
  updated_at: string;
}

export interface SchedulesResponse {
  schedules: Schedule[];
  users: Array<{
    id: number;
    email: string;
    display_name: string;
    full_name: string;
    employment_status: 'active' | 'terminated';
  }>;
}

// Schedule Time Preset Types
export interface ScheduleTimePreset {
  id: number;
  label: string;
  start_time: string;
  end_time: string;
  formatted_start_time: string;
  formatted_end_time: string;
  position: number;
  active: boolean;
  created_at?: string;
  updated_at?: string;
}

export interface ScheduleTimePresetsResponse {
  presets: ScheduleTimePreset[];
}

// Document Types
export interface Document {
  id: number;
  filename: string;
  document_type: string | null;
  content_type: string | null;
  file_size: number | null;
  uploaded_by: {
    id: number;
    email: string;
    name?: string;
    role?: string;
  } | null;
  uploaded_by_source?: 'client' | 'staff' | 'intake';
  uploaded_by_label?: string;
  uploaded_by_name?: string;
  created_at: string;
  tax_return_id: number;
}

// Portal Types
export interface PortalTaxReturnSummary {
  id: number;
  tax_year: number;
  return_type?: string;
  form_type?: string | null;
  status: string;
  status_slug: string;
  status_color: string | null;
  assigned_to: string | null;
  documents_enabled?: boolean;
  signature_status?: string;
  income_sources: { id: number; source_type: string; payer_name: string }[];
  documents_count: number;
  created_at: string;
  updated_at: string;
}

export interface PortalDocument {
  id: number;
  filename: string;
  document_type: string | null;
  content_type: string | null;
  file_size: number | null;
  uploaded_by?: string | null;
  uploaded_by_source?: 'client' | 'staff' | 'intake';
  uploaded_by_label?: string;
  uploaded_by_name?: string;
  created_at: string;
}

export interface PortalTaxReturnDetail extends PortalTaxReturnSummary {
  documents: PortalDocument[];
  workflow_progress: {
    current_stage: string;
    current_position: number;
    stages: {
      name: string;
      slug: string;
      position: number;
      color: string | null;
      completed: boolean;
      current: boolean;
    }[];
  };
}

export interface PortalActionItem {
  type: string;
  message: string;
  tax_return_id: number;
  tax_year: number;
}

export interface PortalDashboardResponse {
  client: {
    id: number;
    first_name: string;
    full_name: string;
    email: string;
    phone: string | null;
    notification_preference: string;
  };
  tax_returns: PortalTaxReturnSummary[];
  action_items: PortalActionItem[];
}

export interface PresignResponse {
  upload_url: string;
  s3_key: string;
  expires_in: number;
}

export interface DownloadResponse {
  download_url: string;
  expires_in: number;
}

type DocumentDisposition = 'inline' | 'attachment';

// Service Types and Tasks
export interface ServiceTask {
  id: number;
  service_type_id?: number;
  name: string;
  description: string | null;
  is_active?: boolean;
  position?: number;
  created_at?: string;
  updated_at?: string;
}

export interface ServiceType {
  id: number;
  name: string;
  description: string | null;
  color: string | null;
  /** Category for internal work (shown for the Internal – Cornerstone client). */
  internal?: boolean;
  is_active?: boolean;
  position?: number;
  tasks?: ServiceTask[];
  created_at?: string;
  updated_at?: string;
}

export interface ServiceTypesResponse {
  service_types: ServiceType[];
}

// Operations Checklist Types
export interface OperationTemplateTask {
  id: number;
  operation_template_id?: number;
  title: string;
  description: string | null;
  position: number;
  default_assignee_id: number | null;
  due_offset_value: number | null;
  due_offset_unit: 'hours' | 'days' | null;
  due_offset_from: 'cycle_start' | 'cycle_end' | null;
  evidence_required: boolean;
  dependency_template_task_ids: number[];
  is_active: boolean;
  created_at?: string;
  updated_at?: string;
}

export interface OperationTemplate {
  id: number;
  name: string;
  description: string | null;
  category: 'payroll' | 'bookkeeping' | 'compliance' | 'general' | 'custom';
  recurrence_type: 'weekly' | 'biweekly' | 'monthly' | 'quarterly' | 'custom';
  recurrence_interval: number | null;
  recurrence_anchor: string | null;
  auto_generate: boolean;
  is_active: boolean;
  created_by_id: number | null;
  created_at: string;
  updated_at: string;
  tasks: OperationTemplateTask[];
}

export interface OperationTemplatesResponse {
  operation_templates: OperationTemplate[];
}

export interface ClientOperationAssignment {
  id: number;
  client_id: number;
  operation_template_id: number;
  operation_template_name: string | null;
  operation_template_category?: OperationTemplate['category'] | null;
  payroll_retired?: boolean;
  auto_generate: boolean;
  assignment_status: 'active' | 'paused';
  starts_on: string | null;
  ends_on: string | null;
  excluded_template_task_ids: number[];
  created_by_id: number | null;
  created_at: string;
  updated_at: string;
}

export interface PayrollChecklistStepDisposition {
  operation_task_id: number;
  title: string;
  position: number;
  previous_status: string;
  disposition: 'completed_in_tax' | 'transferred_to_c03';
  c03_step_key: string;
  c03_label: string;
  owner: string;
  proof: string;
  note: string | null;
}

export interface PayrollChecklistCycleDisposition {
  operation_cycle_id: number;
  cycle_label: string;
  period_start: string;
  period_end: string;
  previous_status: string;
  final_status: 'completed' | 'cancelled';
  steps: PayrollChecklistStepDisposition[];
}

export interface PayrollChecklistRetirementSummary {
  id: number;
  client_id: number;
  retired_at: string;
  retired_by: { id: number; name: string } | null;
  c03_verified_at: string;
  c03_verified_by: string;
  c03_verification_reference: string;
  payroll_company_id: string | null;
  payroll_run_board_url: string | null;
  payroll_run_board_label: string;
  notes: string | null;
  open_cycles_disposition: PayrollChecklistCycleDisposition[];
  open_cycles_accounted_count: number;
  transferred_steps_count: number;
  completed_at_handoff_steps_count: number;
}

export interface PayrollChecklistRetirementPreflightCycle {
  id: number;
  cycle_label: string;
  operation_template_name: string | null;
  period_start: string;
  period_end: string;
  pay_date: string | null;
  status: string;
  done_count: number;
  total_count: number;
  outstanding_count: number;
  tasks: Array<{
    id: number;
    title: string;
    position: number;
    status: string;
    done: boolean;
    assigned_to: { id: number; name: string } | null;
    notes: string | null;
    proof_url: string | null;
    evidence_note: string | null;
    c03_step_key: string;
    c03_label: string;
  }>;
}

export interface PayrollChecklistRetirementPreflightResponse {
  client_id: number;
  client_name: string;
  status: 'pending' | 'retired';
  payroll_run_board_url: string | null;
  payroll_run_board_label: string;
  active_payroll_assignments_count: number;
  historical_payroll_cycles_count: number;
  open_payroll_cycles: PayrollChecklistRetirementPreflightCycle[];
  outstanding_steps_count: number;
  ready_without_step_dispositions: boolean;
  retirement: PayrollChecklistRetirementSummary | null;
}

export interface PayrollChecklistRetiredHistoricalPeriod {
  checklist_period_id: number;
  cycle_label: string;
  period_start: string;
  period_end: string;
  label: string;
  done_count: number;
  total_count: number;
  status: 'open' | 'completed' | 'transferred';
}

export interface PayrollChecklistRetiredClientEntry {
  client_id: number;
  client_name: string;
  retirement: PayrollChecklistRetirementSummary;
  historical_periods_count: number;
  historical_periods: PayrollChecklistRetiredHistoricalPeriod[];
}

export interface PayrollChecklistHandoffSummary {
  pending_count: number;
  retired_count: number;
  payroll_run_board_url: string | null;
  payroll_run_board_label: string;
}

export interface OperationTaskItem {
  id: number;
  operation_cycle_id: number;
  cycle_label?: string | null;
  operation_template_name?: string | null;
  operation_template_category?: OperationTemplate['category'] | null;
  read_only?: boolean;
  handoff_disposition?: PayrollChecklistStepDisposition | null;
  operation_template_task_id: number;
  client_id: number;
  client_name?: string | null;
  title: string;
  description: string | null;
  position: number;
  status: 'not_started' | 'in_progress' | 'blocked' | 'done';
  assigned_to: { id: number; name: string } | null;
  due_at: string | null;
  started_at: string | null;
  completed_at: string | null;
  completed_by: { id: number; name: string } | null;
  evidence_required: boolean;
  evidence_note: string | null;
  proof_url?: string | null;
  notes: string | null;
  unmet_prerequisites: Array<{
    id: number;
    title: string;
    status: 'not_started' | 'in_progress' | 'blocked' | 'done';
  }>;
  linked_time_entry_id: number | null;
  linked_time_entry: {
    id: number;
    work_date: string;
    hours: number;
    user_name: string;
  } | null;
  created_at: string;
  updated_at: string;
}

export interface OperationCycle {
  id: number;
  client_id: number;
  operation_template_id: number;
  operation_template_name: string | null;
  operation_template_category?: OperationTemplate['category'] | null;
  client_operation_assignment_id: number | null;
  period_start: string;
  period_end: string;
  cycle_label: string;
  generation_mode: 'auto' | 'manual';
  status: 'active' | 'completed' | 'cancelled';
  read_only?: boolean;
  payroll_checklist_retirement?: PayrollChecklistRetirementSummary | null;
  cycle_disposition?: PayrollChecklistCycleDisposition | null;
  generated_at: string | null;
  generated_by: { id: number; name: string } | null;
  created_at: string;
  updated_at: string;
  tasks?: OperationTaskItem[];
}

export interface OperationTasksResponse {
  operation_tasks: OperationTaskItem[];
  meta?: {
    current_page: number;
    per_page: number;
    total_count: number;
    total_pages: number;
  };
}

export interface OperationCyclesResponse {
  operation_cycles: OperationCycle[];
  meta?: {
    current_page: number;
    per_page: number;
    total_count: number;
    total_pages: number;
  };
}

export interface PayrollChecklistPeriodCell {
  period_start: string;
  period_end: string;
  checklist_period_id: number | null;
  done_count: number;
  total_count: number;
  status: 'open' | 'completed';
}

export interface PayrollNoticeDestination {
  enabled: boolean;
  url: string | null;
}

// Where Payroll replaces the practice time screens for workers who moved.
// Worker routes come for everyone; the review routes only for admins.
export interface TimekeepingHandoffRoutes {
  clock?: string;
  log_my_day?: string;
  work_summary?: string;
  my_schedule?: string;
  time_review?: string;
  work_details?: string;
  hours_report?: string;
  team_schedule?: string;
  live_team?: string;
}

export interface MovedTimekeepingWorker {
  user_id: number;
  name: string;
  email: string;
  moved_on: string;
  // false while moved_on is still a scheduled future date; absent means in effect.
  in_effect?: boolean;
}

// GET /api/v1/timekeeping_handoff_status. With the rollout off, enabled is
// false and nothing else is filled in.
export interface TimekeepingHandoffStatus {
  enabled: boolean;
  payroll_configured?: boolean;
  // True once today (Guam) is on or after moved_on. moved_on alone can be a
  // scheduled future date, which leaves Tax clock-in and Log my day usable.
  current_user_moved: boolean;
  moved_on: string | null;
  moved_workers: MovedTimekeepingWorker[];
  any_moved_workers?: boolean;
  all_active_staff_moved?: boolean;
  routes: TimekeepingHandoffRoutes | null;
}

export interface TimekeepingHandoffRecord {
  user_id: number;
  name: string;
  email: string;
  moved_on: string;
  note: string | null;
  updated_at: string;
}

export interface PayrollChecklistBoardResponse {
  periods: Array<{
    start: string;
    end: string;
    label: string;
  }>;
  rows: Array<{
    client_id: number;
    client_name: string;
    cells: PayrollChecklistPeriodCell[];
  }>;
  payroll_checklist_retirement_enabled?: boolean;
  retired_clients?: PayrollChecklistRetiredClientEntry[];
  handoff_summary?: PayrollChecklistHandoffSummary;
}

export interface PayrollChecklistPeriodDetailResponse {
  period: {
    id: number;
    client_id: number;
    client_name: string;
    start: string;
    end: string;
    pay_date: string | null;
    status: 'open' | 'completed' | 'transferred';
    done_count: number;
    total_count: number;
  };
  items: Array<{
    id: number;
    key: string;
    label: string;
    position: number;
    required: boolean;
    done: boolean;
    completed_at: string | null;
    completed_by: { id: number; name: string } | null;
    note: string | null;
    proof_url: string | null;
    handoff_disposition?: PayrollChecklistStepDisposition | null;
  }>;
  read_only?: boolean;
  retirement?: PayrollChecklistRetirementSummary | null;
  cycle_disposition?: PayrollChecklistCycleDisposition | null;
}

// Daily Tasks
export interface DailyTask {
  id: number;
  title: string;
  task_date: string;
  position: number;
  status: 'not_started' | 'in_progress' | 'dms_reviewing' | 'ready_to_file' | 'ready_for_signature' | 'completed' | 'filed_with_drt' | 'filed_with_irs' | 'pending_info' | 'other' | 'done';
  priority: 'low' | 'normal' | 'high' | 'urgent';
  form_service: string | null;
  comments: string | null;
  due_date: string | null;
  client: { id: number; name: string } | null;
  tax_return: { id: number; tax_year: number; filing_status: string } | null;
  service_type: { id: number; name: string } | null;
  assigned_to: { id: number; name: string } | null;
  reviewed_by: { id: number; name: string } | null;
  created_by: { id: number; name: string } | null;
  status_changed_at: string | null;
  status_changed_by: { id: number; name: string } | null;
  completed_at: string | null;
  completed_by: { id: number; name: string } | null;
  created_at: string;
  updated_at: string;
}

export interface DailyTasksResponse {
  daily_tasks: DailyTask[];
}

export interface ImportPreviewRow {
  client: string;
  form_service?: string;
  comments?: string;
  staff_text?: string;
  staff_id?: number | null;
  reviewed_by_text?: string;
  reviewed_by_id?: number | null;
  status_text?: string;
  resolved_status?: string;
}

// API functions
export const api = {
  // Auth
  getCurrentUser: () =>
    fetchApi<{ user: CurrentUser }>('/api/v1/auth/me', {
      method: 'POST',
    }),

  // Intake (public - no auth required)
  submitIntake: (data: Record<string, unknown>) =>
    fetchApiPublic<IntakeSubmitResponse>('/api/v1/intake', {
      method: 'POST',
      body: JSON.stringify({ intake: data }),
    }),

  presignIntakeDocumentUpload: (uploadToken: string, filename: string, contentType: string, fileSize: number) =>
    fetchApiPublic<PresignResponse>('/api/v1/intake_documents/presign', {
      method: 'POST',
      body: JSON.stringify({ upload_token: uploadToken, filename, content_type: contentType, file_size: fileSize }),
    }),

  registerIntakeDocument: (uploadToken: string, data: {
    filename: string;
    s3_key: string;
    content_type: string;
    file_size: number;
    document_type: string;
  }) =>
    fetchApiPublic<{ document: Document }>('/api/v1/intake_documents', {
      method: 'POST',
      body: JSON.stringify({ upload_token: uploadToken, document: data }),
    }),

  // Contact form (public - no auth required)
  submitContact: (data: { name: string; email: string; phone?: string; subject: string; message: string }) =>
    fetchApiPublic<{ success: boolean; message: string }>('/api/v1/contact', {
      method: 'POST',
      body: JSON.stringify(data),
    }),

  // Workflow stages (public - no auth required)
  getWorkflowStages: () =>
    fetchApiPublic<{ workflow_stages: WorkflowStage[] }>('/api/v1/workflow_stages'),

  // Clients
  /** Every active client for pickers, labeled (business name or First Last) and sorted by that label. */
  getClientOptions: () =>
    fetchApi<{ clients: ClientPickerOption[] }>('/api/v1/clients/options'),

  getClients: (params?: { 
    page?: number; 
    search?: string; 
    per_page?: number; 
    stage?: string;
    service_type_id?: number;
    client_type?: 'individual' | 'business';
    service_only?: boolean;
    show_archived?: string;
  }) => {
    const searchParams = new URLSearchParams();
    if (params?.page) searchParams.set('page', params.page.toString());
    if (params?.search) searchParams.set('search', params.search);
    if (params?.per_page) searchParams.set('per_page', params.per_page.toString());
    if (params?.stage) searchParams.set('stage', params.stage);
    if (params?.service_type_id) searchParams.set('service_type_id', params.service_type_id.toString());
    if (params?.client_type) searchParams.set('client_type', params.client_type);
    if (params?.service_only !== undefined) searchParams.set('service_only', params.service_only.toString());
    if (params?.show_archived) searchParams.set('show_archived', params.show_archived);
    const query = searchParams.toString();
    return fetchApi<ClientsResponse>(`/api/v1/clients${query ? `?${query}` : ''}`);
  },

  getClient: (id: number) =>
    fetchApi<ClientDetailResponse>(`/api/v1/clients/${id}`),

  createClient: (data: {
    first_name: string;
    last_name: string;
    email: string;
    phone: string;
    date_of_birth?: string | null;
    filing_status?: string;
    is_new_client?: boolean;
    client_type?: 'individual' | 'business';
    business_name?: string;
    is_service_only?: boolean;
    service_type_ids?: number[];
    tax_year?: number;
    contacts?: Array<{
      first_name: string;
      last_name: string;
      email?: string;
      phone?: string;
      role?: string;
      is_primary?: boolean;
    }>;
  }) =>
    fetchApi<{ client: ClientSummary }>('/api/v1/clients', {
      method: 'POST',
      body: JSON.stringify({ client: data }),
    }),

  updateClient: (id: number, data: Record<string, unknown>) =>
    fetchApi<{ client: ClientDetailResponse['client'] }>(`/api/v1/clients/${id}`, {
      method: 'PATCH',
      body: JSON.stringify({ client: data }),
    }),

  archiveClient: (id: number) =>
    fetchApi<{ client: ClientDetailResponse['client'] }>(`/api/v1/clients/${id}/archive`, {
      method: 'POST',
    }),

  unarchiveClient: (id: number) =>
    fetchApi<{ client: ClientDetailResponse['client'] }>(`/api/v1/clients/${id}/unarchive`, {
      method: 'POST',
    }),

  // Intake review (public intakes that matched an existing client)
  getIntakeSubmission: (id: number) =>
    fetchApi<{ intake_submission: IntakeSubmissionDetail }>(`/api/v1/intake_submissions/${id}`),

  mergeIntakeSubmission: (id: number, data: { fields: string[]; include_dependents: boolean }) =>
    fetchApi<{ intake_submission: IntakeSubmissionSummary; client_id: number }>(`/api/v1/intake_submissions/${id}/merge`, {
      method: 'POST',
      body: JSON.stringify(data),
    }),

  keepIntakeSubmissionSeparate: (id: number) =>
    fetchApi<{ intake_submission: IntakeSubmissionSummary }>(`/api/v1/intake_submissions/${id}/keep_separate`, {
      method: 'POST',
    }),

  // Client Contacts
  getClientContacts: (clientId: number) =>
    fetchApi<{ contacts: ClientContact[] }>(`/api/v1/clients/${clientId}/contacts`),
  createClientContact: (clientId: number, data: {
    first_name: string;
    last_name: string;
    email?: string;
    phone?: string;
    role?: string;
    is_primary?: boolean;
  }) =>
    fetchApi<{ contact: ClientContact }>(`/api/v1/clients/${clientId}/contacts`, {
      method: 'POST',
      body: JSON.stringify({ contact: data }),
    }),
  updateClientContact: (clientId: number, contactId: number, data: {
    first_name?: string;
    last_name?: string;
    email?: string;
    phone?: string;
    role?: string;
    is_primary?: boolean;
  }) =>
    fetchApi<{ contact: ClientContact }>(`/api/v1/clients/${clientId}/contacts/${contactId}`, {
      method: 'PATCH',
      body: JSON.stringify({ contact: data }),
    }),
  deleteClientContact: (clientId: number, contactId: number) =>
    fetchApi<void>(`/api/v1/clients/${clientId}/contacts/${contactId}`, {
      method: 'DELETE',
    }),

  // Operations Templates
  getOperationTemplates: (includeInactive: boolean = false) =>
    fetchApi<OperationTemplatesResponse>(`/api/v1/operation_templates${includeInactive ? '?include_inactive=true' : ''}`),

  createOperationTemplate: (data: {
    name: string;
    description?: string;
    category: 'payroll' | 'bookkeeping' | 'compliance' | 'general' | 'custom';
    recurrence_type: 'weekly' | 'biweekly' | 'monthly' | 'quarterly' | 'custom';
    recurrence_interval?: number;
    recurrence_anchor?: string;
    auto_generate?: boolean;
    is_active?: boolean;
  }) =>
    fetchApi<{ operation_template: OperationTemplate }>('/api/v1/operation_templates', {
      method: 'POST',
      body: JSON.stringify({ operation_template: data }),
    }),

  updateOperationTemplate: (id: number, data: Partial<{
    name: string;
    description: string;
    category: 'payroll' | 'bookkeeping' | 'compliance' | 'general' | 'custom';
    recurrence_type: 'weekly' | 'biweekly' | 'monthly' | 'quarterly' | 'custom';
    recurrence_interval: number | null;
    recurrence_anchor: string | null;
    auto_generate: boolean;
    is_active: boolean;
  }>) =>
    fetchApi<{ operation_template: OperationTemplate }>(`/api/v1/operation_templates/${id}`, {
      method: 'PATCH',
      body: JSON.stringify({ operation_template: data }),
    }),

  deleteOperationTemplate: (id: number) =>
    fetchApi<void>(`/api/v1/operation_templates/${id}`, {
      method: 'DELETE',
    }),

  // Operation Template Tasks
  getOperationTemplateTasks: (templateId: number, includeInactive: boolean = false) =>
    fetchApi<{ tasks: OperationTemplateTask[] }>(`/api/v1/operation_templates/${templateId}/tasks${includeInactive ? '?include_inactive=true' : ''}`),

  reorderOperationTemplateTasks: (templateId: number, positions: Array<{ id: number; position: number }>) =>
    fetchApi<{ tasks: OperationTemplateTask[] }>(`/api/v1/operation_templates/${templateId}/tasks/reorder`, {
      method: 'POST',
      body: JSON.stringify({ positions }),
    }),

  createOperationTemplateTask: (templateId: number, data: {
    title: string;
    description?: string;
    position?: number;
    default_assignee_id?: number;
    due_offset_value?: number;
    due_offset_unit?: 'hours' | 'days';
    due_offset_from?: 'cycle_start' | 'cycle_end';
    evidence_required?: boolean;
    dependency_template_task_ids?: number[];
    is_active?: boolean;
  }) =>
    fetchApi<{ task: OperationTemplateTask }>(`/api/v1/operation_templates/${templateId}/tasks`, {
      method: 'POST',
      body: JSON.stringify({ task: data }),
    }),

  updateOperationTemplateTask: (id: number, data: Partial<{
    title: string;
    description: string | null;
    position: number;
    default_assignee_id: number | null;
    due_offset_value: number | null;
    due_offset_unit: 'hours' | 'days' | null;
    due_offset_from: 'cycle_start' | 'cycle_end' | null;
    evidence_required: boolean;
    dependency_template_task_ids: number[];
    is_active: boolean;
  }>) =>
    fetchApi<{ task: OperationTemplateTask }>(`/api/v1/operation_template_tasks/${id}`, {
      method: 'PATCH',
      body: JSON.stringify({ task: data }),
    }),

  deleteOperationTemplateTask: (id: number) =>
    fetchApi<void>(`/api/v1/operation_template_tasks/${id}`, {
      method: 'DELETE',
    }),

  // Client Operation Assignments
  getClientOperationAssignments: (clientId: number) =>
    fetchApi<{ assignments: ClientOperationAssignment[] }>(`/api/v1/clients/${clientId}/operation_assignments`),

  createClientOperationAssignment: (clientId: number, data: {
    operation_template_id: number;
    auto_generate?: boolean;
    assignment_status?: 'active' | 'paused';
    starts_on?: string;
    ends_on?: string;
    excluded_template_task_ids?: number[];
  }) =>
    fetchApi<{ assignment: ClientOperationAssignment }>(`/api/v1/clients/${clientId}/operation_assignments`, {
      method: 'POST',
      body: JSON.stringify({ assignment: data }),
    }),

  updateClientOperationAssignment: (assignmentId: number, data: Partial<{
    auto_generate: boolean;
    assignment_status: 'active' | 'paused';
    starts_on: string | null;
    ends_on: string | null;
    excluded_template_task_ids: number[];
  }>) =>
    fetchApi<{ assignment: ClientOperationAssignment }>(`/api/v1/client_operation_assignments/${assignmentId}`, {
      method: 'PATCH',
      body: JSON.stringify({ assignment: data }),
    }),

  // Operation Cycles
  getClientOperationCycles: (
    clientId: number,
    params?: {
      page?: number;
      per_page?: number;
    }
  ) => {
    const searchParams = new URLSearchParams();
    if (params?.page) searchParams.set('page', params.page.toString());
    if (params?.per_page) searchParams.set('per_page', params.per_page.toString());
    const query = searchParams.toString();
    return fetchApi<OperationCyclesResponse>(`/api/v1/clients/${clientId}/operation_cycles${query ? `?${query}` : ''}`);
  },

  generateOperationCycle: (clientId: number, data: {
    operation_template_id?: number;
    client_operation_assignment_id?: number;
    period_start?: string;
    period_end?: string;
  }) =>
    fetchApi<{ operation_cycle: OperationCycle }>(`/api/v1/clients/${clientId}/operation_cycles/generate`, {
      method: 'POST',
      body: JSON.stringify(data),
    }),

  getOperationCycle: (cycleId: number) =>
    fetchApi<{ operation_cycle: OperationCycle }>(`/api/v1/operation_cycles/${cycleId}`),

  // Where Notice Response sends employer payroll notices (Payroll Agency Notices)
  getPayrollNoticeDestination: () =>
    fetchApi<PayrollNoticeDestination>('/api/v1/payroll_notice_destination'),

  // Moved-to-Payroll time status for the practice time screens (dark until switched on)
  getTimekeepingHandoffStatus: () =>
    fetchApi<TimekeepingHandoffStatus>('/api/v1/timekeeping_handoff_status'),

  setTimekeepingHandoff: (userId: number, movedOn: string, note?: string) =>
    fetchApi<{ timekeeping_handoff: TimekeepingHandoffRecord }>('/api/v1/admin/timekeeping_handoffs', {
      method: 'POST',
      body: JSON.stringify({ user_id: userId, moved_on: movedOn, ...(note !== undefined ? { note } : {}) }),
    }),

  clearTimekeepingHandoff: (userId: number) =>
    fetchApi<null>(`/api/v1/admin/timekeeping_handoffs/${userId}`, { method: 'DELETE' }),

  // Payroll Checklist Board (facade API)
  getPayrollChecklistBoard: (params?: { start?: string; end?: string }) => {
    const searchParams = new URLSearchParams();
    if (params?.start) searchParams.set('start', params.start);
    if (params?.end) searchParams.set('end', params.end);
    const query = searchParams.toString();
    return fetchApi<PayrollChecklistBoardResponse>(`/api/v1/payroll_checklists/board${query ? `?${query}` : ''}`);
  },

  getPayrollChecklistPeriod: (periodId: number) =>
    fetchApi<PayrollChecklistPeriodDetailResponse>(`/api/v1/payroll_checklists/periods/${periodId}`),

  createPayrollChecklistPeriod: (data: {
    client_id: number;
    start: string;
    end: string;
    pay_date?: string;
  }) =>
    fetchApi<{ period: PayrollChecklistPeriodDetailResponse['period'] }>('/api/v1/payroll_checklists/periods', {
      method: 'POST',
      body: JSON.stringify(data),
    }),

  togglePayrollChecklistItem: (itemId: number, done: boolean) =>
    fetchApi<{ item: PayrollChecklistPeriodDetailResponse['items'][0] }>(`/api/v1/payroll_checklists/items/${itemId}/toggle`, {
      method: 'PATCH',
      body: JSON.stringify({ done }),
    }),

  updatePayrollChecklistItem: (itemId: number, data: { note?: string; proof_url?: string }) =>
    fetchApi<{ item: PayrollChecklistPeriodDetailResponse['items'][0] }>(`/api/v1/payroll_checklists/items/${itemId}`, {
      method: 'PATCH',
      body: JSON.stringify(data),
    }),

  completePayrollChecklistPeriod: (periodId: number) =>
    fetchApi<{ period: { id: number; status: 'completed' } }>(`/api/v1/payroll_checklists/periods/${periodId}/complete`, {
      method: 'POST',
    }),

  reopenPayrollChecklistPeriod: (periodId: number) =>
    fetchApi<{ period: { id: number; status: 'open' } }>(`/api/v1/payroll_checklists/periods/${periodId}/reopen`, {
      method: 'POST',
    }),

  // Client-by-client payroll checklist retirement (C-03 handoff)
  getPayrollChecklistRetirement: (clientId: number) =>
    fetchApi<PayrollChecklistRetirementPreflightResponse>(`/api/v1/clients/${clientId}/payroll_checklist_retirement`),

  retirePayrollChecklist: (
    clientId: number,
    data: {
      c03_verified_at: string;
      c03_verified_by: string;
      c03_verification_reference: string;
      payroll_company_id?: string;
      payroll_run_board_url?: string;
      notes?: string;
      idempotency_key?: string;
      step_dispositions: Array<{
        operation_task_id: number;
        disposition: 'completed_in_tax' | 'transferred_to_c03';
        owner: string;
        proof: string;
        note?: string;
      }>;
    }
  ) =>
    fetchApi<{ retirement: PayrollChecklistRetirementSummary; idempotent_replay: boolean }>(
      `/api/v1/clients/${clientId}/payroll_checklist_retirement`,
      {
        method: 'POST',
        body: JSON.stringify({ retirement: data }),
      }
    ),

  // Operation Tasks
  updateOperationTask: (taskId: number, data: Partial<{
    status: 'not_started' | 'in_progress' | 'blocked' | 'done';
    assigned_to_id: number | null;
    due_at: string | null;
    notes: string;
    evidence_note: string;
  }>) =>
    fetchApi<{ operation_task: OperationTaskItem }>(`/api/v1/operation_tasks/${taskId}`, {
      method: 'PATCH',
      body: JSON.stringify({ operation_task: data }),
    }),

  completeOperationTask: (taskId: number, evidenceNote?: string) =>
    fetchApi<{ operation_task: OperationTaskItem }>(`/api/v1/operation_tasks/${taskId}/complete`, {
      method: 'POST',
      body: JSON.stringify({ evidence_note: evidenceNote }),
    }),

  reopenOperationTask: (taskId: number) =>
    fetchApi<{ operation_task: OperationTaskItem }>(`/api/v1/operation_tasks/${taskId}/reopen`, {
      method: 'POST',
    }),

  getOperationTasks: (params?: {
    status?: 'not_started' | 'in_progress' | 'blocked' | 'done';
    assigned_to_id?: number;
    client_id?: number;
    due_filter?: 'overdue' | 'today' | 'upcoming';
    include_done?: boolean;
    limit?: number;
    page?: number;
    per_page?: number;
  }) => {
    const searchParams = new URLSearchParams();
    if (params?.status) searchParams.set('status', params.status);
    if (params?.assigned_to_id) searchParams.set('assigned_to_id', params.assigned_to_id.toString());
    if (params?.client_id) searchParams.set('client_id', params.client_id.toString());
    if (params?.due_filter) searchParams.set('due_filter', params.due_filter);
    if (params?.include_done !== undefined) searchParams.set('include_done', params.include_done.toString());
    if (params?.limit) searchParams.set('limit', params.limit.toString());
    if (params?.page) searchParams.set('page', params.page.toString());
    if (params?.per_page) searchParams.set('per_page', params.per_page.toString());
    const query = searchParams.toString();
    return fetchApi<OperationTasksResponse>(`/api/v1/operation_tasks${query ? `?${query}` : ''}`);
  },

  getMyOperationTasks: (params?: {
    status?: 'not_started' | 'in_progress' | 'blocked' | 'done';
    due_filter?: 'overdue' | 'today' | 'upcoming';
    include_done?: boolean;
    limit?: number;
    page?: number;
    per_page?: number;
  }) => {
    const searchParams = new URLSearchParams();
    if (params?.status) searchParams.set('status', params.status);
    if (params?.due_filter) searchParams.set('due_filter', params.due_filter);
    if (params?.include_done !== undefined) searchParams.set('include_done', params.include_done.toString());
    if (params?.limit) searchParams.set('limit', params.limit.toString());
    if (params?.page) searchParams.set('page', params.page.toString());
    if (params?.per_page) searchParams.set('per_page', params.per_page.toString());
    const query = searchParams.toString();
    return fetchApi<OperationTasksResponse>(`/api/v1/operation_tasks/my_tasks${query ? `?${query}` : ''}`);
  },

  // Tax Returns
  getTaxReturns: (params?: {
    page?: number;
    search?: string;
    stage?: string;
    year?: number;
    payment_status?: string;
    filing_status?: string;
    return_type?: string;
    portal_visible?: boolean;
  }) => {
    const searchParams = new URLSearchParams();
    if (params?.page) searchParams.set('page', params.page.toString());
    if (params?.search) searchParams.set('search', params.search);
    if (params?.stage) searchParams.set('stage', params.stage);
    if (params?.year) searchParams.set('year', params.year.toString());
    if (params?.payment_status) searchParams.set('payment_status', params.payment_status);
    if (params?.filing_status) searchParams.set('filing_status', params.filing_status);
    if (params?.return_type) searchParams.set('return_type', params.return_type);
    if (params?.portal_visible !== undefined) searchParams.set('portal_visible', String(params.portal_visible));
    const query = searchParams.toString();
    return fetchApi<TaxReturnsResponse>(`/api/v1/tax_returns${query ? `?${query}` : ''}`);
  },

  getTaxReturn: (id: number) =>
    fetchApi<{ tax_return: TaxReturnDetail }>(`/api/v1/tax_returns/${id}`),

  createTaxReturn: (data: Record<string, unknown>) =>
    fetchApi<{ tax_return: TaxReturnDetail }>('/api/v1/tax_returns', {
      method: 'POST',
      body: JSON.stringify({ tax_return: data }),
    }),

  updateTaxReturn: (id: number, data: Record<string, unknown>) =>
    fetchApi<{ tax_return: TaxReturnSummary }>(`/api/v1/tax_returns/${id}`, {
      method: 'PATCH',
      body: JSON.stringify({ tax_return: data }),
    }),

  assignTaxReturn: (id: number, userId: number) =>
    fetchApi<{ message: string; tax_return: TaxReturnSummary }>(
      `/api/v1/tax_returns/${id}/assign`,
      {
        method: 'POST',
        body: JSON.stringify({ user_id: userId }),
      }
    ),

  // Income Sources (nested under tax returns)
  getIncomeSources: (taxReturnId: number) =>
    fetchApi<{ income_sources: IncomeSource[] }>(`/api/v1/tax_returns/${taxReturnId}/income_sources`),

  createIncomeSource: (taxReturnId: number, data: { source_type: string; payer_name: string; notes?: string }) =>
    fetchApi<{ income_source: IncomeSource }>(`/api/v1/tax_returns/${taxReturnId}/income_sources`, {
      method: 'POST',
      body: JSON.stringify({ income_source: data }),
    }),

  updateIncomeSource: (taxReturnId: number, id: number, data: { source_type?: string; payer_name?: string; notes?: string }) =>
    fetchApi<{ income_source: IncomeSource }>(`/api/v1/tax_returns/${taxReturnId}/income_sources/${id}`, {
      method: 'PATCH',
      body: JSON.stringify({ income_source: data }),
    }),

  deleteIncomeSource: (taxReturnId: number, id: number) =>
    fetchApi<void>(`/api/v1/tax_returns/${taxReturnId}/income_sources/${id}`, {
      method: 'DELETE',
    }),

  // Users (for assignment dropdowns)
  getUsers: (params?: { include_terminated?: boolean }) => {
    const query = params?.include_terminated ? '?include_terminated=true' : '';
    return fetchApi<{ users: UserSummary[] }>(`/api/v1/users${query}`);
  },

  // Admin: Workflow Stages
  getAdminWorkflowStages: () =>
    fetchApi<{ workflow_stages: AdminWorkflowStage[] }>('/api/v1/admin/workflow_stages'),

  createWorkflowStage: (data: { name: string; slug: string; color?: string; notify_client?: boolean }) =>
    fetchApi<{ workflow_stage: AdminWorkflowStage }>('/api/v1/admin/workflow_stages', {
      method: 'POST',
      body: JSON.stringify({ workflow_stage: data }),
    }),

  updateWorkflowStage: (id: number, data: Partial<{ name: string; slug: string; color: string; notify_client: boolean; is_active: boolean }>) =>
    fetchApi<{ workflow_stage: AdminWorkflowStage }>(`/api/v1/admin/workflow_stages/${id}`, {
      method: 'PATCH',
      body: JSON.stringify({ workflow_stage: data }),
    }),

  deleteWorkflowStage: (id: number) =>
    fetchApi<{ message: string }>(`/api/v1/admin/workflow_stages/${id}`, {
      method: 'DELETE',
    }),

  reorderWorkflowStages: (stageIds: number[]) =>
    fetchApi<{ workflow_stages: AdminWorkflowStage[] }>('/api/v1/admin/workflow_stages/reorder', {
      method: 'POST',
      body: JSON.stringify({ stage_ids: stageIds }),
    }),

  // Workflow Events (Activity)
  getWorkflowEvents: (queryString?: string) =>
    fetchApi<WorkflowEventsResponse>(`/api/v1/workflow_events${queryString ? `?${queryString}` : ''}`),

  // Audit Logs
  getAuditLogs: (params?: {
    page?: number;
    per_page?: number;
    auditable_type?: string;
    action_type?: string;
    user_id?: number;
    client_id?: number;
    start_date?: string;
    end_date?: string;
  }) => {
    const searchParams = new URLSearchParams();
    if (params?.page) searchParams.set('page', params.page.toString());
    if (params?.per_page) searchParams.set('per_page', params.per_page.toString());
    if (params?.auditable_type) searchParams.set('auditable_type', params.auditable_type);
    if (params?.action_type) searchParams.set('action_type', params.action_type);
    if (params?.user_id) searchParams.set('user_id', params.user_id.toString());
    if (params?.client_id) searchParams.set('client_id', params.client_id.toString());
    if (params?.start_date) searchParams.set('start_date', params.start_date);
    if (params?.end_date) searchParams.set('end_date', params.end_date);
    const query = searchParams.toString();
    return fetchApi<AuditLogsResponse>(`/api/v1/audit_logs${query ? `?${query}` : ''}`);
  },

  // Admin: User Management
  getAdminUsers: () =>
    fetchApi<{ users: AdminUser[] }>('/api/v1/admin/users'),

  inviteUser: (data: { email: string; first_name: string; last_name?: string; role: 'admin' | 'employee' | 'client'; client_id?: number; identity_mode?: 'legacy' | 'payroll_only' }) =>
    fetchApi<{ user: AdminUser; invitation_email_sent?: boolean }>('/api/v1/admin/users', {
      method: 'POST',
      body: JSON.stringify(data),
    }),

  updateUserRole: (
    id: number,
    role: 'admin' | 'employee' | 'client',
    options?: {
      unlink_payroll_identity?: boolean;
      confirm_payroll_grant_revoked?: boolean;
      transition_to_shared_staff?: boolean;
    }
  ) =>
    fetchApi<{ user: AdminUser }>(`/api/v1/admin/users/${id}`, {
      method: 'PATCH',
      body: JSON.stringify({ role, ...options }),
    }),

  deleteUser: (id: number) =>
    fetchApi<void>(`/api/v1/admin/users/${id}`, {
      method: 'DELETE',
    }),

  terminateUser: (id: number, data: { termination_effective_on?: string; termination_reason?: string }) =>
    fetchApi<{ user: AdminUser }>(`/api/v1/admin/users/${id}/terminate`, {
      method: 'POST',
      body: JSON.stringify(data),
    }),

  reactivateUser: (id: number) =>
    fetchApi<{ user: AdminUser }>(`/api/v1/admin/users/${id}/reactivate`, {
      method: 'POST',
    }),

  resendInvite: (id: number) =>
    fetchApi<{ message: string }>(`/api/v1/admin/users/${id}/resend_invite`, {
      method: 'POST',
    }),

  // Time Tracking
  getTimeEntries: (params?: {
    page?: number;
    per_page?: number;
    date?: string;
    week?: string;
    start_date?: string;
    end_date?: string;
    time_category_id?: number;
    client_id?: number;
    service_type_id?: number;
    service_task_id?: number;
    period_type?: 'month' | 'quarter' | 'year';
    period_start?: string;
    user_id?: number;
    entry_method?: 'clock' | 'manual';
    approval_status?: 'pending' | 'approved' | 'denied' | 'approved_or_standard';
    overtime_status?: 'none' | 'pending' | 'approved' | 'denied';
    exclude_approval_statuses?: string[];
  }) => {
    const searchParams = new URLSearchParams();
    if (params?.page) searchParams.set('page', params.page.toString());
    if (params?.per_page) searchParams.set('per_page', params.per_page.toString());
    if (params?.date) searchParams.set('date', params.date);
    if (params?.week) searchParams.set('week', params.week);
    if (params?.start_date) searchParams.set('start_date', params.start_date);
    if (params?.end_date) searchParams.set('end_date', params.end_date);
    if (params?.time_category_id) searchParams.set('time_category_id', params.time_category_id.toString());
    if (params?.client_id) searchParams.set('client_id', params.client_id.toString());
    if (params?.service_type_id) searchParams.set('service_type_id', params.service_type_id.toString());
    if (params?.service_task_id) searchParams.set('service_task_id', params.service_task_id.toString());
    if (params?.period_type) searchParams.set('period_type', params.period_type);
    if (params?.period_start) searchParams.set('period_start', params.period_start);
    if (params?.user_id) searchParams.set('user_id', params.user_id.toString());
    if (params?.entry_method) searchParams.set('entry_method', params.entry_method);
    if (params?.approval_status) searchParams.set('approval_status', params.approval_status);
    if (params?.overtime_status) searchParams.set('overtime_status', params.overtime_status);
    if (params?.exclude_approval_statuses) {
      params.exclude_approval_statuses.forEach(s => searchParams.append('exclude_approval_statuses[]', s));
    }
    const query = searchParams.toString();
    return fetchApi<TimeEntriesResponse>(`/api/v1/time_entries${query ? `?${query}` : ''}`);
  },

  createTimeEntry: (data: {
    work_date: string;
    /** Omit both times for a day log; its hours are then the sum of work_lines. */
    start_time?: string;
    end_time?: string;
    work_lines?: WorkLineInput[];
    /** Create a day log even if one exists for that day (otherwise 409). */
    additional_day_log?: boolean;
    description?: string;
    time_category_id?: number;
    client_id?: number | null;
    tax_return_id?: number;
    break_minutes?: number | null;
    user_id?: number;
    service_type_id?: number | null;
    service_task_id?: number | null;
    period_type?: 'month' | 'quarter' | 'year' | null;
    period_start?: string | null;
    operation_task_id?: number;
  }) =>
    fetchApi<{ time_entry: TimeEntry }>('/api/v1/time_entries', (() => {
      const { operation_task_id, additional_day_log, ...timeEntryData } = data;
      return {
        method: 'POST',
        body: JSON.stringify({ time_entry: timeEntryData, operation_task_id, ...(additional_day_log ? { additional_day_log: true } : {}) }),
      };
    })()),

  updateTimeEntry: (id: number, data: Partial<{
    work_date: string;
    start_time: string;
    end_time: string;
    description: string;
    time_category_id: number | null;
    client_id: number | null;
    tax_return_id: number | null;
    break_minutes: number | null;
    service_type_id: number | null;
    service_task_id: number | null;
    period_type: 'month' | 'quarter' | 'year' | null;
    period_start: string | null;
    operation_task_id: number;
    breaks: Array<{ id?: number; start_time: string; end_time: string; _destroy?: boolean }>;
    work_lines: WorkLineInput[];
  }>, correctionReason?: string, options: { expectedVersion?: number } = {}) =>
    fetchApi<{ time_entry: TimeEntry }>(`/api/v1/time_entries/${id}`, (() => {
      const { operation_task_id, ...timeEntryData } = data;
      return {
        method: 'PATCH',
        body: JSON.stringify({
          time_entry: timeEntryData,
          operation_task_id,
          correction_reason: correctionReason,
          // Server answers 409 version_conflict if the entry changed since.
          ...(options.expectedVersion !== undefined ? { expected_version: options.expectedVersion } : {}),
        }),
      };
    })()),

  getTimeEntry: (id: number) =>
    fetchApi<{ time_entry: TimeEntry }>(`/api/v1/time_entries/${id}`),

  deleteTimeEntry: (id: number, correctionReason?: string) =>
    fetchApi<void>(`/api/v1/time_entries/${id}`, {
      method: 'DELETE',
      body: JSON.stringify({ correction_reason: correctionReason }),
    }),

  // Time Clock
  clockIn: (userId?: number, adminOverride?: boolean) =>
    fetchApi<{ time_entry: TimeEntry }>('/api/v1/time_entries/clock_in', {
      method: 'POST',
      body: JSON.stringify({
        ...(userId ? { user_id: userId } : {}),
        ...(adminOverride ? { admin_override: true } : {}),
      }),
    }),

  /**
   * Work details that are present (including null) replace the saved values;
   * omitted keys are kept. timeEntryId makes the server reject the request if
   * the active clock-in changed since the form opened.
   */
  clockOut: (correctedEndTime?: string, description?: string, workDetails?: ClockOutWorkDetails, timeEntryId?: number | null, workLines?: WorkLineInput[]) => {
    const details = Object.fromEntries(Object.entries(workDetails || {}).filter(([, value]) => value !== undefined));
    const body = {
      ...(correctedEndTime ? { corrected_end_time: correctedEndTime } : {}),
      ...(description ? { description } : {}),
      ...(timeEntryId ? { time_entry_id: timeEntryId } : {}),
      ...details,
      ...(workLines ? { work_lines: workLines } : {}),
    };
    return fetchApi<{ time_entry: TimeEntry }>('/api/v1/time_entries/clock_out', {
      method: 'POST',
      ...(Object.keys(body).length ? { body: JSON.stringify(body) } : {}),
    });
  },

  startBreak: () =>
    fetchApi<{ time_entry: TimeEntry }>('/api/v1/time_entries/start_break', {
      method: 'POST',
    }),

  endBreak: () =>
    fetchApi<{ time_entry: TimeEntry }>('/api/v1/time_entries/end_break', {
      method: 'POST',
    }),

  getClockStatus: () =>
    fetchApi<ClockStatus>('/api/v1/time_entries/current_status'),

  getPendingApprovals: (params?: PendingApprovalsParams) => {
    const searchParams = new URLSearchParams();
    if (params?.date) searchParams.set('date', params.date);
    if (params?.start_date) searchParams.set('start_date', params.start_date);
    if (params?.end_date) searchParams.set('end_date', params.end_date);
    if (params?.through_date) searchParams.set('through_date', params.through_date);
    if (params?.since_date) searchParams.set('since_date', params.since_date);
    if (params?.user_id) searchParams.set('user_id', params.user_id.toString());
    if (params?.time_category_id) searchParams.set('time_category_id', params.time_category_id.toString());
    if (params?.client_id) searchParams.set('client_id', params.client_id.toString());
    if (params?.service_type_id) searchParams.set('service_type_id', params.service_type_id.toString());
    if (params?.service_task_id) searchParams.set('service_task_id', params.service_task_id.toString());
    if (params?.approval_type) searchParams.set('approval_type', params.approval_type);
    if (params?.entry_method) searchParams.set('entry_method', params.entry_method);
    if (params?.sort) searchParams.set('sort', params.sort);
    if (params?.direction) searchParams.set('direction', params.direction);
    if (params?.page) searchParams.set('page', params.page.toString());
    if (params?.per_page) searchParams.set('per_page', params.per_page.toString());

    const query = searchParams.toString();
    return fetchApi<PendingApprovalsResponse>(`/api/v1/time_entries/pending_approvals${query ? `?${query}` : ''}`);
  },

  approveTimeEntry: (id: number, note?: string) =>
    fetchApi<{ time_entry: TimeEntry }>(`/api/v1/time_entries/${id}/approve`, {
      method: 'POST',
      body: JSON.stringify({ note }),
    }),

  getUnscheduledOnlyApprovals: () =>
    fetchApi<UnscheduledOnlyPreview>('/api/v1/time_entries/unscheduled_only_approvals'),

  approveUnscheduledOnly: (entries: Array<{ id: number; version: number }>) =>
    fetchApi<{
      approved_count: number;
      skipped_count: number;
      /** Edited since the preview. */
      changed_count: number;
      /** No longer qualifies: a locked period, a correction, overtime or missing details. */
      ineligible_count: number;
      approved_entry_ids: number[];
    }>('/api/v1/time_entries/approve_unscheduled_only', {
      method: 'POST',
      body: JSON.stringify({ entries }),
    }),

  getPayPeriods: () => fetchApi<PayPeriods>('/api/v1/work_summary/pay_periods'),

  setUserFlexibleHours: (id: number, flexibleHours: boolean) =>
    fetchApi<{ user: AdminUser }>(`/api/v1/admin/users/${id}`, {
      method: 'PATCH',
      body: JSON.stringify({ flexible_hours: flexibleHours }),
    }),

  bulkApproveTimeEntries: (entryIds: number[], note?: string) =>
    fetchApi<{ time_entries: TimeEntry[]; count: number }>('/api/v1/time_entries/bulk_approve', {
      method: 'POST',
      body: JSON.stringify({ entry_ids: entryIds, ...(note ? { note } : {}) }),
    }),

  denyTimeEntry: (id: number, note?: string) =>
    fetchApi<{ time_entry: TimeEntry }>(`/api/v1/time_entries/${id}/deny`, {
      method: 'POST',
      body: JSON.stringify({ note }),
    }),

  /** Entries left clocked in with an end time (admin). */
  getStuckClockEntries: () =>
    fetchApi<{ time_entries: TimeEntry[] }>('/api/v1/time_entries/stuck_clock_entries'),

  /** Completes a stuck entry with its own end time and sends it to approval. */
  markTimeEntryCompleted: (id: number, expectedVersion?: number) =>
    fetchApi<{ time_entry: TimeEntry }>(`/api/v1/time_entries/${id}/mark_completed`, {
      method: 'POST',
      body: JSON.stringify(expectedVersion === undefined ? {} : { expected_version: expectedVersion }),
    }),

  approveOvertime: (id: number, note?: string) =>
    fetchApi<{ time_entry: TimeEntry }>(`/api/v1/time_entries/${id}/approve_overtime`, {
      method: 'POST',
      body: JSON.stringify({ note }),
    }),

  denyOvertime: (id: number, note?: string) =>
    fetchApi<{ time_entry: TimeEntry }>(`/api/v1/time_entries/${id}/deny_overtime`, {
      method: 'POST',
      body: JSON.stringify({ note }),
    }),

  getWorkSummary: (params: { start_date: string; end_date: string; user_id?: number }) => {
    const searchParams = new URLSearchParams({ start_date: params.start_date, end_date: params.end_date });
    if (params.user_id) searchParams.set('user_id', String(params.user_id));
    return fetchApi<WorkSummaryResponse>(`/api/v1/work_summary?${searchParams.toString()}`);
  },

  downloadWorkSummary: (type: 'csv' | 'pdf', params: { start_date: string; end_date: string; user_id?: number }) => {
    const searchParams = new URLSearchParams({ start_date: params.start_date, end_date: params.end_date });
    if (params.user_id) searchParams.set('user_id', String(params.user_id));
    return fetchDownload(`/api/v1/work_summary/${type}?${searchParams.toString()}`);
  },

  getWorkLineSuggestions: (userId?: number) =>
    fetchApi<{
      recent_clients: ClientPickerOption[];
      descriptions_by_client: Record<string, string[]>;
      work_details_required_from: string | null;
      work_task_required?: boolean;
    }>(`/api/v1/time_entries/work_line_suggestions${userId ? `?user_id=${userId}` : ''}`),

  getUnassignedTime: (params: { start_date?: string; end_date?: string; user_id?: number; issue?: 'client' | 'any'; page?: number }) => {
    const searchParams = new URLSearchParams();
    Object.entries(params).forEach(([key, value]) => {
      if (value !== undefined && value !== null && value !== '') searchParams.set(key, String(value));
    });
    const query = searchParams.toString();
    return fetchApi<UnassignedTimeResponse>(`/api/v1/time_entries/unassigned${query ? `?${query}` : ''}`);
  },

  getWhosWorking: () =>
    fetchApi<{ workers: WorkerStatus[] }>('/api/v1/time_entries/whos_working'),

  getHoursReport: (params: HoursReportParams) => {
    const searchParams = new URLSearchParams();
    Object.entries(params).forEach(([key, value]) => {
      if (value !== undefined && value !== null && value !== '') searchParams.set(key, String(value));
    });
    return fetchApi<HoursReportResponse>(`/api/v1/admin/hours_report?${searchParams.toString()}`);
  },

  downloadHoursReport: (
    type: HoursReportDownloadType,
    params: HoursReportParams,
    acknowledgeDraft: boolean = false
  ) => {
    const searchParams = new URLSearchParams();
    Object.entries(params).forEach(([key, value]) => {
      if (value !== undefined && value !== null && value !== '') searchParams.set(key, String(value));
    });
    if (acknowledgeDraft) searchParams.set('acknowledge_draft', 'true');
    return fetchDownload(`/api/v1/admin/hours_report/${type}?${searchParams.toString()}`);
  },

  getTimeCategories: () =>
    fetchApi<{ time_categories: TimeCategory[] }>('/api/v1/time_categories'),

  getTimePeriodLockStatus: (week: string) =>
    fetchApi<TimePeriodLockStatusResponse>(`/api/v1/time_period_locks?week=${encodeURIComponent(week)}`),

  lockTimePeriod: (week: string, reason?: string) =>
    fetchApi<{ lock: TimePeriodLock; message: string }>('/api/v1/admin/time_period_locks', {
      method: 'POST',
      body: JSON.stringify({ week, reason }),
    }),

  unlockTimePeriod: (id: number) =>
    fetchApi<{ message: string }>(`/api/v1/admin/time_period_locks/${id}`, {
      method: 'DELETE',
    }),

  // Admin: Time Categories
  getAdminTimeCategories: () =>
    fetchApi<{ time_categories: AdminTimeCategory[] }>('/api/v1/admin/time_categories'),

  createTimeCategory: (data: { name: string; description?: string }) =>
    fetchApi<{ time_category: AdminTimeCategory }>('/api/v1/admin/time_categories', {
      method: 'POST',
      body: JSON.stringify({ time_category: data }),
    }),

  updateTimeCategory: (id: number, data: Partial<{ name: string; description: string; is_active: boolean }>) =>
    fetchApi<{ time_category: AdminTimeCategory }>(`/api/v1/admin/time_categories/${id}`, {
      method: 'PATCH',
      body: JSON.stringify({ time_category: data }),
    }),

  deleteTimeCategory: (id: number) =>
    fetchApi<void>(`/api/v1/admin/time_categories/${id}`, {
      method: 'DELETE',
    }),

  // Service Types (for dropdowns)
  getServiceTypes: () =>
    fetchApi<ServiceTypesResponse>('/api/v1/service_types'),

  // Admin: Service Types
  getAdminServiceTypes: () =>
    fetchApi<ServiceTypesResponse>('/api/v1/admin/service_types'),

  createServiceType: (data: { name: string; description?: string; color?: string }) =>
    fetchApi<{ service_type: ServiceType }>('/api/v1/admin/service_types', {
      method: 'POST',
      body: JSON.stringify({ service_type: data }),
    }),

  updateServiceType: (id: number, data: Partial<{ name: string; description: string; color: string; is_active: boolean }>) =>
    fetchApi<{ service_type: ServiceType }>(`/api/v1/admin/service_types/${id}`, {
      method: 'PATCH',
      body: JSON.stringify({ service_type: data }),
    }),

  deleteServiceType: (id: number) =>
    fetchApi<void>(`/api/v1/admin/service_types/${id}`, {
      method: 'DELETE',
    }),

  reorderServiceTypes: (positions: Array<{ id: number; position: number }>) =>
    fetchApi<void>('/api/v1/admin/service_types/reorder', {
      method: 'POST',
      body: JSON.stringify({ positions }),
    }),

  // Admin: Service Tasks
  getServiceTasks: (serviceTypeId: number) =>
    fetchApi<{ tasks: ServiceTask[] }>(`/api/v1/admin/service_types/${serviceTypeId}/tasks`),

  createServiceTask: (serviceTypeId: number, data: { name: string; description?: string }) =>
    fetchApi<{ task: ServiceTask }>(`/api/v1/admin/service_types/${serviceTypeId}/tasks`, {
      method: 'POST',
      body: JSON.stringify({ service_task: data }),
    }),

  updateServiceTask: (serviceTypeId: number, taskId: number, data: Partial<{ name: string; description: string; is_active: boolean }>) =>
    fetchApi<{ task: ServiceTask }>(`/api/v1/admin/service_types/${serviceTypeId}/tasks/${taskId}`, {
      method: 'PATCH',
      body: JSON.stringify({ service_task: data }),
    }),

  deleteServiceTask: (serviceTypeId: number, taskId: number) =>
    fetchApi<void>(`/api/v1/admin/service_types/${serviceTypeId}/tasks/${taskId}`, {
      method: 'DELETE',
    }),

  reorderServiceTasks: (serviceTypeId: number, positions: Array<{ id: number; position: number }>) =>
    fetchApi<void>(`/api/v1/admin/service_types/${serviceTypeId}/tasks/reorder`, {
      method: 'POST',
      body: JSON.stringify({ positions }),
    }),

  // Admin: System Settings
  getSystemSettings: () =>
    fetchApi<Record<string, string>>('/api/v1/admin/settings'),

  updateSystemSettings: (settings: Record<string, string>) =>
    fetchApi<Record<string, string>>('/api/v1/admin/settings', {
      method: 'PUT',
      body: JSON.stringify(settings),
    }),

  // Documents
  getDocuments: (taxReturnId: number) =>
    fetchApi<Document[]>(`/api/v1/tax_returns/${taxReturnId}/documents`),

  presignDocumentUpload: (taxReturnId: number, filename: string, contentType: string, fileSize?: number) =>
    fetchApi<PresignResponse>(`/api/v1/tax_returns/${taxReturnId}/documents/presign`, {
      method: 'POST',
      body: JSON.stringify({ filename, content_type: contentType, file_size: fileSize }),
    }),

  registerDocument: (taxReturnId: number, data: {
    filename: string;
    s3_key: string;
    content_type: string;
    file_size: number;
    document_type?: string;
  }) =>
    fetchApi<{ document: Document }>(`/api/v1/tax_returns/${taxReturnId}/documents`, {
      method: 'POST',
      body: JSON.stringify({ document: data }),
    }),

  getDocumentDownloadUrl: (taxReturnId: number, documentId: number, disposition: DocumentDisposition = 'attachment') =>
    fetchApi<DownloadResponse>(`/api/v1/tax_returns/${taxReturnId}/documents/${documentId}/download?disposition=${disposition}`),

  deleteDocument: (taxReturnId: number, documentId: number) =>
    fetchApi<void>(`/api/v1/tax_returns/${taxReturnId}/documents/${documentId}`, {
      method: 'DELETE',
    }),

  // Employee Scheduling
  getSchedules: (params?: {
    week?: string;
    start_date?: string;
    end_date?: string;
    user_id?: number;
  }) => {
    const searchParams = new URLSearchParams();
    if (params?.week) searchParams.set('week', params.week);
    if (params?.start_date) searchParams.set('start_date', params.start_date);
    if (params?.end_date) searchParams.set('end_date', params.end_date);
    if (params?.user_id) searchParams.set('user_id', params.user_id.toString());
    const query = searchParams.toString();
    return fetchApi<SchedulesResponse>(`/api/v1/schedules${query ? `?${query}` : ''}`);
  },

  getMySchedule: () =>
    fetchApi<{ schedules: Schedule[] }>('/api/v1/schedules/my_schedule'),

  createSchedule: (data: {
    user_id: number;
    work_date: string;
    start_time: string;
    end_time: string;
    notes?: string;
  }) =>
    fetchApi<{ schedule: Schedule }>('/api/v1/schedules', {
      method: 'POST',
      body: JSON.stringify({ schedule: data }),
    }),

  bulkCreateSchedules: (schedules: Array<{
    user_id: number;
    work_date: string;
    start_time: string;
    end_time: string;
    notes?: string;
  }>) =>
    fetchApi<{ schedules: Schedule[] }>('/api/v1/schedules/bulk_create', {
      method: 'POST',
      body: JSON.stringify({ schedules }),
    }),

  updateSchedule: (id: number, data: Partial<{
    user_id: number;
    work_date: string;
    start_time: string;
    end_time: string;
    notes: string;
  }>) =>
    fetchApi<{ schedule: Schedule }>(`/api/v1/schedules/${id}`, {
      method: 'PATCH',
      body: JSON.stringify({ schedule: data }),
    }),

  deleteSchedule: (id: number) =>
    fetchApi<void>(`/api/v1/schedules/${id}`, {
      method: 'DELETE',
    }),

  clearWeekSchedules: (week: string, userId?: number) => {
    const searchParams = new URLSearchParams();
    searchParams.set('week', week);
    if (userId) searchParams.set('user_id', userId.toString());
    return fetchApi<{ message: string }>(`/api/v1/schedules/clear_week?${searchParams.toString()}`, {
      method: 'DELETE',
    });
  },

  // Schedule Time Presets (for schedule form)
  getScheduleTimePresets: () =>
    fetchApi<ScheduleTimePresetsResponse>('/api/v1/schedule_time_presets'),

  // Schedule Time Presets Admin (CRUD)
  getAdminScheduleTimePresets: () =>
    fetchApi<ScheduleTimePresetsResponse>('/api/v1/admin/schedule_time_presets'),

  createScheduleTimePreset: (data: { label: string; start_time: string; end_time: string }) =>
    fetchApi<{ preset: ScheduleTimePreset }>('/api/v1/admin/schedule_time_presets', {
      method: 'POST',
      body: JSON.stringify({ preset: data }),
    }),

  updateScheduleTimePreset: (id: number, data: Partial<{ label: string; start_time: string; end_time: string; position: number; active: boolean }>) =>
    fetchApi<{ preset: ScheduleTimePreset }>(`/api/v1/admin/schedule_time_presets/${id}`, {
      method: 'PATCH',
      body: JSON.stringify({ preset: data }),
    }),

  deleteScheduleTimePreset: (id: number) =>
    fetchApi<void>(`/api/v1/admin/schedule_time_presets/${id}`, {
      method: 'DELETE',
    }),

  reorderScheduleTimePresets: (positions: Array<{ id: number; position: number }>) =>
    fetchApi<{ success: boolean }>('/api/v1/admin/schedule_time_presets/reorder', {
      method: 'POST',
      body: JSON.stringify({ positions }),
    }),

  // ── Portal (Client-facing) ──

  portalDashboard: () =>
    fetchApi<PortalDashboardResponse>('/api/v1/portal/dashboard'),

  portalTaxReturns: () =>
    fetchApi<{ tax_returns: PortalTaxReturnSummary[] }>('/api/v1/portal/tax_returns'),

  portalTaxReturn: (id: number) =>
    fetchApi<{ tax_return: PortalTaxReturnDetail }>(`/api/v1/portal/tax_returns/${id}`),

  portalDocuments: (taxReturnId: number) =>
    fetchApi<{ documents: PortalDocument[] }>(`/api/v1/portal/tax_returns/${taxReturnId}/documents`),

  portalPresignDocument: (taxReturnId: number, data: { filename: string; content_type: string; file_size: number }) =>
    fetchApi<{ upload_url: string; s3_key: string }>(`/api/v1/portal/tax_returns/${taxReturnId}/documents/presign`, {
      method: 'POST',
      body: JSON.stringify(data),
    }),

  portalCreateDocument: (taxReturnId: number, data: { filename: string; s3_key: string; content_type: string; file_size: number; document_type: string }) =>
    fetchApi<{ document: PortalDocument }>(`/api/v1/portal/tax_returns/${taxReturnId}/documents`, {
      method: 'POST',
      body: JSON.stringify({ document: data }),
    }),

  portalGetDocumentDownloadUrl: (taxReturnId: number, documentId: number, disposition: DocumentDisposition = 'attachment') =>
    fetchApi<{ download_url: string; expires_in: number }>(`/api/v1/portal/tax_returns/${taxReturnId}/documents/${documentId}/download?disposition=${disposition}`),

  portalGetSettings: () =>
    fetchApi<{ notification_preference: string }>('/api/v1/portal/settings'),

  portalUpdateSettings: (data: { notification_preference: string }) =>
    fetchApi<{ notification_preference: string }>('/api/v1/portal/settings', {
      method: 'PATCH',
      body: JSON.stringify({ setting: data }),
    }),

  // Admin: Invite client to portal
  inviteClientToPortal: (clientId: number, email?: string, firstName?: string, lastName?: string) =>
    fetchApi<{ user: { id: number; email: string; role: string; client_id: number | null }; invitation_email_sent: boolean }>('/api/v1/admin/users', {
      method: 'POST',
      body: JSON.stringify({ role: 'client', client_id: clientId, email, first_name: firstName, last_name: lastName }),
    }),

  // ── Daily Tasks ──

  getDailyTasks: (params?: {
    task_date?: string;
    status?: string;
    assigned_to_id?: number;
    client_id?: number;
    priority?: string;
    include_done?: boolean;
  }) => {
    const searchParams = new URLSearchParams();
    if (params?.task_date) searchParams.set('task_date', params.task_date);
    if (params?.status) searchParams.set('status', params.status);
    if (params?.assigned_to_id) searchParams.set('assigned_to_id', params.assigned_to_id.toString());
    if (params?.client_id) searchParams.set('client_id', params.client_id.toString());
    if (params?.priority) searchParams.set('priority', params.priority);
    if (params?.include_done) searchParams.set('include_done', 'true');
    const query = searchParams.toString();
    return fetchApi<DailyTasksResponse>(`/api/v1/daily_tasks${query ? `?${query}` : ''}`);
  },

  getMyDailyTasks: (params?: { task_date?: string; include_done?: boolean }) => {
    const searchParams = new URLSearchParams();
    if (params?.task_date) searchParams.set('task_date', params.task_date);
    if (params?.include_done) searchParams.set('include_done', 'true');
    const query = searchParams.toString();
    return fetchApi<DailyTasksResponse>(`/api/v1/daily_tasks/my_tasks${query ? `?${query}` : ''}`);
  },

  getDailyTask: (id: number) =>
    fetchApi<{ daily_task: DailyTask }>(`/api/v1/daily_tasks/${id}`),

  createDailyTask: (data: {
    title: string;
    task_date: string;
    status?: string;
    priority?: string;
    form_service?: string;
    comments?: string;
    due_date?: string;
    client_id?: number | null;
    tax_return_id?: number | null;
    service_type_id?: number | null;
    assigned_to_id?: number | null;
    reviewed_by_id?: number | null;
  }) =>
    fetchApi<{ daily_task: DailyTask }>('/api/v1/daily_tasks', {
      method: 'POST',
      body: JSON.stringify({ daily_task: data }),
    }),

  updateDailyTask: (id: number, data: Partial<{
    title: string;
    task_date: string;
    status: string;
    priority: string;
    form_service: string;
    comments: string;
    due_date: string | null;
    client_id: number | null;
    tax_return_id: number | null;
    service_type_id: number | null;
    assigned_to_id: number | null;
    reviewed_by_id: number | null;
  }>) =>
    fetchApi<{ daily_task: DailyTask }>(`/api/v1/daily_tasks/${id}`, {
      method: 'PATCH',
      body: JSON.stringify({ daily_task: data }),
    }),

  deleteDailyTask: (id: number) =>
    fetchApi<void>(`/api/v1/daily_tasks/${id}`, {
      method: 'DELETE',
    }),

  completeDailyTask: (id: number) =>
    fetchApi<{ daily_task: DailyTask }>(`/api/v1/daily_tasks/${id}/complete`, {
      method: 'POST',
    }),

  reopenDailyTask: (id: number) =>
    fetchApi<{ daily_task: DailyTask }>(`/api/v1/daily_tasks/${id}/reopen`, {
      method: 'POST',
    }),

  reorderDailyTasks: (positions: Array<{ id: number; position: number }>) =>
    fetchApi<{ success: boolean }>('/api/v1/daily_tasks/reorder', {
      method: 'POST',
      body: JSON.stringify({ positions }),
    }),

  bulkCreateDailyTasks: (tasks: Array<{
    title: string;
    task_date: string;
    status?: string;
    priority?: string;
    form_service?: string;
    comments?: string;
    assigned_to_id?: number | null;
  }>) =>
    fetchApi<DailyTasksResponse>('/api/v1/daily_tasks/bulk_create', {
      method: 'POST',
      body: JSON.stringify({ daily_tasks: tasks }),
    }),

  copyDailyTasksToDate: (sourceDate: string, targetDate: string, includeDone?: boolean) =>
    fetchApi<DailyTasksResponse & { copied_count: number }>('/api/v1/daily_tasks/copy_to_date', {
      method: 'POST',
      body: JSON.stringify({ source_date: sourceDate, target_date: targetDate, include_done: includeDone ? 'true' : 'false' }),
    }),

  previewDailyTaskImport: (file: File) => {
    const formData = new FormData();
    formData.append('file', file);
    return fetchApiMultipart<{ rows: ImportPreviewRow[]; row_count: number; sheet_name: string | null }>('/api/v1/daily_tasks/preview_import', formData);
  },

  importDailyTasks: (taskDate: string, rows: ImportPreviewRow[]) =>
    fetchApi<DailyTasksResponse & { imported_count: number }>('/api/v1/daily_tasks/import_spreadsheet', {
      method: 'POST',
      body: JSON.stringify({ task_date: taskDate, rows }),
    }),
};
