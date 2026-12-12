# Mickey Chatbox launch checklist

## Brand and web presence
- [x] Mickey Chatbox visual identity selected: blue/purple gradient, overlapping chat bubbles and lock.
- [x] Responsive landing page draft.
- [x] Privacy policy draft (must be finalized after data-flow audit).
- [x] Terms draft (must be reviewed and completed).
- [x] Support page draft.
- [ ] Confirm publisher name and support/privacy email.
- [ ] Choose a custom domain (optional; GitHub Pages URL can be used initially).

## Android release
- [ ] Install and inspect first APK on the developer's Samsung device.
- [ ] Verify app icon, name, package ID and permissions.
- [ ] Test two accounts on two physical devices.
- [ ] Verify E2EE key verification and key-change handling.
- [ ] Verify local encrypted storage, backup and restore.
- [ ] Verify file transfer on Wi-Fi and mobile data; add managed TURN if needed.
- [ ] Configure and test Firebase push notifications if offline delivery is required.
- [ ] Complete accessibility, crash, performance and low-storage tests.
- [ ] Generate a signed release APK and Android App Bundle (AAB).
- [ ] Back up signing key and credentials securely; never commit them.

## Google Play
- [ ] Create/verify Play Console developer account and complete identity checks.
- [ ] Confirm current Play Console fees and policy requirements before signup.
- [ ] Upload signed AAB to internal testing.
- [ ] Add store icon, feature graphic, real screenshots and listing copy.
- [ ] Complete Data safety, content rating, target audience and app access declarations.
- [ ] Publish privacy policy and provide support contact.
- [ ] Complete required tester period / review requirements shown by Play Console.
- [ ] Submit production access only after all tests and legal disclosures are complete.

## Important
The current app is an early build. Do not advertise fully audited end-to-end encryption, guaranteed delivery, reliable offline messaging or universal file-transfer support until independently tested.
