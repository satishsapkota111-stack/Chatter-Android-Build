# Mickey Chatbox — Google Play launch checklist

## Completed preparation
- [x] Public landing page and latest-APK download link.
- [x] Privacy policy updated with current account/profile/message/photo/storage data flows and limitations.
- [x] External account deletion page added with email recovery-code verification.
- [x] Supabase deletion function updated to remove profile photos before deleting the Auth user.
- [x] Privacy policy and deletion links added to website navigation.
- [x] Android configuration enforces target API 36.
- [x] Workflow can build a signed AAB when upload-key secrets are configured.
- [x] In-app Privacy screen includes privacy-policy and external account-deletion links.

## Still required before Play submission
- [ ] Confirm final public app name (Mickey Chatbox vs Chatter) and publisher/developer name.
- [ ] Provide a working support email address.
- [ ] Create/verify Google Play Console developer account and complete identity verification.
- [ ] Create an upload keystore and securely back it up.
- [ ] Add GitHub Actions secrets: ANDROID_KEYSTORE_BASE64, ANDROID_KEY_ALIAS, ANDROID_KEY_PASSWORD, ANDROID_KEYSTORE_PASSWORD.
- [ ] Verify a signed AAB and upload it to Internal testing.
- [ ] Verify targetSdkVersion 36 in the actual generated manifest/AAB.
- [ ] Increment versionCode for every Play upload.
- [ ] Export/check 512×512 RGB app icon; create 1024×500 feature graphic and genuine phone screenshots.
- [ ] Complete Data Safety, data deletion, ads, target audience, content rating and app access declarations.
- [ ] Test signup, OTP, recovery, account deletion, two-device messaging, permissions, file transfer and backup/restore.
- [ ] Test profile-photo cleanup and external deletion end-to-end.
- [ ] Review custom message encryption; do not claim audited E2EE or forward secrecy.
- [ ] Confirm the profile-photo bucket privacy choice; it is currently public-read.

**Current status: Not Play-ready.** Messaging still has a reported send failure. The AAB requires upload-key secrets. External deletion and photo cleanup are implemented but not yet tested with a real account. Store artwork, screenshots, publisher identity and support email remain outstanding.
