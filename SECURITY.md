# Security Policy

## Supported Versions

Only the latest major release of **Admin Logging (`sm-admin-logging`)** receives active security patches and bug fixes.

| Version | Supported          |
| ------- | ------------------ |
| 2.1.x   | :white_check_mark: |
| < 2.1.0 | :x:                |

---

## Reporting a Vulnerability

**Please do not post security vulnerabilities in public GitHub issues, discussions, or pull requests.**

If you find a potential security issue (such as log injection, path traversal, unintended file deletion, flag bypasses, or denial-of-service bugs), please report it privately:

1. **GitHub Private Vulnerability Reporting (Preferred):**
   * Open the [**Security** tab of this repository](https://github.com).
   * Click **Report a vulnerability** to start a private advisory with the maintainers.
2. **Direct Maintainer Contact:**
   * If private reporting is unavailable, message the maintainers directly on GitHub or AlliedModders before sharing details publicly.

### Helpful Details to Include
* **Plugin & SourceMod Versions** (for example, `sm-admin-logging v2.1.1` on SourceMod `1.12.X`).
* **Server Environment** (for example, Team Fortress 2 on Debian 13.8).
* **Summary of the Issue** and its potential impact.
* **Reproduction Steps** or a sample configuration/command that triggers it.
* **Suggested Fix** (if you have one).

---

## Response & Disclosure Timeline

* **Initial Reply:** Within **48 hours** of your report.
* **Investigation & Fix:** We will reproduce the issue, build a fix, and test it on a live server.
* **Coordinated Release:** Once a patched version is live, we will credit you in the security advisory and release notes (unless you prefer to remain anonymous).

---

## Security Boundaries & Design Assumptions

Please keep these trust boundaries in mind when evaluating the plugin:
* **Trusted Admins:** Server operators with RCON access or `ADMFLAG_ROOT` (`z`) are trusted administrators.
* **Untrusted Players:** Connected players are treated as untrusted input—including display names, chat/command arguments, hidden Unicode control or text-direction characters, and unverified SteamIDs.
* **Folder Isolation:** All log folder creation and automated log cleanup (`sm_al_max_days`) are strictly restricted to `LYYYYMMDD.log` files inside `addons/sourcemod/logs/`.
* **Discord Webhook Protection:** `sm_al_discord_webhook` is marked `FCVAR_PROTECTED` and restricted to official `https://discord.com` (`discord.com`, `https://discord.com`, `https://discord.com`, `discordapp.com`) `/api/.../webhooks/` URLs to prevent SSRF (`CWE-918`). Player text is escaped against Markdown formatting, and `allowed_mentions` limits pings strictly to a validated 17–20 digit numeric `sm_al_discord_ping_role` ID.
