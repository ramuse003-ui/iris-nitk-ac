# IRIS — backend setup

Everything below uses the **existing** Supabase project `hjxlnupdwlqvxlglmhlj`.
Do not create a new project. Do not put the secret / `service_role` key in any file.

What is already true in your dashboard and should not be changed:

- Email confirmation is **off**; email/password sign-in is **on**.
- Your admin auth user already exists in **Authentication → Users**.
- New tables are not auto-granted to the API roles; RLS is on for new tables.

The files added by this change:

| File | Purpose |
| --- | --- |
| `config.js` | Public project URL + publishable key + synthetic-email domain |
| `supabase/migrations/20261208000000_iris_backend.sql` | Tables, triggers, RLS, grants, storage policies, Realtime |
| `supabase/functions/delete-account/index.ts` | Deletes the auth user, profile, courses and photo |
| `index.html` | App now reads/writes Supabase only |
| `admin.html` | Separate admin login + approvals (not linked from the app) |
| `vendor/supabase-js-2.119.2.min.js` | Vendored client library (pinned, cacheable) |
| `sw.js` | Caches the shell only; never Supabase traffic |

---

## 1. Run the SQL migration

**Option A — SQL editor (simplest).** Open **SQL Editor**, paste the entire contents of
`supabase/migrations/20261208000000_iris_backend.sql`, and run it once. It is wrapped in a
transaction and is safe to re-run (policies/triggers are dropped and recreated).

**Option B — CLI.**

```bash
npx supabase login
npx supabase link --project-ref hjxlnupdwlqvxlglmhlj
npx supabase db push
```

The migration creates:

- `public.profiles` and `public.courses` with checks and unique roll numbers.
- A **private** `avatars` Storage bucket (5 MB, JPEG/PNG/WebP only).
- RLS on both tables plus storage policies.
- `is_admin()`, `my_status()`, `replace_my_courses(jsonb)` security-definer helpers.
- Triggers that force new profiles to `pending`, and stop non-admins from changing
  `status`, `is_admin`, `roll`, `photo_path`, `id` (and course ownership).
- **No removes**: `anon` gets no table grants; `authenticated` gets only the privileges the app uses.
- Realtime on `profiles`.

## 2. Mark your admin user as admin (run once)

Replace the email with the one on your existing admin auth user. This is the **single statement**
that promotes it. Run it in the SQL editor (not through the API):

```sql
insert into public.profiles (id,name,roll,registration_number,degree,branch,year,semester,category,gender,blood_group,father_name,date_of_birth,nationality,religion,phone,parent_phone,email,hostel,room,credits,cgpa,photo_path,status,is_admin)
select u.id,'IRIS Admin','admin','admin','Administration','IRIS',1,1,'General','Other','O+','—','2000-01-01','Indian','—','—','—',u.email,'—','—',0,0,null,'approved',true
from auth.users u where u.email = 'ramuse003@gmail.com'
on conflict (id) do update set is_admin = true, status = 'approved';
```

Check it worked:

```sql
select p.id, p.email, p.roll, p.is_admin, p.status from public.profiles p where p.is_admin;
```

If the insert selects zero rows, the email does not match any auth user:

```sql
select id, email from auth.users;
```

The SQL editor runs as the database owner, so the "force pending / non-admin" trigger does not
apply to this statement. That is intentional: only the dashboard can create the first admin.

## 3. Deploy the Edge Function

```bash
npx supabase login
npx supabase link --project-ref hjxlnupdwlqvxlglmhlj
npx supabase functions deploy delete-account
```

No secrets need to be set. The function uses the built-in `SUPABASE_URL`,
`SUPABASE_ANON_KEY` and `SUPABASE_SERVICE_ROLE_KEY` that Supabase injects into every function,
and verifies the caller's JWT before deleting anything. Keep **Verify JWT** enabled (the default).
Only set a secret if you change that design; then the command would be:

```bash
npx supabase secrets set NAME=value
```

## 4. Dashboard settings to turn on

**Authentication → Providers → Email**

- Keep **Enable email provider** on and **Confirm email** off.
- **Minimum password length: 8**.
- Turn on the password requirements: **lowercase**, **uppercase**, **number**
  (leave “symbols” optional — the app only guarantees length 8 client-side, and Supabase
  will reject anything weaker with a readable error).

**Authentication → Rate Limits** (enable/lower these; all are off or very high by default)

- Email sign-ups: about **30 per hour**.
- Sign-in / token verifications: about **60 per hour per IP** for this app.
- Token refreshes: about **150 per 5 minutes per IP**.
- Keep the “alternate”/anonymous sign-in features disabled — the app never uses them.

**Authentication → Sessions**

- Refresh token rotation: **on**.
- Refresh token reuse interval: **10 seconds** (default).
- Set a time-box if you want; the app refreshes automatically and has no log-out for users.

**Storage**

- The migration creates `avatars` as **private**. Confirm it shows “Private”.
- Do not make it public: the app reads photos through short-lived signed URLs.

**Realtime**

- The migration adds `profiles` to the `supabase_realtime` publication. Leave Realtime enabled.

## 5. Publish

Commit and push (Netlify auto-deploys), then hard-reload once. The service worker cache name is
bumped to `iris-v16`; the new worker replaces the old one on the next load. The worker deliberately
never intercepts `manifest.webmanifest`, `sw.js`, the PNG icons, `/download/` or `/.well-known/`,
so an old cached copy can never be handed to Chrome's install check and an APK download always
hits the network.

The repo now contains a Netlify `_headers` file. It makes Netlify serve `manifest.webmanifest` as
`application/manifest+json` instead of `application/octet-stream`, and keeps `index.html` and
`sw.js` from being cached. Verify it after the deploy:

```
curl -sI https://<your-site>/manifest.webmanifest | grep -i content-type
# expected: content-type: application/manifest+json; charset=utf-8
curl -sI https://<your-site>/download/IRIS.apk | grep -iE "content-type|content-disposition"
# expected: application/vnd.android.package-archive
# expected: attachment; filename="IRIS.apk"
curl -sI https://<your-site>/.well-known/assetlinks.json | grep -iE "HTTP/|content-type"
# expected: 200, application/json, no location header
```

`admin.html` is reachable at `https://<your-site>/admin.html`. It is deliberately not linked
from the app, is not in the install flow, and has its own sign-in. Bookmark it; do not share it.

## About the synthetic auth email

Roll numbers are mapped to `<lowercase-roll>@iris-app.example.com` inside `config.js`
(`authEmailDomain`). `example.com` is reserved for documentation and Supabase Auth accepts it.
The user's real email is stored as a normal profile field and is never used to sign in.

If sign-up ever returns an “invalid email” error for the synthetic address:

1. Change `authEmailDomain` in `config.js` to another domain, e.g. `iris-app.example.org`.
2. Redeploy.
3. Nothing else changes, because no email is ever sent while Confirm email is off.

Do this **before** real users register: the domain is part of each account's auth identity.

## Account deletion notes

- The app's “Delete my account” re-checks the password, then calls `delete-account`.
- `admin.html` calls the same function with `{ "user_id": "..." }`; the function independently
  verifies the caller's `is_admin` with the service role.
- The function removes the photo folder, deletes the auth user, and the profile + courses cascade.
- If a registration fails halfway (e.g. duplicate roll), the app calls the same function to clean
  up the half-created account before showing the error.
