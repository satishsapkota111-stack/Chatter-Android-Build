# Mickey Chatbox — Client ownership and ChatGPT handoff

This guide is the operating manual for the next project owner and their ChatGPT. It explains how to take over this repository, resume development safely, and establish the Chatter-only GitHub ↔ Termux device agent on the owner's Android phone.

> **Do not assume the handoff is complete because GitHub access works.** Verify repository ownership, connected services, local device authentication, agent identity, builds and tests independently.

## 1. Start every new ChatGPT project session here

Give the new ChatGPT this instruction:

```text
You are the engineering assistant for Mickey Chatbox (repository: [CLIENT_GITHUB_OWNER]/Chatter).
Read CHATGPT_HANDOFF.md, README.md, PROJECT.md, AGENT_BRIDGE.md,
device-agent/README.md, device-bridge/README.md, and docs/IMPLEMENTATION_STATUS.md
before making changes.

First inspect the live repository, default branch, latest commits, open PRs,
GitHub Actions runs, workflow artifacts, and current implementation status.
Compare the live repository with the handoff documents; the repository is
the source of truth. Do not assume prior claims are still true.

Work only on Mickey Chatbox and this repository. Do not access or modify
other projects. Preserve the privacy, security, zero-cost and release gates
in PROJECT.md. Prefer direct GitHub repository operations and GitHub Actions
for source changes and cloud builds. Use the Chatter Termux device agent for
verified phone-side tasks only after confirming that it is installed,
authenticated to this exact repository, healthy and running the current build.

Before each task: state the intended change and affected paths. After each
task: inspect the diff, run relevant checks, commit, verify the commit and
workflow result, and report what passed, failed or remains unverified.
Never claim a build, test, deployment, transfer or device action succeeded
without checking its result. Never request private SSH keys, passwords,
Supabase service-role keys or other secrets in chat.
```

Replace `[CLIENT_GITHUB_OWNER]` with the client's GitHub username or organization. The client should connect ChatGPT's GitHub integration to the client-owned repository and grant only the permissions needed for the requested work.

## 2. Ownership transfer checklist

A GitHub repository transfer is only one part of app ownership. Inventory and transfer each service deliberately:

| Asset | What the new owner must do |
|---|---|
| GitHub source repository | Transfer repository ownership to the client's account/organization, or migrate it while preserving branches, tags, issues, releases and Actions configuration. Verify the client is an administrator. |
| ChatGPT | Sign in using the client's account and connect that account's GitHub integration to the client-owned repository. ChatGPT's GitHub connection is separate from Termux authentication. |
| Android phone / Termux | Install and authenticate the device agent using the client's own GitHub SSH key. Do not reuse the previous owner's private key. |
| Supabase | Transfer the project to a client-controlled organization where supported, or create a client-owned project and migrate schema, functions, Auth settings and data as appropriate. The existing project ref recorded in older project docs is not proof of ownership transfer. |
| Email delivery | Move SMTP/provider ownership, sender-domain verification and credentials to the client. Test delivery to multiple email providers. |
| Firebase (if enabled later) | Create or transfer the Firebase project, Android app registration, FCM configuration and credentials. Current docs say native Firebase configuration is pending. |
| Vercel / web hosting | Transfer the project/domain or recreate it under the client's account. Confirm deployments and environment variables. The existing preview was manually deployed; automatic Git linking was not established in the recorded status. |
| App distribution | Client owns the Play Console account, signing key/keystore, app listing, privacy policy, support contact and release credentials. A signed Play Store AAB was not yet verified in the recorded status. |
| Domains and email addresses | Transfer registrar, DNS, domain verification, support mailbox and renewal control. |
| Secrets and credentials | Rotate credentials after transfer. Store secrets only in the appropriate provider's secret manager or local protected configuration; never commit them. |

Before removing the previous owner's access, verify that the client can independently access every required service, download/export the source and required data, build the app, and recover account access. Do not transfer or expose end-user messages, private keys or personal data as part of a source-code handoff.

## 3. Repository orientation

Important project files:

- `README.md` — product overview and current high-level implementation notes.
- `PROJECT.md` — product goals, constraints, architecture policy and definition of done.
- `AGENT_BRIDGE.md` — device-agent operating contract and safety rules.
- `device-agent/` — Python Termux agent, installer, restart and boot scripts.
- `device-bridge/queue/` — approved task manifests polled by the phone.
- `device-bridge/reports/` — task execution reports committed by the agent.
- `device-agent/README.md` — agent lifecycle and installation entry point.
- `device-bridge/README.md` — queue/report behavior and limitations.
- `docs/IMPLEMENTATION_STATUS.md` — implementation and verification ledger.
- `docs/SECURITY_AND_DATA.md` — privacy and security boundaries.
- `.github/workflows/android.yml` — cloud Android verification and APK build.
- `supabase/` — database migrations and backend source.

