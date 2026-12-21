# Security Policy

## Supported Versions

Only the latest major release of **Admin Logging (`sm-admin-logging`)** receives active security updates and bug fixes.

| Version | Supported          |
| ------- | ------------------ |
| 2.1.x   | :white_check_mark: |
| < 2.1.0 | :x:                |

---

## Reporting a Vulnerability

**Please do not report security vulnerabilities through public GitHub issues, discussions, or pull requests.**

If you discover a potential security issue (such as log injection, path traversal, arbitrary file deletion, privilege bypass, or denial-of-service vectors), please report it privately using one of the following methods:

1. **GitHub Private Vulnerability Reporting (Preferred):**
   * Navigate to the [**Security** tab of this repository](https://github.com/Radioactive-Gaming/sm-admin-logging/security).
   * Click **Report a vulnerability** to open a private security advisory with the maintainers.
2. **Direct Maintainer Contact:**
   * If private vulnerability reporting is unavailable, reach out directly to the repository maintainers via GitHub or AlliedModders before disclosing any details publicly.

### What to Include in Your Report
To help us investigate and resolve the issue quickly, please include:
* **Plugin Version & SourceMod Version** (e.g., `sm-admin-logging v2.1.0` on SourceMod `1.12.X`).
* **Game / Server Environment** (e.g., Team Fortress 2 on Debian 13.8).
* **Description of the Vulnerability** and its potential impact.
* **Step-by-Step Reproduction Instructions** or proof-of-concept configuration/commands.
* **Suggested Mitigation or Patch** (if available).

---

## Response & Disclosure Timeline

* **Acknowledgment:** We aim to acknowledge receipt of your report within **48 hours**.
* **Investigation & Patching:** We will work to validate the issue, develop a fix, and test it on a live server environment.
* **Coordinated Disclosure:** Once a patched release is published, we will credit you in the security advisory and release notes (unless you prefer to remain anonymous).

---

## Security Scope & Design Assumptions

When evaluating potential issues, please keep the following server trust boundaries in mind:
* **Trusted Administrators:** Server operators with RCON access or `ADMFLAG_ROOT` (`z`) are considered trusted administrators.
* **Untrusted Players:** Connected game clients are treated as untrusted input sources (including player display names, chat/command arguments, Unicode Bidi/C1 control sequences, and pre-validation SteamIDs).
* **Filesystem Confinement:** All log file creation and automated rotation (`sm_al_max_days`) are strictly confined to `LYYYYMMDD.log` files within `addons/sourcemod/logs/`.
* **Discord Webhook Security:** `sm_al_discord_webhook` is marked `FCVAR_PROTECTED` and pinned strictly to official `https://discord.com` (`discord.com`, `discord.com`, `discordapp.com`) `/api/.../webhooks/` endpoints (`CWE-918` SSRF prevention), untrusted fields are escaped against Markdown injection, and `allowed_mentions` restricts pings strictly to a validated 17–20 digit numeric `sm_al_discord_ping_role` Snowflake ID.
