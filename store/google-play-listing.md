# Mickey Chatbox — Google Play listing draft

**App name:** Mickey Chatbox
**Short description (draft):** Simple conversations and sharing, with personal data kept on your device.
**Category:** Communication
**Release track:** Internal testing first. Do not submit as production until all launch gates are checked.

## Full description (draft)
Mickey Chatbox is a mobile messaging app focused on straightforward conversations and keeping personal data under your control.

- Create an account and connect with contacts.
- Keep app conversation data in an encrypted local vault.
- Use real-time chat when connected.
- Share photos, videos and other files when a direct device connection can be established.
- Create a passphrase-protected backup for data you choose to export.

Mickey Chatbox is in early testing. Real-time messaging, encryption identity verification, file transfer reliability, offline delivery and notifications are still being validated. Availability may vary by network and device.

## Store assets still required
- 512 × 512 PNG app icon (no transparency for Play listing)
- 1024 × 500 feature graphic
- At least 2 phone screenshots; recommend 4–8 genuine screenshots from the actual app
- Optional tablet screenshots only if tablet experience is tested
- Privacy policy URL
- Support email and website
- App access instructions for reviewers if login is required

## Data safety questionnaire — do not guess
Complete only after final data-flow audit:
- Account identifiers and email address: confirm collection, purpose, sharing and deletion.
- User-generated content: determine whether any content ever reaches Supabase or other providers.
- Device identifiers / push tokens: only if push is enabled.
- Diagnostics / crash data: inspect SDKs and runtime behavior.
- Encryption in transit and at rest: describe separately and accurately.
- Account deletion: verify an in-app or web deletion request path and backend deletion cascade.

## Release requirements
- Signed release AAB (Google Play) and APK (direct testing), produced with a private upload key.
- Keep upload keystore and passwords offline in a secure password manager; never commit them.
- Enable Play App Signing and store recovery details safely.
- Complete content rating, target audience, ads declaration, app access, privacy policy and Data safety form.
- Test install/upgrade, login, account deletion, two-device chat, attachment transfer, network changes and backup restore.
