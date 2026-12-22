# Security audit, 2026-12-22

| | |
| --- | --- |
| Scope | Application code, page assets, dependencies, Nginx and systemd configuration in this repository, Git history |
| Starting revision | `396375c` |
| Not in scope | The host, Cloudflare settings, the Postgres server, other sites on the machine |
| Live system | Read-only checks. No load, no writes, no configuration changes |

## Method

- Read every route from input to storage and back.
- Requests with malformed, oversized and ambiguous input, against the app and through a private Nginx instance running the repository configuration.
- Load tests under the production CPU and memory limits, in a separate process.
- Every version in `Manifest.toml` checked against the [OSV](https://osv.dev) Julia database. As a control, HTTP.jl 1.10.15 was looked up too and returned its known advisories.
- Pattern search for credentials over the whole Git history, excluding `Manifest.toml` and vendored code.

## Fixed

| # | Severity | Finding | Fix |
| --- | --- | --- | --- |
| 1 | High | **HTTP.jl 1.11.0 has 14 published advisories**, all fixed in 2.4.0. The one that matters most here is [JLSEC-2026-618](https://osv.dev/vulnerability/JLSEC-2026-618): the server accepted ambiguous request framing, which allows request smuggling behind a proxy. This app runs behind Nginx and Cloudflare. Several of the others concern parts it does not use (WebSockets, cookies, file server, HTTP client). | HTTP.jl 2, with other dependencies updated in the same step. `test/server.jl` sends ambiguous requests over a real socket and checks that none yields a second request. Cleartext HTTP/2 is switched off. |
| 2 | Medium | Job tokens came from Julia's default generator, which is fast but predictable. They guard access to a job's full input and result. | Tokens come from the operating system's generator (`RandomDevice`). |
| 3 | Medium | Memory could reach the service limit: the live process had peaked at its 700 MB cap. | One BLAS thread and a 500 MB heap hint. The peak after heavy use, measured under the service limits, was 408 MB instead of 516 MB. |
| 4 | Medium | New picture and simulation routes are expensive by nature, so they needed limits from the start. | One computation at a time, at most 32 waiting (then `503`), a pixel and iteration budget per picture, a 24 MB cache, strict parameters. Nginx allows 20 requests/s with a burst of 60, and 16 parallel ones per visitor. |
| 5 | Low | The Content-Security-Policy allowed inline styles. | Removed. A browser test loads every page under the policy from `nginx/julia.micutu.com`. |
| 6 | Low | The app had no limits of its own on request size and relied on Nginx. | 32 KB for headers and 4 KB for bodies, enforced before the handler runs. |
| 7 | Low | `HEAD` requests returned `404`, so uptime monitors saw the site as down. | `HEAD` answers like `GET`, without the body. |
| 8 | Info | The repository's Nginx file had drifted from the live one. Installing it would have undone live changes. | Synchronised first, then changed. |

## Checked, no problem found

- **SQL injection**: every query uses bound parameters.
- **Cross-site scripting**: values from the URL are parsed as numbers or matched against fixed names before they reach a page.
- **Path traversal**: assets are looked up in a table built at startup. No request path reaches the file system.
- **Access to jobs**: the full job needs its token; the public lists contain summaries only.
- **Secrets**: none found in Git history. `.env` is ignored and has mode `600`.
- **Exposure**: the app accepts only `127.0.0.1` as its address, and Nginx only accepts traffic from Cloudflare.
- **Service sandbox**: no capabilities, read-only file system, network limited to localhost.

## Open

| Severity | Item | Assessment |
| --- | --- | --- |
| Low | OSV lists 150 advisories for libraries that ship inside Julia 1.12.6 (mainly OpenSSL and curl). They cannot be updated through `Manifest.toml`. | Low exposure: TLS ends at Nginx, and the service can only reach localhost, so it never talks to an outside server. The zlib advisory is about `gz*` file functions, which this app does not call. This was judged by reading how the libraries are used, not advisory by advisory. Julia 1.12.7 only moves OpenSSL to 3.5.6 and leaves the rest as is, so upgrading helps a little and is not urgent. **Recommended:** follow Julia patch releases. |
| Low | Two Kerberos advisories have no fixed version yet. The library comes with the Postgres client. | Only used for Kerberos logins, which this service does not use. |
| Low | Job tokens are stored as plain text. | Whoever can read the database can already read the jobs they protect. Hashing them would add little. |
| Info | `/health` publishes queue length, thread count and storage type. | Useful for monitoring and harmless on its own. |
