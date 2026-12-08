# IRIS — test checklist

Run after the migration, the admin bootstrap statement, the Edge Function deploy and a Netlify deploy.
Use two accounts: **A** (admin) and **B** (a normal user). Use two browsers or a normal + private window.

## 0. Preconditions

- [ ] `SETUP.md` steps 1–5 are done; the admin profile row exists with `is_admin = true`.
- [ ] `admin.html` loads at `/admin.html` and is **not** linked from `index.html`.
- [ ] The site is opened over HTTPS (or `localhost`).

## 1. Install prompt gate

On Android, remove any existing IRIS shortcut first (see “Test on a phone” at the end of this file).

- [ ] Open the site in a normal **Android Chrome** tab: only the install screen is visible (no login,
      no register, no nav), and Chrome does **not** show its own mini-infobar.
- [ ] An **Install** button appears; tapping it opens Chrome’s install sheet. After installing, the
      screen reads “Installed. Open IRIS from your home screen.”
- [ ] If the install event never arrives, after ~4 s the screen says “Tap the browser menu (three dots),
      then Install app” and warns **not** to use “Add to home screen”.
- [ ] Chrome’s ⋮ menu says **Install app** (not “Add to home screen”).
- [ ] Open in **iPhone Safari**: only the “Share → Add to Home Screen” steps are shown.
- [ ] Open inside WhatsApp/Instagram: the screen asks to open the link in Chrome/Safari.
- [ ] Open on desktop: a “use your phone” message is shown (no app content).
- [ ] After installing, launch from the Home Screen: the gate is skipped and the app opens normally.
- [ ] Open `http://localhost:...`: the gate is skipped (development exempt).
- [ ] `admin.html` never shows the install gate.
- [ ] DevTools → Application → Manifest: no installability errors, and the manifest Content-Type is
      `application/manifest+json`.

## 2. Registration → pending → approval

- [ ] Register **B** with all fields, a photo and exactly 5 courses. Missing fields / 4 or 6 courses /
      short password / bad email each show an error and do not create an account.
- [ ] A duplicate roll number is refused with “That roll number is already registered.”
- [ ] After registering, a full-screen **Waiting for admin approval** screen appears, with the roll
      number, no nav and **no log out**.
- [ ] In `admin.html`, B appears under **Pending** with full details, photo and courses.
- [ ] Approve B: the waiting screen changes to the dashboard within ~5 seconds without a reload.
- [ ] Reject a third account C: C is signed out and lands on the **Log in** page with the rejection
      message, without a reload. Reloading stays on the Log in page (no session is kept).
- [ ] Reload the pending screen: the status is still correct (read from the server).

## 3. No log out + persistent session

- [ ] Sign in as B with roll + password. Reload the page several times: still signed in.
- [ ] Close the browser completely and reopen the installed app: still signed in.
- [ ] Go to **More**: there is no “Log out” control anywhere in the app.
- [ ] `admin.html` **does** have “Sign out”, and signing out there does not affect B.

## 4. Edit data (everything except photo and roll)

- [ ] Profile → **Edit** opens a pre-filled form in the registration style.
- [ ] Roll number and photo are not editable (roll shown disabled, photo explained).
- [ ] Clearing any required field blocks the save; bad email / CGPA / attendance blocks the save.
- [ ] Changing exactly 5 courses and their attendance saves successfully.
- [ ] After saving, Profile/Home update immediately (name, branch, hostel, credits, CGPA, courses).
- [ ] Reload: the values persist (server is the source of truth).
- [ ] Edit on a second device signed in as B: the first device updates via Realtime within seconds.
- [ ] In `admin.html`, B’s row shows the edited details.

## 5. Delete account and data

- [ ] More → **Delete my account** → wrong password: rejected, nothing deleted.
- [ ] Correct password: account is deleted, app returns to the **Register** screen.
- [ ] B’s row is gone from `admin.html`; B’s photo is gone from Storage → `avatars/<uid>/`.
- [ ] Signing in again with B’s roll/password fails.
- [ ] Register B again with the same roll: succeeds (no orphaned auth user).
- [ ] In `admin.html`, delete a user via the Delete button: row disappears and that account is
      signed out on its device and returned to Register.
- [ ] The Edge Function refuses a non-admin caller sending `{ "user_id": "<someone else>" }` (403).

