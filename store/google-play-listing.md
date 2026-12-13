# Mickey Chatbox — Google Play listing draft

**App name:** Mickey Chatbox  
**Application ID:** `app.chatter.mobile.chatter`  
**Category:** Communication  
**Release track:** Internal testing first; not approved for production release.

## Short description (80-character limit)

Personal chats, contacts and on-device chat history.

## Full description (draft)

Mickey Chatbox is an early-access Android app for conversations and contact management.

- Create an account with email verification.
- Find and add contacts using a shareable Chatter ID.
- Keep chat history and drafts in encrypted app-private storage on your device.
- Create a passphrase-protected backup that you choose where to save.
- Manage your profile and optional device permissions.

**Early access notice:** Message delivery, offline delivery, direct file transfer and notifications are still being tested and may not work reliably on every device or network. The current message-encryption design has not received an independent security audit. Do not rely on this build for urgent or confidential communication.

## Store assets

The build workflow generates these listing assets and uploads them as a short-lived artifact:
- 512 × 512 32-bit PNG app icon with alpha (maximum 1 MB).
- 1024 × 500 JPEG or 24-bit PNG feature graphic with no alpha.
Still required:
- [ ] At least two genuine phone screenshots from the release build (recommend 4–8).
- [ ] Support email and publisher identity.
- [ ] App access instructions and reviewer test account if login is required.

## Privacy and Data Safety

- Privacy policy: https://satishsapkota111-stack.github.io/Chatter-Android-Build/privacy.html
- Account deletion: https://satishsapkota111-stack.github.io/Chatter-Android-Build/delete-account.html
- Review `store/data-safety-worksheet.md` against the exact release AAB and Play SDK report before submitting Data Safety answers.

## Release requirements

- Signed release AAB produced with a private upload key; enable Play App Signing.
- Keep upload keystore and passwords securely backed up and never commit them.
- Target Android 16 / API 36 or higher for new mobile submissions from 31 August 2026.
- Complete content rating, target audience, ads declaration, app access, privacy policy, Data Safety and account-deletion declarations.
- Personal developer accounts created after 13 November 2023 need a closed test with at least 12 opted-in testers continuously for 14 days before applying for production access.
