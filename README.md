# Mickey Chatbox Android build workspace

Temporary, isolated public build copy of the Mickey Chatbox Flutter application.

- Source of truth: the private Mickey Chatbox repository.
- This repository contains only the Flutter application source, tests, and Android build workflow.
- Device-agent code, bridge queues, device reports, private operational documentation, backend migrations, and signing credentials are intentionally excluded.
- The Android workflow generates the platform scaffold, runs analysis and widget tests, and builds an unsigned ARM64 release APK.
- Firebase push notifications remain unconfigured unless a private CI secret is supplied; the app can still be built.

This repository is temporary and should be returned to private or deleted after the build is complete.


## Brand and public website

The project now includes a Mickey Chatbox brand icon, a static landing page, draft privacy and terms pages, a support page, and a Google Play listing/release checklist. GitHub Pages deployment is configured through `.github/workflows/pages.yml`. After enabling **Settings → Pages → Build and deployment → GitHub Actions**, the site will publish at:

`https://satishsapkota111-stack.github.io/Mickey Chatbox-Android-Build/`

The privacy and terms pages are explicitly drafts and must be finalized before public release. The landing page does not claim that unverified messaging or transfer features are production-ready.

The Android workflow generates launcher PNG assets during the build. The website SVG icon is the source brand mark.