## 6. Security (second non-admin account B)

Open DevTools as B and use the browser console (the session is already loaded):

```js
// 1. Cannot read other users' profiles
const { data } = await sb.from('profiles').select('*');
// expect: only B's own row (or an empty array when B is pending/rejected)

// 2. Cannot change protected columns
await sb.from('profiles').update({ status:'approved', is_admin:true, roll:'hacked', photo_path:'x/y.jpg' }).eq('id', '<B uid>').select();
// expect: success, but the values are still B's originals (trigger rewrites them)

// 3. Cannot promote self through another table/URL — there is only profiles; same result.
```

- [ ] B cannot see any other profile, course row, photo or admin list.
- [ ] B cannot approve/reject anyone: `update profiles ... eq('id', '<other>')` affects 0 rows.
- [ ] B cannot delete rows directly: `delete()` is not granted to `authenticated`.
- [ ] `anon` (signed out) cannot select `profiles` or `courses`:
      `curl "https://<ref>.supabase.co/rest/v1/profiles?select=*" -H "apikey: <publishable>"` returns
      a permission error / empty result, never data.
- [ ] The `avatars` bucket is private: opening a photo URL without a signed token is denied.
- [ ] A user’s typed name like `<img src=x onerror=alert(1)>` renders as text on Home, Profile,
      Edit and in `admin.html`.
- [ ] Calling `delete-account` with no/invalid JWT returns 401.
- [ ] Changing the URL to `/admin.html` without an admin session shows only the admin login.
- [ ] Signing in to `admin.html` as B shows “This account is not an administrator.” and signs out.
- [ ] Repo contains no secret/service-role key: `grep -ri "service_role\|eyJhbGciOi" .` finds nothing.

## 7. Offline and service worker

- [ ] Load the app once online, then go offline and relaunch: the app shell opens (splash + UI).
- [ ] Offline, attempting login/register/save/delete shows a clear “No internet connection” message
      (or the “You’re offline” screen) — never a silent failure.
- [ ] DevTools → Application → Cache Storage: Supabase requests are **not** present.
- [ ] After a new deploy (cache version bumped), a reload picks up the new files.

## 8. Visual regression

- [ ] Splash screen, logo, icons, course cards, dashboard flip card, profile tabs, photo viewer and
      the registration form look and behave exactly as before.
- [ ] **Edit details** is on the **More** tab, styled like **Delete my account**; the Profile page has
      no Edit button. Editing still locks photo and roll number, and saving returns to More.

## 9. Test on a phone (install as a real app)

Do this on the Android phone, in Chrome, after the Netlify deploy.

1. **Remove the old shortcut/app.** Long-press the IRIS icon on the home screen → *Uninstall* (or
   *Remove*). If it is missing, open Chrome → ⋮ → *History* → tap IRIS → ⋮ → *Remove* if offered.
2. **Clear the site data** so no old manifest or service worker is reused: Chrome → ⋮ → *Settings* →
   *Site settings* → *All sites* → *iris-nitk-ac.netlify.app* → *Clear & reset*.
3. Open `https://iris-nitk-ac.netlify.app/` in Chrome. The install screen appears with an
   **Install** button (no Chrome mini-infobar at the bottom).
4. Before installing, open ⋮ and confirm the item reads **Install app**. If it reads *Add to home
   screen*, do not use it — that creates the Chrome-badged shortcut.
5. Tap **Install** on the screen (or *Install app* in ⋮) → **Install** in the sheet, then wait a few
   seconds.
6. Check the result: the home-screen icon has **no small Chrome badge**, and the app also appears in
   the app drawer / Settings → Apps. That means it is a real WebAPK, not a shortcut.
7. Launch from the home screen: it must open without browser UI (no address bar) and skip the
   install screen.
8. If step 4 showed *Add to home screen* only, the manifest was still not accepted by Chrome: open
   the site on a desktop Chrome, DevTools → *Application* → *Manifest* → check the *Installability*
   section and send me every error shown there. Also confirm the manifest response is
   `application/manifest+json` and that `/`, `/manifest.webmanifest` and the three icons all return
   200 with no redirect.

On iPhone: Safari → *Share* → *Add to Home Screen* only (iOS has no install button).
