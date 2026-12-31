# app-web — Session Web App

A small but complete web application: register, sign in, post to a feed, upload a
file. Sessions are signed cookies, every state-changing form carries a CSRF
token, every page is rendered by the template engine with escaping on, and the
test suite drives the whole flow over a real socket with a cookie jar.

## Routes

| Method | Path | What happens |
| --- | --- | --- |
| `GET` | `/health` | `200` `{"status":"ok","service":"app-web","users":N}` |
| `GET` | `/` | feed: posts (newest first), post form when signed in |
| `GET` | `/register` | registration form, carries a CSRF token |
| `POST` | `/register` | creates the user, signs them in, `302 /` |
| `GET` | `/login` | sign-in form, carries a CSRF token |
| `POST` | `/login` | `302 /` on success, `401` on a wrong name or password |
| `POST` | `/logout` | destroys the session, `302 /login` |
| `POST` | `/posts` | creates a post (signed in only), `302 /` |
| `GET` | `/uploads` | upload list, file form when signed in |
| `POST` | `/upload` | `multipart/form-data`, stores the bytes, `302 /uploads/<id>` |
| `GET` | `/uploads/:id` | one upload: filename, size, full hex of the stored bytes |
| any other path | — | `404` |

## Run it

```
scripts/build.ps1                      # or scripts/build.sh
tllvm build/app.tllbc 18080            # then open http://127.0.0.1:18080/
```

| Setting | Default | Meaning |
| --- | --- | --- |
| argv[2] | `18080` | listening port on `127.0.0.1` |
| `TLL_APP_DATA` | `data` | directory for `app.db`, `sessions/`, `uploads/` |
| `TLL_APP_SESSION_KEY` | a development key | signing key for session cookies and CSRF tokens |

Set `TLL_APP_SESSION_KEY` to a real secret before this leaves your machine: the
default is written in the source, so anyone with the source can mint a session
cookie for any id.

## Data

| Where | What |
| --- | --- |
| `data/app.db` | SQLite: `users(id, name, salt, pass_hash, created_at)`, `posts(id, user_id, body, created_at)`, `uploads(id, user_id, filename, size, hex_path, created_at)` |
| `data/sessions/<id>.json` | one file per session; the cookie is `<id>.<hmac-sha256(id)>` |
| `data/uploads/<n>-<name>.hex` | the exact bytes of an upload, as hex |

Uploads are stored as hex rather than as the file itself because `fs.writeFile`
takes a string and TLL strings are NUL-terminated: a PNG's ninth byte is `0x00`,
so a text write would truncate it. Hex is lossless, and it lets a test compare
what landed on disk with what the client sent.

## Layout

| File | Purpose |
| --- | --- |
| `src/main.tll` | where state lives (`data/`, database, session store, port), then hands the router to the host |
| `src/routes.tll` | every handler: session resolution, CSRF check, validation, write, redirect |
| `src/store.tll` | schema and the queries; all values go through `db` parameters |
| `src/views.tll` | pages as templates; `{{ }}` escapes, the layout is the only `{{{ }}}` |
| `src/auth.tll` | salt, iterated HMAC stretch, constant-time verify, input rules |
| `vendor/*.tll` | vendored copies of `stdlib/{httpd,session,db,template,string}.tll` |

## What is not here

- **No bcrypt/scrypt/argon2.** `auth_hashPassword` is a 1000-round HMAC-SHA256
  stretch. It is slow enough to be honest in a demo and much too fast to be a
  real password store. Replace it with a memory-hard KDF before production.
- **No password reset, no email, no rate limiting on login.** There is nothing
  in this template that slows a password guess down, and no third-party sender.
- **No authorization beyond "signed in".** Every signed-in user may post and
  upload; there are no roles.
- **No file size policy of its own.** The request body limit is the host's
  `max_body` (1 MiB by default), and the upload path does not add a second one.
- **The end-to-end flow is in `scripts/test.ps1`, not in `scripts/test.sh`.** The
  bash script runs the unit suites; the socket flow is one implementation, on the
  platform the gate actually runs.

## Tests

```
scripts/test.ps1
```

Unit suites (`tests/unit/*.test.tll`) are compiled and run by the real compiler:
`auth.test.tll` (password storage, input rules), `store.test.tll` (schema and
queries against a real SQLite database), `views.test.tll` (escaping in every
page). The end-to-end phase starts the built binary on a free port, keeps a
cookie jar, and asserts the whole flow: anonymous feed, register, post, refusal
without CSRF, upload of 16 bytes that include `0x00`, the byte-for-byte hex in
the detail page and in the stored file, logout, wrong password, right password.

`tests/cases.json` is the behavioural case the template gate runs separately: a
live server, five requests, status codes, content types and the `/health` body.
