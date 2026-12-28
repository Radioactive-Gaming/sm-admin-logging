# Security Policy

## Supported Versions

Only the latest major release of **Admin Logging** receives active security patches and bug fixes.

| Version | Supported |
| :--- | :--- |
| 2.1.x | Yes |
| < 2.1.0 | No |

---

## Reporting a Vulnerability

Please do not post security vulnerabilities in public GitHub issues, discussions, or pull requests. If you find a potential security issue—such as log injection, path traversal, unintended file deletion, flag bypasses, or denial-of-service bugs—please report it privately:

1. **GitHub Private Vulnerability Reporting:** Open the **Security** tab of this repository and click **Report a vulnerability** to start a private advisory with the maintainers.
2. **Direct Maintainer Contact:** If private reporting is unavailable, message the maintainers directly on GitHub or AlliedModders before sharing details publicly.

### Helpful Details to Include
* **Plugin & SourceMod Versions:** Include your exact setup, such as `sm-admin-logging v2.1.1` on SourceMod `1.12.X`.
* **Server Environment:** Note your game and operating system, such as Team Fortress 2 on Debian 13.8.
* **Summary & Impact:** Explain what goes wrong and what an attacker could do with it.
* **Reproduction Steps:** Share the exact commands, player names, or configurations needed to trigger the bug.
* **Suggested Fix:** Include a patch or idea if you have one.

---

## Response & Disclosure Timeline

* **Initial Reply:** Within **48 hours** of your report.
* **Investigation & Fix:** We will reproduce the issue, build a fix, and test it on a live server.
* **Coordinated Release:** Once a patched version is live, we will credit you in the security advisory and release notes unless you prefer to remain anonymous.

---

## Security Boundaries & Design Assumptions

Please keep these trust boundaries in mind when evaluating the plugin:
* **Trusted Admins:** Server operators with RCON access or the `z` root flag are trusted administrators.
* **Untrusted Players:** Connected players are treated as untrusted input. This covers display names, chat or command arguments, hidden Unicode control or text-direction characters, and unverified SteamIDs.
* **Folder Isolation:** All log folder creation and automated log cleanup are strictly restricted to daily `LYYYYMMDD.log` files inside `addons/sourcemod/logs/`.
* **Discord Webhook Protection:** The `sm_al_discord_webhook` setting is marked `FCVAR_PROTECTED` and restricted to official `discord.com` and `discordapp.com` webhook URLs to prevent server-side request forgery. Player text is escaped against Markdown formatting, and mentions are locked down so only the configured role ID can be pinged.