Read the implementation status and verify it against current GitHub Actions and source before relying on it. Older status documents may become stale.

## 4. Critical repository-identity migration before installing the agent

The current agent source was written for the original repository owner. It contains hard-coded repository identity values. Search the whole repository for:

- `satishsapkota111-stack/Chatter`
- `git@github.com:satishsapkota111-stack/Chatter.git`
- any old GitHub Pages, Vercel, Supabase, Firebase or domain identifiers.

At minimum, inspect and update the repository identity consistently in:

1. `device-agent/chatter_agent.py` — `REPO`, task repository validation, health payload/report identity and any report links.
2. `device-agent/install_termux.sh` — clone/remote identity.
3. `device-agent/restart_termux_agent.sh` — expected repository/branch assumptions.
4. `device-bridge/README.md` and queue documentation — examples and identity requirements.
5. Existing task manifests and automation that target the old owner.
6. GitHub Actions, badges, download links, website links and app metadata where applicable.

Do not perform a blind global replacement. Inspect each occurrence and determine whether it is a repository identity, historical attribution, URL, package identifier or unrelated text. Keep Android application ID/package identity stable unless there is an explicit migration plan; changing it can create a different Play Store app.

After editing, run Python compilation, shell syntax checks, unit tests, Git diff checks and a one-shot agent verification. Confirm the agent's health JSON and a test task report identify the client's repository. Do not call the agent migrated until those checks pass.

**Important:** the existing installer currently clones the original owner's repository and expects `~/Chatter` on branch `main`. It will fail or refuse to continue after an ownership change until its repository constant and the agent's identity checks are updated and committed. Do not run the old installer against the client's repo before this migration.

## 5. Prepare the client's Android phone

Use the client's own Android phone. Install Termux from a trusted official distribution source and open it. Also install the Termux:Boot add-on only if automatic start after device reboot is wanted and the add-on is available from the same trusted distribution source.

Initial Termux prerequisites (the new ChatGPT should first check the scripts and current package requirements):

```sh
pkg update
pkg upgrade -y
pkg install -y git python openssh
```

The device agent uses Git and Python. Flutter is optional for agent operation; Flutter is needed only for local Flutter checks/builds. The normal Android build workflow is configured in GitHub Actions.

### Configure the client's own SSH authentication

1. Generate a new SSH key on the client's phone. Use a passphrase if practical.
2. Add only the **public** key (the `.pub` file contents) to the client's GitHub account under SSH keys.
3. Keep the private key inside the phone's Termux home directory. Never paste it into ChatGPT, a GitHub issue, a repository file or a task manifest.
4. Test SSH authentication from Termux against GitHub.
5. Confirm that the key has write access to the client-owned Chatter repository.
6. Confirm Git can fetch and push to the exact client repository over SSH.

ChatGPT's connected GitHub app credentials do not automatically configure Git inside Termux. These are two separate authentication paths.

## 6. Install and start the device agent

Only after the repository-identity migration is committed and the client has verified SSH access, open Termux and run the install script from the client's repository checkout:

```sh
bash ~/Chatter/device-agent/install_termux.sh
```

The installer is designed to:

- verify Git and Python exist;
- clone or fast-forward the configured Chatter repository on `main`;
- install `termux-services` if needed;
- create a dedicated runit service named `chatter-agent`;
- install the Termux:Boot launcher;
- start and verify the runit supervisor and service.

Then verify/restart using:

```sh
bash ~/Chatter/device-agent/restart_termux_agent.sh
```

The expected local paths are:

- Repository: `~/Chatter`
- Queue: `~/Chatter/device-bridge/queue/`
- Reports: `~/Chatter/device-bridge/reports/`
- Health, state, lock and logs: `~/.local/state/chatter-agent/`
- Health file: `~/.local/state/chatter-agent/health.json`
- Main service log: `~/.local/state/chatter-agent/service.log`

The service polls GitHub every 20 seconds. Its documented work cycle is four hours followed by a 20-second maintenance break. The singleton lock prevents a second agent instance during supported restarts. The runit service can restart unexpected exits while its supervisor is alive.

Android may still suspend or kill Termux. Exempt Termux from battery optimization, allow background activity and verify the service after reboot. No phone-only agent can guarantee operation while Android or the user has stopped Termux.

## 7. How ChatGPT should send work to the phone

The agent does not accept arbitrary shell commands. ChatGPT must create a reviewed task manifest in `device-bridge/queue/` on the client's `main` branch. The agent validates the project, repository, branch, approval flag, base commit ancestry, task ID, patch paths and operation allowlist before execution.

