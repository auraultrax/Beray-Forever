# LIBERTAG feature update notes

The latest correction on `main` keeps the existing room-name/password workflow intact.

- Creating a room requires both **room name** and **room password**; both are saved with the room.
- Joining a room requires **room name + room password** and calls the existing `aurax_join_room(text, text)` RPC.
- Room settings let the room administrator rename the room and optionally set a new password. If a room was created during the temporary passwordless version and has no password, its administrator can set one here.
- A shared room link fills in the room name only. The recipient must still enter the room password; the link does not grant access by itself.
- The paper-plane button next to users in follow/search lists has been removed. The ordinary Follow / Following button remains.
- Room header includes native share-sheet invitation sharing. Media messages still attempt to share the actual image/video file through Web Share API when the browser permits it, otherwise share/copy a URL.
- Plus room decoration choices: party, grass and neon, saved to the shared room record through an authorized RPC so every room member sees them; user-specific accent-color choices remain local to the user's device; default remains black/purple.
- Message bubble sizing and typography are adjusted to compact width and 13px Calibri.
- Message actions can be revealed by swiping left; the ellipsis control is hidden.
- Added 12 Elite sticker SVG assets and an Elite 3D category to the Plus sticker pack.

## Supabase step

The existing `SUPABASE_TUM_KURULUM.sql` defines the password-based `aurax_join_room(text, text)` and room-name resolver. Keep those functions deployed.

`ROOM_INVITE_ACCESS.sql` now only removes the obsolete one-argument passwordless invite-token RPC and adds `aurax_set_room_decoration(text,text)` for shared Plus room decorations. It does **not** replace the password-based join RPC. Run it only in the LIBERTAG'a bağlı Supabase project if you use the shared room decorations.

## Important limitations / follow-up

- Web Share API opens the device's native share sheet. Available targets (WhatsApp, Instagram, Facebook, Bluetooth / Nearby Share, etc.) depend on the operating system, installed apps, browser and media permissions. The website cannot force every target to appear.
- Image/video file sharing requires the browser to fetch the media URL successfully with CORS and support file sharing. If it cannot, the code falls back to sharing the media URL.
- Shared room links do not contain the room password; users must obtain and enter that password separately.
- A web/PWA app cannot reliably prevent screenshots or screen recordings on iOS or Android. Native Android apps can use `FLAG_SECURE`; iOS offers limited capture detection/mitigation, not a universal block.
- User-specific accent-color choices remain local to that user's device. Shared room decorations are stored through the Plus RPC.
- The 12 Elite sticker SVGs use gradients and layered lighting; the UI applies a subtle CSS float animation to sticker previews and chat stickers. This is presentation animation, not a frame-by-frame animated sticker asset.
- Run end-to-end tests for room creation, password join, room-name changes, password changes, link prefill, existing members, room locks, system locks, restricted users, admin controls, image/video sharing, iOS Safari and Android Chrome before production release.


## Reklam kampanyası düzeltmesi

- The client calls `aurax_set_post_ad` when A_UR_A_XX publishes or toggles a campaign, and `aurax_record_ad_impression` when a feed viewer is eligible.
- These two RPCs were missing from the SQL files in the repository. The new `SUPABASE_REKLAM_SISTEMI.sql` migration creates them and secures them to the authenticated A_UR_A_XX admin for campaign changes.
- Daily impression reservations are atomic, capped at 1–50 per campaign per UTC day, and limited to one impression per viewer per campaign per UTC day.
- The consolidated `SUPABASE_TUM_KURULUM.sql` now includes the same migration for fresh installs.
- The post composer now tells the admin when the post was saved but the ad campaign could not be activated, instead of silently leaving a normal post and encouraging a duplicate retry.
- The visible login-screen ownership line now reads **“Tüm Hakları Beray'a Saklıdır.”**
- The SQL migration has been committed but must still be executed in the correct Forever Supabase project. No live Supabase execution or end-to-end browser test is claimed.
