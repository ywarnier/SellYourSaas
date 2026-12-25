# Tentative Docker Compose setup (local development / testing)

This document describes a **tentative** Docker Compose stack to run SellYourSaas
locally for development and testing.

It is **not** a production master server, deployment server, or replacement for
the installation described in the Master Server / Deployment Servers documents.
Instance provisioning, jailkit, DNS, Let's Encrypt, and remote SSH actions are
out of scope.

## Compatibility

| Requirement | Source | Default in this stack |
| --- | --- | --- |
| Dolibarr 20.0 or later | `core/modules/modSellYourSaas.class.php` (`need_dolibarr_version`) and Master Server docs | `dolibarr/dolibarr:22.0.5-php8.4` |
| PHP 7.4+ | `README.md` | PHP 8.4 (bundled with the Dolibarr 22 image) |
| PHP 8.4 | `ChangeLog.md` (needs Dolibarr v22) | same image |
| MariaDB / MySQL, UTF-8 | Master Server docs | MariaDB 11.4 with `utf8mb4` |

The official Dolibarr image already includes the extensions Dolibarr itself
needs (`mysqli`, `gd`, `intl`, `zip`, `soap`, `tidy`, `ldap`, `imap`,
`calendar`). Production SellYourSaas hosts also install `php-ssh2`,
`php-imagick`, `php-memcached` and similar packages. Those extra extensions are
not in the official image, so remote deploy / SSH actions will not work here.

The official image also disables PHP functions such as `popen` and
`proc_open`. SellYourSaas setup therefore reports a `disable_functions`
warning. That is acceptable for browsing the module UI, not for running a
real master.

This stack sets `PHP_INI_ALLOW_URL_FOPEN=1` because the SellYourSaas setup
page checks that parameter. The official image default is `0`.

## Start the stack

From the repository root:

```bash
cp .env.example .env
# Edit .env if you want different local passwords or ports.
docker compose up -d
```

Wait until MariaDB is healthy and Dolibarr has finished first-boot install:

```bash
docker compose ps
docker compose logs -f dolibarr
```

Then open:

- Dolibarr / SellYourSaas: [http://localhost:8080](http://localhost:8080)
- Login: `admin` / the `DOLI_ADMIN_PASSWORD` from `.env`

This repository is mounted read-write at `/var/www/html/custom/sellyoursaas`.

## Enable and configure SellYourSaas

The official image activates modules listed in `DOLI_ENABLE_MODULES` on **first
install only**. The example list includes SellYourSaas and the modules it
depends on (`Agenda`, `Facture`, `Product` / `Service`, `Banque`, `Cron`,
`Categorie`, `Contrat`, `GeoIPMaxmind`, `Stripe`).

The official variable is `DOLI_ENABLE_MODULES`, with names taken from
`modName.class.php` after removing the `mod` prefix. `DOLI_MODULES=modSellYourSaas`
is **not** an official image variable.

If the module is not enabled after first boot:

1. Log in as admin.
2. Open **Home → Setup → Modules/Applications**.
3. Enable the dependency modules if needed, then enable **SellYourSaas**.
4. Open the SellYourSaas setup page and fill the local test values.

To test the public customer area, create the links expected by the Master
Server documentation (they are gitignored):

```bash
docker compose exec dolibarr bash -c '
  ln -sfn /var/www/html /var/www/html/custom/sellyoursaas/myaccount/source
  ln -sfn /var/www/html/main.inc.php /var/www/html/custom/sellyoursaas/myaccount/main.inc.php
'
```

Customer pages are then under
`http://localhost:8080/custom/sellyoursaas/myaccount/`.

## Optional Mailpit (inspect outgoing mail)

Start the mail catcher with the `mail` profile:

```bash
docker compose --profile mail up -d
```

- SMTP: host `mailpit`, port `1025`, no authentication
- Web UI: [http://localhost:8025](http://localhost:8025)

In Dolibarr, set **Home → Setup → Emails** to SMTP and use those values so
registration and invoice emails stay in Mailpit.

## Stop and reset

```bash
docker compose --profile mail down
```

To also delete the local database and Dolibarr documents:

```bash
docker compose --profile mail down -v
```

## Limits of this tentative setup

- Not a production master or deployment server
- No deployment servers, jails, packages, or customer instances
- Official Dolibarr image, not the full Ubuntu package set from the Master
  Server documentation
- First-boot module activation can fail if a dependency name differs across
  Dolibarr versions; enable the module from the UI in that case