A valid task must include:

- a unique task ID matching the JSON filename;
- `"project": "chatter"`;
- `"repository": "[CLIENT_GITHUB_OWNER]/Chatter"` (after the agent migration);
- `"branch": "main"`;
- `"approved": true`;
- a full 40-character `base_sha` that is an ancestor of the manifest commit;
- a bounded unified patch, approved operations, or both.

The exact operation schema and allowlist must be read from the current `device-agent/chatter_agent.py` before creating a task. Do not invent operation names. The agent currently supports a limited set of file/patch, reviewed package, Flutter and APK-transfer operations; the source is authoritative.

A safe task workflow:

1. Inspect the repository and device-agent source to learn the current schema and allowed paths.
2. Prepare the change and validate it in GitHub first when possible.
3. Create a unique task manifest with the current base SHA and explicit approval.
4. Commit the manifest to the client's `main` branch.
5. Wait for the phone to poll; do not claim it ran merely because the manifest was committed.
6. Read the committed report under `device-bridge/reports/` and inspect its status, task ID, payload digest, agent build, changed paths, checks and commit.
7. Verify the resulting source commit and any resulting workflow run.
8. If it fails, preserve the failure report and create a corrected task with a new ID. Do not repeatedly replay an unchanged failed task.

The phone must be online, Termux must be running, GitHub must be reachable and SSH must still authorize repository writes. The agent is not remotely wakeable.

## 8. Build and verify the Android app

The repository has a GitHub Actions workflow at `.github/workflows/android.yml`. It is configured to:

1. check out the repository;
2. install Java and Flutter;
3. generate the Android scaffold if it is missing;
4. configure Android identity and optional Firebase settings;
5. resolve Flutter packages;
6. run `flutter analyze`;
7. run `flutter test`;
8. build a release APK for Android ARM64;
9. upload the APK as a 14-day workflow artifact.

After each code change, inspect the Actions run for the exact commit. Check the job steps and final conclusion. Download/transfer an APK only from a successful run's artifact or a verified release. An artifact is not the same as a Play Store signed AAB.

Do not claim Play Store readiness until signing, privacy/data safety review, store assets, support contact, policy pages, closed testing requirements (if applicable to the client's Play account) and release verification are complete.

## 9. Security and operating rules

- Work only in the client's Mickey Chatbox repository and its dedicated Termux workspace.
- Never access another project, its queues, credentials, state, logs or data.
- Never put passwords, private SSH keys, Supabase service-role keys, SMTP passwords, signing keys or Firebase service credentials in Git.
- Use GitHub Actions secrets or the relevant provider's secret manager for build/deployment secrets.
- Do not store user messages, private keys or personal data in GitHub. GitHub is for source, documentation and approved build artifacts only.
- Keep local message data in users' own app-private storage as designed.
- Local database encryption is not automatically end-to-end encryption. Do not market E2EE unless the protocol and full key lifecycle have been implemented, reviewed and tested.
- Do not deploy publicly, publish a release, enable paid usage or incur costs without the client's explicit approval.
- Preserve a clean Git worktree. Never use destructive reset/clean commands to resolve unknown changes.
- Never overwrite divergent Git history. Inspect and safely reconcile branches.
- A queued task, a successful source commit, a green workflow and a phone-side execution report are different evidence. Report each separately.

## 10. First-session acceptance checklist

The new ChatGPT should complete these checks in order and report evidence:

- [ ] Confirm the client owns the GitHub repository and has administrator access.
- [ ] Read all project/agent documentation and inspect the live branch and latest commits.
- [ ] Inventory all external services and identify which are still controlled by the previous owner.
- [ ] Migrate hard-coded repository identity and verify every relevant occurrence.
- [ ] Confirm the client's Termux SSH key can fetch and push to the client repository.
- [ ] Install the agent and verify the singleton service, health file and current agent build.
- [ ] Submit one harmless approved test task and verify its GitHub report and resulting commit.
- [ ] Run the Android GitHub Actions workflow and verify analysis, tests, APK artifact and exact commit.
- [ ] Verify Supabase, email delivery, web hosting and any future Firebase configuration under the client's control.
- [ ] Document unresolved risks and do not mark the handoff complete while critical ownership or access remains with the previous owner.

## 11. Known limitations at the time this guide was written

This guide records the current architecture, not a promise that every feature is production-ready. The implementation status document says several Flutter checks/builds and live account/email tests remain unverified; Firebase native configuration, remote messaging, offline delivery, multi-device sync and end-to-end encryption were not complete in that status snapshot. Re-check current code and workflow evidence before relying on those statements.

The current agent is designed for a specific repository identity and branch. The client-specific identity migration described in section 4 is a prerequisite, not an optional cleanup.
