# Self-hosting

Notebook is one Phoenix app with one SQLite database. A small server (2 vCPUs and 4 GB of memory is plenty for a team) runs it, and other apps beside it.

## Deploy with Kamal

The repository has what a deploy with [Kamal 2](https://kamal-deploy.org) needs: a `Dockerfile` (the release, with the SQLite database and the uploads on a volume at `/data`), `config/deploy.yml`, and `GET /up`, the health check kamal-proxy polls. kamal-proxy gets the TLS certificate from Let's Encrypt and routes by host, so the server may serve other apps too.

`config/deploy.yml` keeps nothing of one deploy's own. It reads:

| Variable | What it is |
|---|---|
| `NOTEBOOK_SERVER` | The server's IP or hostname. Kamal connects to it over SSH. |
| `NOTEBOOK_HOST` | The address people reach the notebook at, such as `notebook.example.com`. |
| `NOTEBOOK_IMAGE` | The image in your registry, such as `you/notebook`. |
| `NOTEBOOK_REGISTRY` | The registry. Default: `ghcr.io`. |
| `NOTEBOOK_SSH_USER` | The SSH user. Default: `root`. |

The first time:

1. Get a server (Ubuntu or Debian, amd64) that your SSH key opens. Kamal installs Docker.
2. Point the host's DNS (an A record, and an AAAA record for IPv6) to the server, before the next steps: Let's Encrypt must reach it.
3. Copy `.kamal/secrets.example` to `.kamal/secrets` and fill it in. Git ignores it. Keep `NOTEBOOK_VAULT_KEY` with your backups: the notebook's secrets cannot be read without it.
4. Set the variables, then set up the server:

   ```sh
   export NOTEBOOK_SERVER=203.0.113.10 NOTEBOOK_HOST=notebook.example.com NOTEBOOK_IMAGE=you/notebook
   kamal setup
   ```

   You can keep the variables in `.env` (git ignores it too) and load them with `set -a; . ./.env; set +a`.

After that, `kamal deploy` with the same variables. Each deploy builds the image on the server (`builder.remote`: the BEAM does not run under the emulation an arm64 Mac uses), runs the migrations (`bin/migrate`), and sends traffic to the new container when `/up` answers. `kamal app logs` shows the log, and `kamal app exec -i 'bin/notebook remote'` opens a console.

Back up the volume: the database is `/data/notebook.db` (`sqlite3 /data/notebook.db ".backup copy.db"` makes a consistent copy) and the files kept on the server's disk are in `/data/uploads`.

## Upgrade

Notebook is released in versions, tagged `v0.2.0`, `v0.3.0`... Deploy a
release rather than `main`, which is where the next one is made. Its
[releases](https://github.com/hattoriai/notebook/releases) and
[CHANGELOG.md](../CHANGELOG.md) say what each version changes, and what to
do when you upgrade to it, under **Upgrading**.

To upgrade, read the **Upgrading** notes of each version since yours,
back up the database (above), then deploy the new tag:

```sh
git fetch --tags
git checkout v0.3.0
kamal deploy
```

The migrations run as part of the deploy. To see the version a notebook
runs, `kamal app exec 'bin/notebook version'`.

## Where files are kept

The notebook's first person is its admin. **Notebook settings** (the account menu, `/notebook/settings`) has a group at each address: **People** (who joins), **Agents** (how agents connect), **Bots** and **Files**. **Files** chooses where the pages' images and attachments are kept: on this server's disk, or in a bucket of any store that speaks S3 (Amazon S3, Cloudflare R2, Tigris, Backblaze B2, MinIO). A Google Drive, Dropbox or OneDrive works through [`rclone serve s3`](https://rclone.org/commands/rclone_serve_s3/). A bucket is tried before it is kept, and nothing needs deploying again.

Files keep their addresses (`/uploads/kotoba/…`) wherever they are, so pages never change. The notebook serves each file from the store that has it, behind the same rules as before: sent through the notebook (the bucket stays private) or by links the bucket signs for five minutes. After a move, **Copy them** copies the files of before to the new store, and **Remove them** then frees the room they took where they were, only for the files the new store has, the same size. Either runs in the background a slice at a time with a progress bar, the time left and a **Stop**: it may take hours, and it carries on after a restart.

The page also shows this server's disk: what the files, the database and everything else take, and what is free.

## Single Sign-On (OpenID Connect)

Notebook supports OpenID Connect (OIDC) authentication for human users with any standard identity provider (Google Workspace, Okta, Microsoft Entra ID / Azure AD, Keycloak, Authentik, Kanidm, GitLab, etc.).

An admin can configure SSO from **Notebook settings -> People** (`/notebook/settings/people`) or configure it through environment variables for automated deployments.

### Settings in the web UI

1. Open **Notebook settings** -> **People**.
2. Select **OpenID Connect**.
3. Fill in:
   - **Provider name**: Display label shown on the login button (e.g. `Google Workspace`, `Okta`).
   - **Issuer URL**: The base discovery URL of your identity provider that hosts `/.well-known/openid-configuration` (e.g. `https://accounts.google.com` or `https://dev-12345.okta.com`). The settings form verifies connectivity and metadata before saving.
   - **Client ID** and **Client Secret**: Provided by your identity provider's client registration. Client secrets are encrypted at rest using `Notebook.Secrets` and AES-256-GCM.
   - **Callback URL (Redirect URI)**: Register this address in your identity provider's client settings (e.g. `https://notebook.example.com/users/auth/oidc/callback`).
   - **Allowed email domains**: Optional comma- or space-separated list of domains (e.g. `example.com, mycompany.org`). Only users with matching verified emails will be permitted to authenticate.
   - **Auto-registration toggle**: When enabled, anyone with a valid account on your provider (and matching allowed domains) can sign up without an invitation link. When disabled, new users must have an invitation link from an admin.
4. **Password sign-in**: Separately under **Password sign-in**, choose whether email and password login remains **Allowed** alongside SSO or **Single Sign-On only**. To prevent accidental lockouts, turning password sign-in off requires your own admin account to be linked to an enabled SSO provider first. Password sign-in also stays enabled whenever no SSO provider is active, or no admin has an identity on an enabled one, however it was turned off (the settings page or `NOTEBOOK_PASSWORD_LOGIN=false`).

### Environment variables & precedence

For containerized deployments (e.g. Kamal, Docker Compose, Kubernetes), OIDC and sign-in policy can also be configured via environment variables.

Non-empty values saved in **Notebook settings** take precedence over `NOTEBOOK_OIDC_*` and `NOTEBOOK_PASSWORD_LOGIN` environment variables; empty saved fields fall back to the environment variables. For lockout recovery, `NOTEBOOK_FORCE_PASSWORD_LOGIN=true` **always** overrides the stored database setting and re-enables email/password sign-in.

| Variable | What it is | Default |
|---|---|---|
| `NOTEBOOK_OIDC_ENABLED` | Set to `true` to enable OpenID Connect SSO when unset in the UI. | `false` |
| `NOTEBOOK_OIDC_NAME` | Provider display name on login buttons. | `Single Sign-On` |
| `NOTEBOOK_OIDC_ISSUER` | Identity provider discovery URL. | `""` |
| `NOTEBOOK_OIDC_CLIENT_ID` | OAuth/OIDC client ID. | `""` |
| `NOTEBOOK_OIDC_CLIENT_SECRET` | OAuth/OIDC client secret. | `""` |
| `NOTEBOOK_OIDC_ALLOWED_DOMAINS` | Comma- or space-separated list of allowed email domains. | `""` (all domains allowed) |
| `NOTEBOOK_OIDC_AUTO_REGISTER` | Allow new users without an invitation link (`true`/`false`). | `false` |
| `NOTEBOOK_PASSWORD_LOGIN` | Default notebook-wide email/password login (`true`/`false`) when unset in the UI. | `true` |
| `NOTEBOOK_FORCE_PASSWORD_LOGIN` | Emergency recovery override (`true`/`false`): forces email/password login on regardless of stored settings. | `false` |

### Account linking and security

- **Per-provider email linking**: For OIDC (`link_by_email: true`), when a user logs in with SSO for the first time and their verified email matches an existing human user, the identity is linked automatically.
- **Bot isolation**: Notebook's bot accounts (`bot == true`) are strictly isolated and cannot be authenticated or linked via external providers.
- **First-user admin**: If a new notebook is set up with SSO before any accounts are registered, the first person to sign in is automatically provisioned as the notebook administrator.
- **Standard PKCE & JWKS**: Authentication uses [Assent](https://hex.pm/packages/assent) (`Assent.Strategy.OIDC`) with PKCE (`S256`), CSRF state and nonce validation, and cryptographic ID token verification via `Assent.JWTAdapter.AssentJWT` against the provider's JWKS endpoint (supporting RSA `RS256/384/512`, ECDSA `ES256/384/512`, and `EdDSA`).

## Secrets

The notebook's secrets (a bucket's key, and the tokens and webhook secrets to come) are encrypted in the database (AES-256-GCM, with [Strongbox](https://hex.pm/packages/strongbox), `Notebook.Secrets`). The key is `NOTEBOOK_VAULT_KEY` (`openssl rand -base64 32`); without it, one is derived from `SECRET_KEY_BASE`, so a notebook needs nothing more to start. To rotate, set the new key, keep the old ones in `NOTEBOOK_VAULT_RETIRED_KEYS` (comma-separated), restart, and encrypt them again:

```sh
bin/notebook eval "Notebook.Secrets.rotate()"
```

Each secret names the key it was encrypted with, and the key derived from `SECRET_KEY_BASE` is always kept among the retired, so setting `NOTEBOOK_VAULT_KEY` for the first time needs no more. A secret no key opens any more is asked for again.

The SQLite database stays on the server's disk: on Fly.io, give it a volume.
