# Forever Security Audit & Deployment Notes

Last reviewed: 2026-12-02
Repository: `auraultrax/Beray-Forever`
Branch: `main`

## Scope and honest status

This is a source-level review, not a penetration test. No one can guarantee 100% security. The changes below reduce specific risks, but the production Supabase project must be configured and tested before they are considered active.

## Changes committed

- `SECURITY_HARDENING.sql`: adds a database trigger preventing ordinary users from changing protected account fields (including role/admin/Plus/verification flags); replaces broad read/write policies on private tables; adds private-row identity checks; and creates a service-role-only atomic rate-limit RPC.
- `supabase/functions/username-login/index.ts`: applies IP and username+IP attempt limits before credential verification.
- `supabase/functions/username-available/index.ts`: limits public username-availability queries.
- `supabase/functions/push-notify/index.ts`: requires a verified Supabase user and limits notification requests per user and IP.

## Required deployment steps

1. Back up the production database.
2. Confirm the correct Supabase project ref before applying anything. The current `index.html` source points to `zblbsjmtituericpmazj`. The project ref previously specified for the Forever application was `fwgpqdhmpmlunrihxrje`. Do not assume these are interchangeable.
3. In the correct Supabase project's SQL Editor, review and run `SECURITY_HARDENING.sql`.
4. Deploy the three changed Edge Functions: `username-login`, `username-available`, and `push-notify`. A GitHub commit alone does not deploy Supabase Edge Functions.
5. Verify that the Edge Function environment contains `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, and (for username login) `SUPABASE_ANON_KEY` or `SUPABASE_PUBLISHABLE_KEY`. Keep the service-role key only in Supabase secrets; never put it in browser code or GitHub.
6. Test with two ordinary accounts and one administrator:
   - User A cannot read User B's notifications or private messages.
   - User A cannot change their own `role`, `verified`, `special`, Plus, ban, or Auth identity fields.
   - User A can still edit allowed profile fields and use normal social features.
   - Administrators can still read/manage reports and restrictions.
   - Signup, OAuth callback, username/password login, password reset, DMs, notifications, and push delivery still work.
7. Enable the strongest available Supabase Auth protections: leaked-password protection, MFA for administrator accounts, email confirmation, CAPTCHA/bot protection for public auth endpoints, and conservative Auth rate limits. Configure OAuth redirect URLs to exact production origins only.
8. Review GitHub Actions and repository collaborators. Keep branch protection enabled for `main`, require review/status checks where practical, and enable secret scanning/push protection if available.
9. Review all 122 `innerHTML` assignment sites in `index.html`. Ensure every user-controlled string is inserted via `textContent` or context-appropriate HTML escaping. The count alone does not prove an XSS vulnerability; each site needs review.
10. The `media` Storage bucket is deliberately configured as public for existing image/video URL behavior. Anything uploaded there can be fetched by anyone with its URL. Never store private-message attachments, private documents, or sensitive personal data in this public bucket. Use a separate private bucket with per-user policies for private files.

## Findings still requiring separate review

- The app uses browser-side local storage for a remembered username and several UI preferences. A stored username is not proof of authentication; all privileged actions must continue to be authorized by Supabase Auth and RLS.
- `username-login` and `username-available` are public pre-auth endpoints. Rate limiting reduces abuse but does not replace CAPTCHA, monitoring, and Auth-side protections.
- CORS `*` is not an authorization control. The endpoints must remain safe even when called from scripts outside the Forever website.
- The public media bucket exposes uploaded media by design. Private media requires a different bucket and access model.
- Review every SECURITY DEFINER function for least-privilege grants, fixed search_path, input validation, and authorization checks.
- Review Storage policies, OAuth provider settings, database backups, log retention, and account deletion behavior in the live Supabase project.
- Review message/notification creation flows for abuse prevention and recipient validation; the database policies do not by themselves prevent all forms of spam.

## Rollback

Do not blindly restore old permissive policies. If a regression appears, identify the exact affected policy/function and prepare a narrow correction. Keep a database backup and record the applied migration version.
