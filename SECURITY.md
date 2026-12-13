# Security policy

## Supported versions

| Version | Supported |
| --- | --- |
| 0.6.x (latest) | Yes |
| Older than 0.6 | No |

Only the latest release receives fixes. Update with `rokit add arthurffht/umbilical`, or download the release from
github.com/arthurffht/umbilical/releases.

## Reporting a vulnerability

Do not open a public issue, discussion or pull request for a vulnerability. Report it privately through GitHub's
Security Advisories: on github.com/arthurffht/umbilical, open the Security tab and choose "Report a vulnerability".
That creates a private draft that only you and the maintainer can see.

Please include:

- The Umbilical version (`umbilical version`) and the platform.
- The Studio version, when the plugin is involved.
- What an attacker can do, and what they need first (local access, a malicious project file, an untrusted MCP client).
- Steps to reproduce, with a minimal project or file when possible.
- Logs or a proof of concept. Remove credentials and personal file paths.

We aim to acknowledge a report within 7 days, give an initial assessment within 14 days, and agree on disclosure with
you before details are published. Please allow time for a fix and a release note.

## Scope

Umbilical is a set of local tools, so these areas matter most:

- **Local server.** `umbilical serve` binds to `127.0.0.1` and is not meant to be reachable from another machine.
  A server that listens beyond the loopback interface, or accepts changes from a non-local origin, is in scope.
- **Studio plugin.** The plugin applies the changes that server sends. A crafted message that makes the plugin write
  outside the project tree, run code, or break out of the plugin sandbox is in scope.
- **MCP server.** `umbilical mcp` can run Luau in Studio (`umbilical_eval`, `umbilical_playtest`) and change the
  DataModel, so MCP clients should be trusted programs on your machine. A malicious client is not a vulnerability by
  itself; a missing check that lets a client do more than the documented tools allow is.
- **Credentials.** API keys, cookies and `.ROBLOSECURITY` values must never be stored in project files or committed.
  Never put them in a report. Local build, serve, test and MCP do not need them.

Out of scope: vulnerabilities in Roblox Studio, Rojo, Lune or Rokit themselves (report those upstream) and issues that
require an already compromised machine.
