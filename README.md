# Pioneers of Science School

An Arabic, right-to-left school website with a public information landing page and a student portal backed by Supabase. The browser application is built with native HTML, CSS, and JavaScript modules; it has no checked-in framework, package manifest, or build step.

> **Implementation status:** The front end, SQL migrations, and Supabase Edge Functions are present in the repository. A live Supabase deployment and end-to-end authentication/data access have not been verified.

## Contents

- [Overview](#overview)
- [Features and boundaries](#features-and-boundaries)
- [Architecture](#architecture)
- [Technology](#technology)
- [Run locally](#run-locally)
- [Configure Supabase](#configure-supabase)
- [Tests](#tests)
- [Repository map](#repository-map)
- [Security and limitations](#security-and-limitations)
- [Project documentation](#project-documentation)

## Overview

The project presents the school and its learning stages, then provides an authenticated student space for personal enrollment information and school records. Student data is requested through authenticated Supabase RPC functions rather than direct browser queries to the student and finance tables.

The repository also contains a broader school-information schema and server-side staff/student account-management functions. It does **not** contain a visible staff administration application that consumes those management endpoints.

## Features and boundaries

| Area | What the repository implements | Verification boundary |
| --- | --- | --- |
| Public site | Arabic school information, stages, portal overview, FAQ, and contact links | Implemented in the static front end; no browser automation is included |
| Student sign-in | Student number and password form; `student-login` Edge Function resolves the student account and returns an Auth session | Source is present; live Supabase sign-in is unverified |
| Student portal | Summary, profile, attendance, fees, timetable, and an educational-links page; published report cards support original PDF preview/download and server-converted DOCX preview/download | Report-card RPC and UI are implemented; live authorization, conversion fidelity, and PDF rendering require a deployed private converter and authenticated testing; educational links currently map to an empty list |
| Session behavior | Restore a saved session, confirm linked student identity, navigate by portal page, and sign out | Source is present; browser/Auth integration is unverified |
| Student portrait | Optional private photo retrieval through a short-lived signed Storage URL, with local artwork fallbacks | Source and static checks are present; live Storage behavior is unverified |
| Management APIs | Edge Functions for staff user administration and student app access/account issuance | Server-side code exists; no consuming management UI is present in this repository |

There is no separate parent sign-in experience. Notifications, badges, transport, and other school modules found in the database schema are not presented as implemented browser features.

## Architecture

```mermaid
flowchart LR
    Browser["Static browser app<br/>HTML / CSS / JavaScript modules"]
    Login["student-login<br/>Supabase Edge Function"]
    Auth["Supabase Auth"]
    RPC["Authenticated RPCs<br/>student_portal_session<br/>student_portal_data"]
    Results["Published report-card RPC<br/>student_portal_report_cards"]
    DB[("PostgreSQL<br/>student and school records")]
    Identity["student_portal_identity RPC"]
    Avatar["student-avatar<br/>Supabase Edge Function"]
    Converter["student-report-card-pdf<br/>Supabase Edge Function"]
    DOCX["Private authenticated<br/>DOCX-to-PDF converter"]
    Storage[("Private photos bucket")]
    Attachments[("Private attachments bucket")]

    Browser -->|"student number + password"| Login
    Login -->|"resolve account and sign in"| Auth
    Login -->|"session tokens"| Browser
    Browser -->|"authenticated RPC calls"| RPC
    Browser -->|"fresh report-card listing"| Results
    RPC --> DB
    Results --> DB
    Browser -->|"bearer session"| Avatar
    Avatar --> Identity
    Identity --> DB
    Avatar -->|"signed URL"| Storage
    Avatar -->|"short-lived image URL"| Browser
    Browser -->|"authenticated attachment ID only"| Converter
    Converter -->|"identity-bound RPC + Storage RLS"| Results
    Converter -->|"current published DOCX"| Attachments
    Converter -->|"server-only authenticated conversion"| DOCX
    DOCX -->|"PDF, no-store"| Converter
    Converter -->|"PDF Blob"| Browser
```

The browser calls the student login, avatar, and report-card PDF functions, plus the `student_portal_session`, `student_portal_data`, and `student_portal_identity` RPCs. Server-side functions use Supabase configuration supplied to their runtime. The `service_role` key must never be placed in browser configuration.

## Technology

- **Browser:** HTML5, CSS, JavaScript ES modules, responsive layouts, RTL presentation, and reduced-motion styles. Published PDF sheets are previewed/downloaded directly; DOCX sheets are converted server-side to PDF and previewed/downloaded as PDF.
- **Data and identity:** Supabase Auth, PostgreSQL, Row Level Security (RLS), PostgREST RPCs, and private Supabase Storage.
- **Server functions:** TypeScript/Deno Edge Functions importing `@supabase/supabase-js` from `esm.sh`.
- **External browser assets:** Lucide icons from unpkg and the Tajawal font from Google Fonts.
- **Tests:** Node.js built-in test runner (`node:test`); no package manager manifest or build configuration is present.

## Run locally

From the repository root, start a static server:

```powershell
python -m http.server 8000
```

Open <http://localhost:8000>. The public site can render without a configured Supabase client; authenticated portal functions require a working Supabase project and the corresponding server functions.

## Configure Supabase

The repository contains SQL migrations through `016_report_card_publication.sql` in [`supabase/migrations/`](supabase/migrations/) and configuration for six Edge Functions in [`supabase/config.toml`](supabase/config.toml). The deployed database must have the compatible report-card publication contract (`015` and `016`) before publishing report cards; migrations are managed by the database owner.

1. Install and authenticate the Supabase CLI, then link a project and apply the migrations:

   ```powershell
   supabase link --project-ref <PROJECT_REF>
   supabase db push
   ```

   Confirm the shared project has the `result_publications` table and the identity-bound `student_portal_report_cards()` RPC before releasing report cards. The administration workflow must publish/revoke through its existing contract; the Pioneer School portal never creates or changes publication state.

2. DOCX conversion requires a private DOCX-to-PDF service compatible with Gotenberg's LibreOffice endpoint (`POST /forms/libreoffice/convert`, multipart field `files`, PDF response). The Supabase Edge Function authenticates the student, resolves the attachment from `student_portal_report_cards()`, retrieves it through the student's Storage RLS, and calls the converter without exposing the source path to the browser. Configure the full HTTPS converter route and a server-only authorization value:

   ```powershell
   supabase secrets set --project-ref <PROJECT_REF> DOCX_CONVERTER_URL=https://<private-converter-gateway>/forms/libreoffice/convert DOCX_CONVERTER_AUTHORIZATION="Bearer <gateway-token>"
   supabase functions deploy student-report-card-pdf
   ```

   Host the converter yourself or use an already-approved private service. Gotenberg itself does not provide API-key authentication; place it behind an HTTPS gateway that enforces the configured authorization header, and do not expose an unauthenticated converter. Configure the converter and gateway not to retain, cache, or log document bodies. The Edge Function does not cache converted PDFs, leaves the original DOCX in Storage unchanged, and returns conversion results with `no-store`. PDF originals bypass conversion. No paid vendor, new database table, or browser-side document-conversion library is included.

3. Set the project URL and public anon/publishable key in [`js/supabase-config.js`](js/supabase-config.js). Those browser values are public; never put a `service_role` key in this file.
4. For server functions, provide `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY` only where already required by existing administrative functions, and `CORS_ALLOWED_ORIGINS` as server-side secrets. `DOCX_CONVERTER_URL` and `DOCX_CONVERTER_AUTHORIZATION` are required for DOCX conversion and must remain server-side. The checked-in [`.env.example`](.env.example) contains placeholders, not working credentials. Keep any local `.env` out of version control.
5. The deployed Pages origin `https://pioneers-school.pages.dev` is allowed by the browser-facing Edge Functions. Include it in `CORS_ALLOWED_ORIGINS` (along with any custom production domains) and deploy the student and username authentication functions:

   ```powershell
   supabase secrets set --project-ref <PROJECT_REF> CORS_ALLOWED_ORIGINS=https://pioneers-school.pages.dev
   supabase functions deploy student-login
   supabase functions deploy username-auth
   supabase functions deploy student-avatar
   ```

   `student-app-access` and `admin-user-management` are additional server APIs. Deploy and expose them only as needed by an authorized client; no such client UI is included here.

6. Create and enable student accounts through an authorized management workflow. The Auth user must be linked to the corresponding `student_app_accounts` row and eligible student record.

For local Edge Function serving, create a local `.env` from the placeholders, supply valid test-project values, and run:

```powershell
supabase functions serve --env-file .env
```

Do not serve the repository root as a public static directory if it contains a populated `.env`.

## Tests

Run the repository's test file with Node.js:

```powershell
node --test tests\student-portal-data.test.mjs
```

The suite covers result publication filtering, revoked-result exclusion, mark preservation, safe filenames, A4 print CSS, authentication contracts, and timetable behavior. One pre-existing profile-portrait CSS assertion currently fails: it expects `max-height: 100%`, while the rule in `css/student-portal.css` is `120%`. Tests do not establish that real user sign-in, publication/revocation, or browser PDF output works against deployed services.

## Repository map

| Path | Responsibility |
| --- | --- |
| [`index.html`](index.html) | Arabic RTL document shell and browser entry point |
| [`js/app.js`](js/app.js) | Public landing page, login/session flow, portal rendering, and navigation |
| [`js/student-portal-data.mjs`](js/student-portal-data.mjs) | Portal response normalization and timetable-grid construction |
| [`js/supabase-client.js`](js/supabase-client.js) and [`js/supabase-config.js`](js/supabase-config.js) | Browser client loading and public project settings |
| [`css/`](css/) and [`assets/`](assets/) | Visual system, responsive styles, icons, school logo, and illustrations |
| [`supabase/migrations/`](supabase/migrations/) | PostgreSQL schema, functions, triggers, RLS, seed data, Storage policies, and portal projection |
| [`supabase/functions/`](supabase/functions/) | Student login/avatar and management Edge Functions |
| [`tests/student-portal-data.test.mjs`](tests/student-portal-data.test.mjs) | Node-based mapping and static contract tests |
| [`docs/`](docs/) | Requirements and project evidence documents |

## Security and limitations

- Student portal RPCs resolve the student from the authenticated identity and do not accept a browser-supplied student ID. Published result RPCs derive the student through `app.current_student_portal_id()`, return only published approved/closed results, and are refreshed before listing, preview, and PDF print. The browser does not persist the full result payload in portal state; preview/download requests are re-authorized server-side, so revocation blocks subsequent requests.
- The student profile projection includes sensitive personal fields. Confirm which fields the student should be able to see and minimize the projection to the school’s approved data policy before production use.
- Migrations include broad school-system tables and RLS policies. Review tenant scoping, file access, administrative authorization, and all grants against the actual deployment before exposing the backend.
- Sign-in throttling, CORS settings, and server-side key handling are implemented in source, but have not been tested against a deployed environment. CORS is not an authorization boundary.
- There is no verified production URL, deployment record, live integration test, or documented service-level target in this repository.
- External font/icon/CDN requests require network access. The project does not include an automated browser, accessibility, or cross-browser test suite.

## Project documentation

- [Software Requirements Specification](docs/SRS.md)
- [Project Profile and CV Evidence](docs/PROJECT_PROFILE.md)
