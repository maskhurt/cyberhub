# CYBERHUB INC — Africa's Tech Experts Network
Made by AFRICTECH. A static website (no build step) + Supabase.

| File | Purpose |
|---|---|
| `index.html` | Public home page, posters/news, and member registration (WhatsApp number + password — no email needed) |
| `members.html` | Public Members page (only experts who opted in; never WhatsApp numbers) |
| `dashboard.html` | Each member's personal dashboard (login: WhatsApp number + password) |
| `admin.html` | Your private admin: members, uploads (posters/images/files), settings |
| `supabase.sql` | Full database setup (already applied to the `cyberhub-inc` project) |
| `vercel.json` | Clean URLs (`/admin`, `/dashboard`, `/members`), security headers, hides admin from search engines |

## Deploy on Vercel
1. https://vercel.com/new → drag the whole `cyberhub` folder in (or push to GitHub and import it).
2. Framework preset **Other**; no build command; leave output directory empty → **Deploy**.
3. Open `https://your-project.vercel.app`. Admin is at `/admin`, member login at `/dashboard`.
4. Re-upload the folder whenever you change a file. Always upload **all** files together.

## Admin
Sign in at `/admin` with the Supabase admin account you created (email + password). Tabs:
- **Members** — search/filter, copy numbers, export contacts (.vcf) or CSV, mark as added to the WhatsApp group, list/unlist experts on the Members page, **reset a member's password**, delete.
- **Media & posts** — upload posters, images, PDFs, Word/PowerPoint/Excel files (max 10 MB). Choose the type (poster, announcement, event, resource) and who sees it: *Everyone* (home page + dashboards) or *Members only* (dashboards). Pin important items.
- **Settings** — your private WhatsApp chat number, your WhatsApp group invite link, and your admin password.

## Member accounts (email + password; no confirmation emails)
Members register with name, **email**, WhatsApp number and a password. They log in at `/dashboard` with **email + password** (or WhatsApp number + password) whenever they've logged out. Passwords are stored hashed; 5 wrong attempts lock that account for 15 minutes.

**Forgot password:** on the login page, "Forgot password?" lets a member send a reset request (or chat with you). It appears in `/admin` → Members as **🔑 Password reset requests**. Press **Set temporary password**, type one, and WhatsApp opens with the message ready to send to that member. They log in with it and change it under "Change password".
(This works without any email service. Supabase's built-in email only delivers to your own team's addresses, at 2 per hour, so automatic reset *emails* to the public need a custom SMTP provider such as Resend or Brevo first.)
Members who registered before passwords existed have none yet — use **Reset password** for them.

## Hiring: companies chat with you first
Every "Hire via CYBERHUB" / "Chat" button opens WhatsApp to **your** number with a message already written. Your number is stored in Supabase (Settings tab) and fetched only when someone taps a chat button — it is not in any page file. WhatsApp itself shows the number once the chat opens; that can't be avoided.

## Good to know
- Free Supabase projects pause after about a week of inactivity; a paused project can't take registrations or logins. Visit the dashboard regularly or upgrade (Pro, $25/month) before promoting widely.
- Free plan: 500 MB database, 1 GB file storage, 5 GB bandwidth/month.
- Sign-ups are limited to 20 per minute site-wide (spam protection).
- Uploaded files have unguessable links; "members only" posts show only inside dashboards, but anyone given a file link can open it.
- In Supabase → Authentication → Sign In / Providers, turn **off** "Allow new users to sign up" so nobody else can create admin-login accounts.
- Registrations are personal data. Members tick a consent box; delete anyone's details on request from `/admin`.
- To use a different Supabase project, edit the `SB_URL` / `SB_KEY` line in all four HTML files.
