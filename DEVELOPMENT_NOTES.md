# Forever feature update notes

The following UI/code changes are committed to `main`:

- Room joining UI no longer asks for a room name and password; it accepts a secret 128-bit invite token or invite link. Room IDs and display names are not accepted as invitation credentials.
- Room creation and room-name settings no longer request a password. Existing rooms may still contain legacy password data, but the new invite join RPC does not check it.
- Room header includes native share-sheet invitation sharing.
- Message menu includes share; media messages attempt to share the actual image/video file through Web Share API when the browser permits it, otherwise share/copy a URL.
- Plus room decoration choices: party, grass and neon, saved to the shared room record through an authorized RPC so every room member sees them; user-specific accent-color choices remain local to the user's device; default remains black/purple.
- Message bubble sizing and typography are adjusted to compact width and 13px Calibri.
- Message actions can be revealed by swiping left; the ellipsis control is hidden.
- Added 12 Elite sticker SVG assets and an Elite 3D category to the Plus sticker pack.

## Required Supabase step

Run `ROOM_INVITE_ACCESS.sql` in the correct Forever Supabase project's SQL Editor. This creates the authenticated `aurax_join_room(text)` function, which validates a 32-character random invite token, checks room/system locks and account restrictions, adds the member, and returns the room ID. It also adds `aurax_set_room_decoration(text,text)`, which lets Plus members set a shared room decoration. Without that migration, passwordless room joining will fail because the old RPC requires `p_password`.

## Important limitations / follow-up

- Web Share API opens the device's native share sheet. The available targets (WhatsApp, Instagram, Facebook, Bluetooth / Nearby Share, etc.) depend on the operating system, installed apps, browser and media permissions. The website cannot force every target to appear.
- Image/video file sharing requires the browser to fetch the media URL successfully with CORS and support file sharing. If it cannot, the code falls back to sharing the media URL. Invite tokens are shareable bearer links: anyone who receives a valid link can attempt to join unless the room is locked or their account is restricted.
- A web/PWA app cannot reliably prevent screenshots or screen recordings on iOS or Android. Native Android apps can use FLAG_SECURE; iOS offers limited capture detection/mitigation, not a universal block.
- The new room decor and accent preferences are currently stored locally per user/device. Cross-device sync requires a profile preference schema and RLS-protected persistence.
- The 12 Elite sticker SVGs use gradients and layered lighting; the UI applies a subtle CSS float animation to sticker previews and chat stickers. This is presentation animation, not a frame-by-frame animated sticker asset.
- Run end-to-end tests for room creation, link sharing, join, existing members, room locks, system locks, restricted users, admin controls, image/video share, iOS Safari and Android Chrome before production release.
