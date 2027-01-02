# Chathams

To start your Phoenix server:

* Run `mix setup` to install and setup dependencies
* Start Phoenix endpoint with `mix phx.server` or inside IEx with `iex -S mix phx.server`

Now you can visit [`localhost:4000`](http://localhost:4000) from your browser.

Ready to run in production? Please [check our deployment guides](https://hexdocs.pm/phoenix/deployment.html).

## Deploy

The release image is built from `Dockerfile` and published to
`ghcr.io/tomgrozev/chathams` by `.github/workflows/publish-image.yml` on a push
to `master`, on a `v*` tag, or by hand. Build it locally with:

```
docker build -t chathams .
```

Run it on a CPU-only host with Postgres reachable through `DATABASE_URL` and a
volume for scan files:

```
docker run -p 4000:4000 -v chathams-data:/data \
  -e DATABASE_URL=ecto://user:pass@host/chathams \
  -e SECRET_KEY_BASE="$(mix phx.gen.secret)" \
  -e PHX_HOST=chathams.example.com \
  -e LDAP_HOST=directory.example.com \
  -e LDAP_BASE_DN="DC=example,DC=com" \
  -e LDAP_BIND_DN="CN=chathams,OU=Service,DC=example,DC=com" \
  -e LDAP_BIND_PASSWORD=... \
  -e LDAP_CA_FILE=/run/secrets/directory-ca.pem \
  -e SMTP_RELAY=smtp.example.com \
  ghcr.io/tomgrozev/chathams:latest
```

The container's default command runs `/app/bin/migrate` before the server
starts. It creates the database when the database user has the right to do so,
then runs every pending migration; a database user without `CREATEDB` is fine
when the database already exists, because a failed creation is logged and the
migrations still run. To run the same step by hand:

```
docker run --rm -e DATABASE_URL=ecto://user:pass@host/chathams \
  ghcr.io/tomgrozev/chathams:latest /app/bin/migrate
```

### First admin

A release has no `mix`, so create the first admin through the release task.
It reads the email address and password from the environment; the password
never appears in the command line or the log:

```
docker run --rm \
  -e DATABASE_URL=ecto://user:pass@host/chathams \
  -e ADMIN_EMAIL=admin@example.com \
  -e ADMIN_PASSWORD='...' \
  ghcr.io/tomgrozev/chathams:latest /app/bin/chathams eval 'Chathams.Release.create_admin()'
```

The password must satisfy Blank's password rules (12 to 72 characters, with an
upper case letter, a lower case letter and a digit or punctuation mark). The
new user holds the `admin` role and signs in with email and password.

Secrets belong in the host's environment or secret store, never in the image.
The full contract lives in `config/runtime.exs`; the non-obvious parts are:

- `PHX_HOST` is the public host name in links and emails. The container expects
  TLS to terminate in front of it and generates `https` URLs.
- `TIME_ZONE` (default `Etc/UTC`) is the IANA zone for reminders and other
  scheduled work. The daily cron jobs run in it, so the 08:00 reminder runs at
  08:00 local time.
- `DIRECTORY_SID_ATTRIBUTE` (default `sAMAccountName`) is read once and used
  for both the Directory search and sign-in.
- AD FS is optional as a group: leave `ADFS_ISSUER` unset for local password
  sign-in only, or set it with `ADFS_CLIENT_ID` and `ADFS_CLIENT_SECRET`.
  `ADFS_SCOPES` defaults to `openid email allatclaims`; grant the application
  group the `openid`, `email` and `allatclaims` scopes. The AD FS client's
  redirect URI is `https://PHX_HOST/auth/adfs/callback`. AD FS returns the code
  in a cross-site form POST, so the state cookie is `SameSite=None` and must be
  `Secure`: the proxy in front of the container must send
  `x-forwarded-proto: https`. An AD FS user must have an `email` claim, because
  Blank requires an email when it creates or refreshes a user; add an issuance
  transform rule that issues the email claim from the `mail` attribute and
  falls back to the UPN when `mail` is empty. A person whose configured sid
  claim matches a staff sid sees the staff portal at `/`; anyone else signed in
  sees that they are not set up as staff.
- `MAIL_ADAPTER` defaults to `smtp`, which needs `SMTP_RELAY`. `SMTP_PORT`
  defaults to 587, or 465 when `SMTP_SSL=true` selects implicit TLS.
  `SMTP_TLS` (`always`, `if_available` by default, or `never`) and implicit TLS
  verify the relay certificate and host name against the system CA store.
  `SMTP_USERNAME` and `SMTP_PASSWORD` are optional and left out when empty;
  `SMTP_AUTH` defaults to `always` when a username is set, otherwise `never`.
  `local` stores mail in memory and sends nothing, so a production boot refuses
  it; use `smtp` with `SMTP_RELAY`.
- `STORAGE_BACKEND` defaults to `local`, which writes scans under
  `STORAGE_PATH` (default `/data/storage`). Set it to `s3` with
  `STORAGE_BUCKET`, `STORAGE_ACCESS_KEY_ID`, `STORAGE_SECRET_ACCESS_KEY` and,
  if the service is not AWS, `STORAGE_ENDPOINT` and `STORAGE_REGION`.

## Learn more

* Official website: https://www.phoenixframework.org/
* Guides: https://hexdocs.pm/phoenix/overview.html
* Docs: https://hexdocs.pm/phoenix
* Forum: https://elixirforum.com/c/phoenix-forum
* Source: https://github.com/phoenixframework/phoenix
