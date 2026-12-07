# Deployment Guide (Netlify + Render + Neon)

A guide for deploying React frontends to Netlify, Rails backends to Render, and PostgreSQL databases to Neon.

---

## Table of Contents
1. [Architecture Overview](#1-architecture-overview)
2. [Prerequisites](#2-prerequisites)
3. [Neon Database Setup](#3-neon-database-setup)
4. [Render Backend Setup](#4-render-backend-setup)
5. [Netlify Frontend Setup](#5-netlify-frontend-setup)
6. [Custom Domain Configuration](#6-custom-domain-configuration)
7. [Environment Variables Reference](#7-environment-variables-reference)
8. [Post-Deployment Checklist](#8-post-deployment-checklist)
9. [Common Issues & Solutions](#9-common-issues--solutions)
10. [Cost Overview](#10-cost-overview)

---

## 1. Architecture Overview

```
┌─────────────────┐     ┌─────────────────┐     ┌─────────────────┐
│     Netlify     │     │     Render      │     │      Neon       │
│   (Frontend)    │────▶│   (Backend)     │────▶│   (Database)    │
│   React/Vite    │     │   Rails API     │     │   PostgreSQL    │
└─────────────────┘     └─────────────────┘     └─────────────────┘
        │                       │                       │
   yourapp.com           api.yourapp.com          *.neon.tech
   (or Netlify URL)      (or Render URL)      (connection string)
```

### Why This Stack?

| Service | Purpose | Free Tier | Paid |
|---------|---------|-----------|------|
| **Netlify** | Frontend hosting, CDN, auto-deploy | 100 GB bandwidth/month | $19/mo |
| **Render** | Backend hosting, auto-deploy | 750 hours/month (sleeps after 15min) | $7/mo |
| **Neon** | Serverless PostgreSQL | 0.5 GB storage, 190 hours compute/month | $19/mo |

### Alternatives

| Component | Alternative | Notes |
|-----------|-------------|-------|
| Netlify | Vercel, Cloudflare Pages | Similar features, Vercel has better Next.js support |
| Render | Railway, Fly.io, Heroku | Railway = simpler, Fly.io = more control |
| Neon | Supabase, PlanetScale, Railway Postgres | Supabase = more features, PlanetScale = MySQL |

---

## 2. Prerequisites

### Required Accounts
- [ ] GitHub account (for auto-deploy)
- [ ] Netlify account ([netlify.com](https://netlify.com))
- [ ] Render account ([render.com](https://render.com))
- [ ] Neon account ([neon.tech](https://neon.tech))

### Project Requirements
- [ ] Code pushed to GitHub repository
- [ ] Frontend and backend in separate directories (or separate repos)
- [ ] Rails configured for PostgreSQL
- [ ] `.gitignore` properly configured (no `.env`, `node_modules`, etc.)

### Local Testing
Before deploying, verify everything works locally:
```bash
# Backend
cd backend
bundle install
rails db:create db:migrate db:seed
rails server

# Frontend (new terminal)
cd frontend
npm install
npm run dev
```

---

## 3. Neon Database Setup

### 3.1 Create Project

1. Go to [neon.tech](https://neon.tech) and sign in
2. Click **Create Project**
3. Configure:
   - **Project name**: `myapp-production`
   - **Postgres version**: Latest (15 or 16)
   - **Region**: Choose closest to your users (or Render region)
   
   | Region | Best For |
   |--------|----------|
   | US East (Ohio) | US East Coast users |
   | US West (Oregon) | US West Coast users |
   | EU (Frankfurt) | European users |
   | Asia Pacific (Singapore) | Asia/Pacific users |

4. Click **Create Project**

### 3.2 Get Connection String

After creation, you'll see the connection details:

```
postgresql://username:password@ep-xxx-yyy.region.aws.neon.tech/neondb?sslmode=require
```

**Copy this string** - you'll need it for Render.

### 3.3 Create Production Database

By default, Neon creates a database called `neondb`. You can rename it or create a new one:

1. Go to **Databases** in the sidebar
2. Click **New Database**
3. Name it (e.g., `myapp_production`)
4. Update your connection string to use the new database name

### 3.4 Configure Pooled Connection (Recommended)

For better performance with Rails, use connection pooling:

1. Go to **Connection Details**
2. Toggle **Pooled connection**
3. Copy the pooled connection string (uses port 5432 instead of direct)

```
# Direct (for migrations)
postgresql://user:pass@ep-xxx.neon.tech/myapp_production?sslmode=require

# Pooled (for app - better performance)
postgresql://user:pass@ep-xxx.neon.tech:5432/myapp_production?sslmode=require
```

### 3.5 Rails database.yml Configuration

```yaml
# config/database.yml
production:
  primary: &primary_production
    adapter: postgresql
    encoding: unicode
    pool: <%= ENV.fetch("RAILS_MAX_THREADS") { 5 } %>
    url: <%= ENV["DATABASE_URL"] %>
```

---

## 4. Render Backend Setup

### 4.1 Create Web Service

1. Go to [render.com](https://render.com) and sign in
2. Click **New +** → **Web Service**
3. Connect your GitHub repository
4. Select the repository

### 4.2 Configure Build Settings

| Setting | Value | Notes |
|---------|-------|-------|
| **Name** | `myapp-api` | Will be part of URL |
| **Region** | Same as Neon | Reduces latency |
| **Branch** | `main` | Or your production branch |
| **Root Directory** | `backend` | If monorepo, otherwise leave blank |
| **Runtime** | Ruby | Auto-detected usually |
| **Build Command** | `bundle install && bundle exec rails db:migrate` | See below |
| **Start Command** | `bundle exec rails server -b 0.0.0.0 -p $PORT` | Required format |

### 4.3 Build Command Options

**Basic (recommended):**
```bash
bundle install && bundle exec rails db:migrate
```

**With asset precompilation (if needed):**
```bash
bundle install && bundle exec rails assets:precompile && bundle exec rails db:migrate
```

**With seed data (first deploy only):**
```bash
bundle install && bundle exec rails db:migrate db:seed
```

### 4.4 Environment Variables

Click **Advanced** → **Add Environment Variable**:

| Variable | Value | Notes |
|----------|-------|-------|
| `DATABASE_URL` | `postgresql://...@neon.tech/...` | From Neon |
| `RAILS_ENV` | `production` | Required |
| `RAILS_MASTER_KEY` | Your key from `config/master.key` | Required for credentials |
| `SECRET_KEY_BASE` | Generate with `rails secret` | Or use master.key |
| `FRONTEND_URL` | `https://yourapp.netlify.app` | For CORS |
| `CLERK_JWKS_URL` | `https://.../.well-known/jwks.json` | If using Clerk |
| `CLERK_ISSUER` | `https://your-app.clerk.accounts.dev` | Required if `CLERK_JWKS_URL` uses a custom path or query string that cannot derive the Tax token issuer |
| `PAYROLL_SHARED_STAFF_LOGIN_ENABLED` | `false` (enable after frontend) | Feature flag for Payroll shared staff entrance. See [Shared Staff Entrance Rollout Order](#57-shared-staff-entrance-rollout-order). |
| `PAYROLL_API_BASE_URL` | `https://your-payroll-api.example.com` | HTTPS base URL of the Cornerstone Payroll API |
| `PAYROLL_CLERK_ISSUER` | `https://your-payroll-app.clerk.accounts.dev` | Distinct Payroll Clerk issuer URL (must differ from `CLERK_ISSUER`) |
| `PAYROLL_STAFF_ALLOWED_ORIGINS` | `https://your-tax-frontend.example.com` | Comma-separated allowed Tax frontend origins for shared staff access |
| `TAX_STAFF_AUTH_SHARED_SECRET` | 32+ byte secret | Shared secret sent in `X-Shared-Secret` to Payroll staff verification endpoint |
| `PAYROLL_APP_URL` | `https://your-payroll-app.example.com` | Web address of Cornerstone Payroll. Notice Response links employer payroll notices to `/app/agency-notices` there. |
| `PAYROLL_NOTICE_ROUTING_ENABLED` | `false` (default) | Set to `true` only after an authorized staff account has opened Payroll Agency Notices. The cue also hides whenever the page doesn't answer. Set back to `false` to roll back. |
| `RESEND_API_KEY` | `re_...` | If using Resend |
| `MAILER_FROM_EMAIL` | `noreply@yourdomain.com` | If using Resend |
| `AWS_ACCESS_KEY_ID` | `AKIA...` | If using S3 |
| `AWS_SECRET_ACCESS_KEY` | `...` | If using S3 |
| `AWS_S3_BUCKET` | `myapp-documents` | If using S3 |
| `AWS_REGION` | `us-east-1` | If using S3 |

### 4.5 Instance Type

| Type | RAM | CPU | Cost | Notes |
|------|-----|-----|------|-------|
| **Free** | 512 MB | Shared | $0 | Sleeps after 15min inactivity |
| **Starter** | 512 MB | 0.5 | $7/mo | Always on, recommended |
| **Standard** | 2 GB | 1 | $25/mo | For higher traffic |

⚠️ **Free tier note**: Service "spins down" after 15 minutes of inactivity. First request after sleep takes 30-60 seconds.

### 4.6 Create Service

Click **Create Web Service** and wait for the first deploy.

### 4.7 Verify Deployment

Once deployed, test the health endpoint:
```bash
curl https://myapp-api.onrender.com/up
# Should return 200 OK
```

---

## 5. Netlify Frontend Setup

### 5.1 Prepare Frontend

Before deploying, ensure these files exist:

**`frontend/public/_redirects`** (critical for SPA routing):
```
# SEO files - serve directly
/robots.txt    /robots.txt    200
/sitemap.xml   /sitemap.xml   200

# SPA fallback - all other routes go to index.html
/*    /index.html   200
```

Without this file, direct navigation to routes like `/admin` will 404.

### 5.2 Create Site

1. Go to [netlify.com](https://netlify.com) and sign in
2. Click **Add new site** → **Import an existing project**
3. Connect GitHub and select your repository

### 5.3 Configure Build Settings

| Setting | Value | Notes |
|---------|-------|-------|
| **Branch to deploy** | `main` | Or your production branch |
| **Base directory** | `frontend` | If monorepo, otherwise leave blank |
| **Build command** | `npm run build` | Standard Vite build |
| **Publish directory** | `frontend/dist` | Vite output directory |

### 5.4 Environment Variables

Go to **Site settings** → **Environment variables**:

| Variable | Value | Notes |
|----------|-------|-------|
| `VITE_API_URL` | `https://myapp-api.onrender.com` | Your Render URL |
| `VITE_CLERK_PUBLISHABLE_KEY` | `pk_live_...` | **Required.** Production staff and client routes fail closed without it. |
| `VITE_STAFF_SHARED_LOGIN_ENABLED` | `false` (enable before backend) | Feature flag for Payroll shared staff entrance on `/staff` and `/admin`. |
| `VITE_PAYROLL_CLERK_PUBLISHABLE_KEY` | `pk_live_...` | Required when `VITE_STAFF_SHARED_LOGIN_ENABLED=true`. |
| `VITE_PUBLIC_POSTHOG_KEY` | `phc_...` | If using PostHog |
| `VITE_PUBLIC_POSTHOG_HOST` | `https://us.i.posthog.com` | If using PostHog |

### 5.5 Deploy

Click **Deploy site**. Netlify will:
1. Clone your repo
2. Run `npm install`
3. Run `npm run build`
4. Deploy to CDN

### 5.6 Verify Deployment

1. Visit your Netlify URL (e.g., `myapp.netlify.app`)
2. Navigate to different routes (e.g., `/about`, `/admin`)
3. Refresh on those routes - should NOT 404
4. Check browser console for API errors
5. Verify Clerk sign-in and role enforcement on both `/admin` and `/portal`
6. As a negative check in a non-production preview, build once without `VITE_CLERK_PUBLISHABLE_KEY`: public routes must remain available and protected routes must show the configuration error without rendering protected content

### 5.7 Shared Staff Entrance Rollout Order

To prevent redirect loops for fenced staff accounts, always toggle the frontend and backend shared-login flags in the following order (the custom domain alias used in production is described under [Production hosting](#production-hosting-staff-entrance-on-a-custom-domain-alias) at the end of this section):

- **Rollout (enabling):**
  1. Ensure `VITE_PAYROLL_CLERK_PUBLISHABLE_KEY` and all backend `PAYROLL_*` / `TAX_STAFF_AUTH_SHARED_SECRET` variables are configured, and confirm `CLERK_ISSUER` resolves (explicitly set or derivable from `CLERK_JWKS_URL`).
  2. Complete the **Payroll side** prerequisites before enabling the frontend flag:
     - `TAX_STAFF_ALLOWED_ORIGINS` on Payroll includes the Tax **staff** origin (`https://tax.shimizu-technology.com` in production, the host that serves `/staff/*` and `/admin/*`) and `TAX_STAFF_ENTRANCE_URL=https://tax.shimizu-technology.com/staff/sign-in` is set on Payroll.
     - If Payroll's Clerk instance has `subdomain_allowlist_enabled: true`, verify `tax.shimizu-technology.com` is included in `allowed_subdomains` (otherwise Clerk FAPI returns `403 subdomain_not_allowed`).
     - Matching `TAX_STAFF_AUTH_SHARED_SECRET` is set on both Payroll and Tax.
     - Organization `tax_staff_shared_login_enabled` is enabled via the audited Payroll settings endpoint.
     - An active `TaxStaffAccessGrant` exists for each authorized staff user.
  3. **Link pre-existing legacy Tax staff accounts** before enabling either flag (pre-existing staff retain their legacy Tax `clerk_id` for rollback and do not auto-bind through `payroll_only_*` first-time binding):
     - Confirm each target staff member's `TAX_USER_ID`, `PAYROLL_USER_ID`, `PAYROLL_GRANT_ID`, `PAYROLL_CLERK_ID`, and `EXPECTED_TAX_ROLE` against Payroll's active grant data.
     - Run the audited rake task on Tax Render with `DRY_RUN=true` first and review the output:
       ```bash
       ACTOR_USER_ID=<admin_tax_user_id> TAX_USER_ID=<tax_id> PAYROLL_USER_ID=<payroll_id> \
         PAYROLL_GRANT_ID=<grant_id> PAYROLL_CLERK_ID=<payroll_clerk_id> \
         EXPECTED_TAX_ROLE=<admin|employee> DRY_RUN=true \
         bundle exec rake tax_staff:link_legacy_identity
       ```
     - Re-run once without `DRY_RUN` for each named legacy staff member (the task is idempotent on exact matches, refuses role/ID/issuer conflicts, keeps the legacy `clerk_id` intact, and records an `AuditLog` entry).
  4. Set `VITE_STAFF_SHARED_LOGIN_ENABLED=true` on Netlify (together with the split-origin variables under [Production hosting](#production-hosting-staff-entrance-on-a-custom-domain-alias) when using the custom domain alias; set the `VITE_*` origin variables for the **Production context only** so deploy previews never jump to production hosts) and finish deploying the frontend **before** enabling the backend flag.
  5. Set `PAYROLL_SHARED_STAFF_LOGIN_ENABLED=true` on Render and deploy the backend.
  - _Transition window:_ while Netlify's flag is on and Render's is still off (about 60 seconds, keep it short), `cors.rb` drops the staff origin, so staff-host browser calls see a CORS network error / `auth_verification_failed` instead of a JSON `403`, with zero redirect loops.
- **Rollback (disabling):**
  1. Set `PAYROLL_SHARED_STAFF_LOGIN_ENABLED=false` on Render first so legacy Tax staff tokens are accepted again. Keep `PAYROLL_CLERK_ISSUER` set during rollback so Payroll-issuer tokens deterministically receive `403 shared_staff_login_disabled` (with `Cache-Control: no-store`) rather than `401 invalid_issuer`.
  2. Set `VITE_STAFF_SHARED_LOGIN_ENABLED=false` on Netlify and redeploy the frontend. **Keep `VITE_STAFF_SHARED_LOGIN_ORIGIN` and `VITE_TAX_CLIENT_ORIGIN` set** (Production context) until the `tax.shimizu-technology.com` domain alias is removed from Netlify: both origins are required for the staff host to send visitors back to the client host.
  - _Transition window:_ the same short (about 60 second) window applies in reverse (Render off, Netlify still on): staff-host calls fail with a CORS network error / `auth_verification_failed` rather than a JSON `403`, with zero redirect loops.
- **Rollback Rehearsal Checklist (staging & pre-cutover):**
  - **Staff bookmarks:**
    - With `VITE_STAFF_SHARED_LOGIN_ENABLED=true`, verify bookmarked `/admin/*` URLs (including query strings and hashes, e.g. `/admin/time?date=2026-12-06#active`) route unauthenticated or fenced legacy sessions to `/staff/sign-in?return_to=<encoded path>`, reject invalid/external/`/portal/*` `return_to` values back to `/admin`, and return to the exact validated destination after Payroll Clerk + MFA sign-in.
    - After toggling `VITE_STAFF_SHARED_LOGIN_ENABLED=false`, verify bookmarks to `/staff` and `/staff/sign-in?return_to=/admin/time` redirect cleanly to the validated `/admin/*` destination (or `/admin`) with no redirect loop or dead screen.
  - **Split-origin flows (custom domain alias):**
    - Flag on: a `https://cornerstone-accounting.tax/admin/time?x=1#y` bookmark lands on `https://tax.shimizu-technology.com/staff/sign-in?return_to=...`, `/` and `/portal` on the staff host move to the client host, and **Back to Website** / the logo in the admin shell go straight to `https://cornerstone-accounting.tax/` (no `/` -> `/staff/sign-in` bounce).
    - Flag off: every path on `https://tax.shimizu-technology.com` moves to the same path on `https://cornerstone-accounting.tax` (`/staff*` to the validated `/admin/*` destination) with no redirect loop, and the client host is untouched.
    - Fenced legacy session: **Sign Out** on the `legacy_staff_auth_fenced` screen clears the Tax Clerk session and lands on the staff host sign-in; if only one of the two origin variables is set, the app behaves as if split origins were off (no redirects).
    - An `http://` origin variable on an `https://` page is ignored (Netlify upgrades http to https, so honoring it would loop).
  - **Legacy fence & live Tax clock completion:**
    - With `PAYROLL_SHARED_STAFF_LOGIN_ENABLED=true`, confirm migrated staff legacy Tax JWTs return `403 legacy_staff_auth_fenced` (`Cache-Control: no-store`) across `/api/v1/auth/me`, `/api/v1/admin/*`, and all practice clock/time-entry/approval endpoints, while signing in via Payroll shared staff lets the worker see and clock out of an open pre-migration Tax `TimeEntry` (and lets an admin review/approve it) under the same `user_id`.
    - After toggling `PAYROLL_SHARED_STAFF_LOGIN_ENABLED=false`, confirm Payroll-issuer tokens immediately fail closed with `403 shared_staff_login_disabled` (`Cache-Control: no-store`), migrated legacy staff retain their original Tax `clerk_id` and re-enter via verified legacy `ClerkAuth.verify` (invalid tokens `401`, terminated accounts `403`, non-pending email rebinding denied), and can finish open Tax clock sessions and permitted reviews.
  - **Client continuity:**
    - Verify active Tax client sessions, existing client `clerk_id` bindings, and freshly invited pending client activations continue working on `/portal/*` uninterrupted across both rollout and rollback, while staying blocked from `/admin/*` and staff APIs.
- **Rollback & Identity Restoration for `payroll_only_*` Accounts:**
  - Pre-existing migrated staff retain their original Cornerstone Tax `clerk_id` and resume signing in on the legacy Tax Clerk instance automatically once `PAYROLL_SHARED_STAFF_LOGIN_ENABLED=false`.
  - Accounts whose `clerk_id` starts with `payroll_only_` — both **first-time Tax-only staff** invited while shared login was enabled and **promoted `client -> staff` users** whose prior Tax client `clerk_id` was replaced during `transition_to_shared_staff` — have **no** legacy Cornerstone Tax Clerk identity. They will not be able to sign in while shared staff login is disabled unless an administrator restores a legacy Tax identity.
  - **Admin recovery procedure during a prolonged rollback:**
    1. Identify affected accounts in Rails console:
       ```ruby
       User.where("clerk_id LIKE 'payroll_only_%'").pluck(:id, :email, :role, :payroll_clerk_id, :payroll_grant_id)
       ```
    2. **To grant temporary legacy Tax staff access during rollback:**
       - Inside an audited Rails console transaction, assign a fresh legacy pending sentinel (`clerk_id: User.generate_pending_clerk_id`) while clearing active Payroll link columns (`payroll_clerk_id`, `payroll_issuer`, `payroll_user_id`, `payroll_grant_id`, `shared_staff_login_migrated_at`) — preserving `payroll_grant_id` in `unlinked_payroll_grant_ids` and `payroll_user_id` in `last_unlinked_payroll_user_id` if revoking the Payroll grant — and write an `AuditLog` entry.
       - Resend the invitation from **Admin → Users** (with `PAYROLL_SHARED_STAFF_LOGIN_ENABLED=false`) so the staff member creates/binds a legacy Cornerstone Tax Clerk login by email.
       - When re-enabling shared staff login later, first restore a `payroll_only_` sentinel inside an audited Rails console transaction (`user.update!(clerk_id: User.generate_payroll_only_clerk_id)`) and write an `AuditLog` entry recording the prior legacy `clerk_id` and operator reason. Only after the account holds a `payroll_only_` identity, issue a fresh Payroll Tax staff grant pointing to their `Tax User ID` so first-time Payroll sign-in can bind the account (issuing a fresh grant alone does not bind an account whose `clerk_id` is a legacy Tax ID).
    3. **To restore a promoted `client -> staff` user back to client portal access during rollback:**
       - First revoke their Cornerstone Tax staff grant in Cornerstone Payroll.
       - Inside an audited Rails console transaction, clear all active Payroll identity columns (appending any `payroll_grant_id` to `unlinked_payroll_grant_ids` and recording `last_unlinked_payroll_user_id`), restore `client_id` to their `Client` record, set `role: "client"`, reset `clerk_id: User.generate_pending_clerk_id` (or their previously recorded legacy Tax client `clerk_id` if verified from `AuditLog`/Clerk), and write an `AuditLog` entry.
       - Resend their client portal invitation from **Admin → Users** so they can sign in at `/portal`.

#### Production hosting: staff entrance on a custom domain alias

Clerk Production validates a publishable key against the page's root domain. Payroll's Clerk instance (`clerk.shimizu-technology.com`, root domain `shimizu-technology.com`) cannot mount on `cornerstone-accounting.tax`, and Tax's Clerk instance (`clerk.cornerstone-accounting.tax`) must stay exactly as it is so active and newly invited Tax clients are never disrupted. In production the shared staff routes (`/staff/*`, `/admin/*`) are therefore served from an alias of the **existing** Tax Netlify site under Payroll's root domain, while `cornerstone-accounting.tax` stays the public and client-portal host.

| Host | Serves | Clerk instance |
| --- | --- | --- |
| `https://cornerstone-accounting.tax` (client origin) | public site, `/portal/*` | Tax (`clerk.cornerstone-accounting.tax`), unchanged |
| `https://tax.shimizu-technology.com` (staff origin) | `/staff/*`, `/admin/*` | Payroll (`clerk.shimizu-technology.com`) |

- **DNS:** `CNAME tax.shimizu-technology.com` pointing at the Tax Netlify site's Netlify domain.
- **Netlify:** add `tax.shimizu-technology.com` as a domain alias on the existing Tax site (no second site) and let it provision TLS.
- **Clerk (Payroll Production):** if Allowed Subdomains is enabled, confirm `tax.shimizu-technology.com` is permitted. Make no change to `clerk.cornerstone-accounting.tax` or Tax's Clerk instance.
- **Netlify env (Tax)** (**Production context only**, so deploy previews never redirect to production hosts): `VITE_PAYROLL_CLERK_PUBLISHABLE_KEY`, `VITE_STAFF_SHARED_LOGIN_ORIGIN=https://tax.shimizu-technology.com`, `VITE_TAX_CLIENT_ORIGIN=https://cornerstone-accounting.tax`, and `VITE_STAFF_SHARED_LOGIN_ENABLED=true` (the flag that turns everything on).
- **Render env (Tax API):** `PAYROLL_STAFF_ALLOWED_ORIGINS=https://tax.shimizu-technology.com` (comma-separated for several). It does double duty: it is the origin allow-list for Payroll staff verification **and** adds those origins to the Tax API CORS allow-list (with credentials), next to `FRONTEND_URL`. Invalid, blank, wildcard, non-HTTP(S) and path-bearing entries are ignored. Staff/admin email links (shared staff invitations, admin document-upload notices) use the first staff origin; client invitations and portal links stay on `FRONTEND_URL`.
- **Everything is gated on the existing flags.** With `VITE_STAFF_SHARED_LOGIN_ENABLED` / `PAYROLL_SHARED_STAFF_LOGIN_ENABLED` off, the new origin variables do nothing on the client host and the API CORS allow-list stays exactly `FRONTEND_URL`, even if the variables are pre-staged.
- **Frontend behavior** (before any Clerk provider mounts, so a publishable key never loads on the wrong host; split-origin mode needs BOTH `VITE_STAFF_SHARED_LOGIN_ORIGIN` and `VITE_TAX_CLIENT_ORIGIN` valid and distinct, and `http:` origins are ignored on an `https:` page):
  - Flag on: `/staff/*` and `/admin/*` on the client host move to the staff host (`/staff/sign-in?return_to=...`, preserving a validated path, query and hash). `/` on the staff host goes to `/staff/sign-in`; `/portal/*` and other public routes on the staff host move to the client host.
  - Flag off (rollback): any request on the staff host moves back to the same path on the client host (`/staff*` resolves to the validated `return_to` destination, or the one saved for a queryless sign-in step such as `/staff/sign-in/factor-two`, default `/admin`). In this flag-off state nothing redirects on the client host (with the flag on, `/staff/*` and `/admin/*` there move to the staff host, as above), so there are no redirect loops either way.
  - Unset, partial (only one of the two set), invalid, or equal origins: no redirects and no behavior change (same-origin dev/test).

---

## 6. Custom Domain Configuration

### 6.1 Domain Options

| Setup | Domains | Notes |
|-------|---------|-------|
| **Simple** | `yourapp.com` (frontend), `api.yourapp.com` (backend) | Most common |
| **Single** | `yourapp.com`, API at `/api/*` | Requires proxy setup |
| **Subdomains** | `app.yourapp.com`, `api.yourapp.com` | Clear separation |

### 6.2 Netlify Custom Domain

1. Go to **Domain settings** → **Add custom domain**
2. Enter your domain (e.g., `yourapp.com`)
3. Add DNS records:

**Option A: Netlify DNS (recommended)**
- Point your domain's nameservers to Netlify
- Netlify manages all DNS

**Option B: External DNS**
Add these records to your DNS provider:

| Type | Name | Value |
|------|------|-------|
| A | `@` | `75.2.60.5` |
| CNAME | `www` | `yoursite.netlify.app` |

### 6.3 Render Custom Domain

1. Go to your web service → **Settings** → **Custom Domains**
2. Click **Add Custom Domain**
3. Enter subdomain (e.g., `api.yourapp.com`)
4. Add DNS record:

| Type | Name | Value |
|------|------|-------|
| CNAME | `api` | `yourapp-api.onrender.com` |

### 6.4 SSL Certificates

Both Netlify and Render automatically provision SSL certificates via Let's Encrypt. Just wait a few minutes after adding the domain.

### 6.5 Update Environment Variables

After setting up custom domains, update:

**Render:**
```
FRONTEND_URL=https://yourapp.com
```

**Netlify:**
```
VITE_API_URL=https://api.yourapp.com
```

---

## 7. Environment Variables Reference

### Backend (Render)

```bash
# Required
DATABASE_URL=postgresql://user:pass@ep-xxx.neon.tech/myapp_production?sslmode=require
RAILS_ENV=production
RAILS_MASTER_KEY=abc123...  # From config/master.key
SECRET_KEY_BASE=xyz789...   # Or use RAILS_MASTER_KEY

# CORS
FRONTEND_URL=https://yourapp.com

# Authentication (Clerk)
CLERK_JWKS_URL=https://clerk.yourapp.com/.well-known/jwks.json

# Email (Resend)
RESEND_API_KEY=re_...
MAILER_FROM_EMAIL=noreply@yourapp.com

# File Storage (S3)
AWS_ACCESS_KEY_ID=AKIA...
AWS_SECRET_ACCESS_KEY=...
AWS_S3_BUCKET=yourapp-documents
AWS_REGION=us-east-1

# Optional
RAILS_LOG_LEVEL=info
RAILS_MAX_THREADS=5
```

### Frontend (Netlify)

```bash
# Required
VITE_API_URL=https://api.yourapp.com

# Authentication (Clerk)
VITE_CLERK_PUBLISHABLE_KEY=pk_live_...

# Analytics (PostHog)
VITE_PUBLIC_POSTHOG_KEY=phc_...
VITE_PUBLIC_POSTHOG_HOST=https://us.i.posthog.com
```

### Getting RAILS_MASTER_KEY

```bash
# In your backend directory
cat config/master.key
# Copy this value to Render
```

If `master.key` doesn't exist:
```bash
rails credentials:edit
# This creates the file
```

### Generating SECRET_KEY_BASE

```bash
rails secret
# Copy the output
```

---

## 8. Post-Deployment Checklist

### Immediately After Deploy

```
□ Health check endpoint works (/up or /health)
□ Frontend loads without console errors
□ API requests work (check Network tab)
□ Authentication works (sign in/out)
□ Database connected (create a test record)
□ CORS working (no CORS errors in console)
```

### First User Setup

```
□ First user signs up and becomes admin
□ Admin can access protected routes
□ Invite system works (if applicable)
```

### Full Functionality Check

```
□ All CRUD operations work
□ File uploads work (if using S3)
□ Email sending works (if using Resend)
□ All pages render correctly
□ Mobile responsive
□ PWA installable (if applicable)
```

### Monitoring

```
□ Set up error tracking (Sentry, etc.)
□ Set up uptime monitoring (Better Uptime, etc.)
□ Check Render logs for errors
□ Check Neon metrics for performance
```

---

## 9. Common Issues & Solutions

### Frontend Issues

#### 404 on page refresh
**Cause**: SPA routing not configured  
**Fix**: Add `_redirects` file to `public/` folder:
```
/*    /index.html   200
```

#### API requests fail with CORS error
**Cause**: Backend CORS not configured for frontend URL  
**Fix**: Update `FRONTEND_URL` env var on Render, redeploy

```ruby
# config/initializers/cors.rb
Rails.application.config.middleware.insert_before 0, Rack::Cors do
  allow do
    origins ENV.fetch("FRONTEND_URL", "http://localhost:5173")
    resource "*",
      headers: :any,
      methods: [:get, :post, :put, :patch, :delete, :options, :head],
      credentials: true
  end
end
```

#### Environment variables not working
**Cause**: Vite requires `VITE_` prefix  
**Fix**: Rename variables:
```bash
# Wrong
API_URL=https://...

# Correct
VITE_API_URL=https://...
```

### Backend Issues

#### "Relation does not exist" error
**Cause**: Migrations haven't run  
**Fix**: 
1. Check Render build logs
2. Verify build command includes `db:migrate`
3. Try manual deploy with: `bundle exec rails db:migrate`

#### App sleeps and first request times out
**Cause**: Free tier sleeps after 15min  
**Fix**: 
1. Upgrade to Starter ($7/mo)
2. Or set up a cron to ping your health endpoint every 10 minutes

#### "PG::ConnectionBad" or database errors
**Cause**: Wrong DATABASE_URL or Neon sleeping  
**Fix**:
1. Verify DATABASE_URL is correct
2. Check Neon dashboard - project might be paused
3. Enable "Always on" in Neon settings

#### Rails master key / credentials error
**Cause**: Missing RAILS_MASTER_KEY  
**Fix**: 
1. Get key: `cat config/master.key`
2. Add to Render env vars as `RAILS_MASTER_KEY`

### Database Issues

#### Neon connection limit exceeded
**Cause**: Too many connections from app  
**Fix**: 
1. Use pooled connection string
2. Reduce `RAILS_MAX_THREADS`
3. Enable connection pooling in database.yml

#### "SSL required" error
**Cause**: Neon requires SSL  
**Fix**: Ensure `?sslmode=require` is in DATABASE_URL

### Deployment Issues

#### Build fails with "out of memory"
**Cause**: Starter instance too small for build  
**Fix**: 
1. Temporarily upgrade during deploy
2. Optimize build (remove unused gems)

#### Deploy succeeds but app crashes
**Cause**: Missing env vars or config  
**Fix**: 
1. Check Render logs
2. Verify all required env vars are set
3. Test locally with production env

---

## 10. Cost Overview

### Free Tier Limitations

| Service | Free Limit | What Happens |
|---------|------------|--------------|
| **Netlify** | 100 GB bandwidth | Site goes offline |
| **Render** | 750 hours/month, sleeps | 30-60s cold start |
| **Neon** | 0.5 GB storage, 190 compute hours | DB pauses |

### Recommended Paid Setup

| Service | Plan | Monthly Cost | Notes |
|---------|------|-------------|-------|
| Netlify | Pro | $19 | 1 TB bandwidth, team features |
| Render | Starter | $7 | Always on, no sleep |
| Neon | Launch | $19 | 10 GB storage, always on |
| **Total** | | **$45/mo** | Production-ready |

### Budget Setup (Minimum Viable)

| Service | Plan | Monthly Cost | Notes |
|---------|------|-------------|-------|
| Netlify | Free | $0 | 100 GB bandwidth |
| Render | Starter | $7 | Worth it to avoid sleep |
| Neon | Free | $0 | Pauses when idle |
| **Total** | | **$7/mo** | Basic production |

### Scaling Costs

As traffic grows:

| Traffic Level | Netlify | Render | Neon | Total |
|---------------|---------|--------|------|-------|
| 1K users/mo | Free | $7 | Free | $7 |
| 10K users/mo | Free | $7 | $19 | $26 |
| 50K users/mo | $19 | $25 | $19 | $63 |
| 100K+ users/mo | $19 | $85+ | $69+ | $173+ |

---

## Quick Start Checklist

### 1. Database (Neon) - 5 minutes
```
□ Create Neon account
□ Create project
□ Copy DATABASE_URL
□ Note: Use pooled connection for production
```

### 2. Backend (Render) - 10 minutes
```
□ Create Render account
□ Connect GitHub
□ Create Web Service
□ Set root directory (if monorepo)
□ Set build command: bundle install && bundle exec rails db:migrate
□ Set start command: bundle exec rails server -b 0.0.0.0 -p $PORT
□ Add environment variables:
  - DATABASE_URL
  - RAILS_ENV=production
  - RAILS_MASTER_KEY
  - FRONTEND_URL
  - (other service keys)
□ Deploy and test /up endpoint
```

### 3. Frontend (Netlify) - 5 minutes
```
□ Create _redirects file in public/
□ Create Netlify account
□ Connect GitHub
□ Set base directory (if monorepo)
□ Set build command: npm run build
□ Set publish directory: dist
□ Add environment variables:
  - VITE_API_URL (Render URL)
  - (other VITE_ vars)
□ Deploy and test
```

### 4. Custom Domain (Optional) - 15 minutes
```
□ Add domain to Netlify
□ Add subdomain to Render (api.yourapp.com)
□ Configure DNS records
□ Wait for SSL provisioning
□ Update FRONTEND_URL on Render
□ Update VITE_API_URL on Netlify
□ Redeploy both
```

---

## Useful Commands

### Check Render Logs
```bash
# In Render dashboard: Logs tab
# Or use Render CLI:
render logs --service myapp-api
```

### Run Rails Console on Render
```bash
# Go to Render dashboard → Shell tab
bundle exec rails console
```

### Run Migrations Manually
```bash
# In Render Shell
bundle exec rails db:migrate
```

### Check Database Connection
```bash
# In Render Shell
bundle exec rails runner "puts ActiveRecord::Base.connection.execute('SELECT 1')"
```

---

*Last updated: January 2026*
