<div align="center">

# Vizion Store — Cloud Dashboard & Own Panel

**Modern Glassmorphic Game Hosting Dashboard & Standalone Panel**

[![Website](https://img.shields.io/badge/Website-dash--guide.vizion.cyou-8b5cf6?style=for-the-badge&logo=googlechrome&logoColor=white)](https://dash-guide.vizion.cyou)
[![Version](https://img.shields.io/badge/Version-v8.7%20PRO-22c55e?style=for-the-badge)](https://dash-guide.vizion.cyou)
[![Node.js](https://img.shields.io/badge/Node.js-18%2B%20%7C%2022%20LTS-339933?style=for-the-badge&logo=node.js&logoColor=white)](https://nodejs.org)
[![License](https://img.shields.io/badge/Edition-Free%20%26%20Pro-38bdf8?style=for-the-badge)](https://dash-guide.vizion.cyou)

---

### Official Website & Documentation
**[https://dash-guide.vizion.cyou](https://dash-guide.vizion.cyou)**

</div>

---

## Key Features

- **Dual-Mode Engine (Dashboard Mode + Own Panel Mode):** Connect external Pterodactyl / PteroJS panels OR switch to standalone **Own Panel Mode** with remote VPS nodes — zero external panel needed.
- **Remote VPS Node Installer:** Automated Docker + Eclipse Temurin Java JDK (21 & 25) + Dedicated SFTP (Port 2022) + MariaDB/MySQL + Live SSE Console & Telemetry.
- **Official Egg Store:** 1-click install for Paper, Purpur, Folia, Fabric, Forge, NeoForge, Vanilla, Velocity, Node.js, Python & custom Egg JSONs (with PaperMC Fill v3 + MCJars auto-fallback).
- **Coin & Economy System (Toggleable ON/OFF):** Run a full coin-based hosting store (AFK, Linkvertise, Redeem Codes, Resource Store, Auto-Renewal) OR switch Coins **OFF** in Settings for a pure panel experience.
- **Plans, Billing API & Discord Bot:** Paid plans, Paymenter / WHMCS API sync, Discord Invite & Server Boost reward plans with optional **Instant Auto-Deploy** and deficit protection.
- **Extensions & Themes Marketplace:** Hot-install custom `.zip` / `.js` extensions and custom CSS/JS themes with 1-click updates from `dash-guide.vizion.cyou`.
- **Zero-Downtime Auto-Updater:** Upload update `.zip` files directly from **Admin → Update Dash** with built-in supervisor auto-restart (VPS & Container safe).

---

## Quick VPS Installation

Run the interactive VPS installer on Ubuntu / Debian (with systemd):

```bash
sudo bash install.sh
```

Manage your dashboard anytime from anywhere:

```bash
vizion-dash status      # Live service status & health check
vizion-dash restart     # Restart dashboard
vizion-dash start       # Start dashboard
vizion-dash stop        # Stop dashboard
vizion-dash logs        # View live logs
vizion-dash env         # Reconfigure .env
vizion-dash ssl         # Configure Nginx + Free Let's Encrypt SSL
vizion-dash uninstall   # 4-option uninstaller (Dash / Database / Node / All)
```

---

## Manual / Container Start

```bash
npm install --omit=dev
cp .env.example .env
# Edit .env with your PORT, APP_URL, ADMIN credentials & SESSION_SECRET
npm start
```

---

## Useful Links

- **Official Website & Guides:** [https://dash-guide.vizion.cyou](https://dash-guide.vizion.cyou)
- **Pro License & Updates:** [https://dash-guide.vizion.cyou](https://dash-guide.vizion.cyou)

---

<div align="center">

**Made by [Vizion Store](https://dash-guide.vizion.cyou)**
© 2026-27 [Vizion Store](https://dash-guide.vizion.cyou)

</div>
