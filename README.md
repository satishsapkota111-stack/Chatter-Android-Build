# Chatter Android build workspace

Temporary, isolated public build copy of the Chatter Flutter application.

- Source of truth: the private Chatter repository.
- This repository contains only the Flutter application source, tests, and Android build workflow.
- Device-agent code, bridge queues, device reports, private operational documentation, backend migrations, and signing credentials are intentionally excluded.
- The Android workflow generates the platform scaffold, runs analysis and widget tests, and builds an unsigned ARM64 release APK.
- Firebase push notifications remain unconfigured unless a private CI secret is supplied; the app can still be built.

This repository is temporary and should be returned to private or deleted after the build is complete.
