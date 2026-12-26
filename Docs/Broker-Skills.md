# Skills for OS Chat

Context manages Markdown. OS Chat owns sign-in, authorization, discovery for
Nexus, the last good copy, and every tool call. This contract is separate from
the app's note-matching skills and the normal MCP server's `read_skill`.
Only start the skills server for a trusted broker. Its five tools can read and
write the whole selected library. Never give Nexus direct write access.

## File format

Use one `skills/<slug>/SKILL.md` per skill. Slugs match `^[a-z0-9]+(?:-[a-z0-9]+)*$` and are at most 60 ASCII characters.
The file is UTF-8, at most 32,768 bytes including YAML and Markdown. For example

```markdown
---
name: den-lights
title: Morning lights
description: Use when asked for morning lighting in the den.
connection: den
tools: [set_scene]
---
Apply the morning scene and report the result.
```

Use a unique key for each field. Quote YAML strings that look like numbers,
booleans or dates. The name must match the slug. Supply a title, one or two
sentences about when to use it, and nonempty instructions. Connection and
tools are optional. Use a connection name and a list of tool names only.
Never include an address secret, credential or token, even in examples or
extension fields. Detection of common secret shapes cannot prove text safe.
It can also reject ordinary prose such as a line beginning with “Token:”.
Sentence detection uses macOS and may count abbreviations as sentence ends.
OS Chat resolves names under the authenticated owner and checks tools against
its own permissions. A skill cannot grant access.

## Local commands and stdio

Choose an existing absolute parent directory dedicated to broker data, outside
any linked vault. Context creates the `skills` child on first add. For example

```sh
root="$(mktemp -d)"
contextctl --skills-root "$root" add den-lights < SKILL.md
contextctl --skills-root "$root" list
contextctl --skills-root "$root" read den-lights
contextctl --skills-root "$root" update den-lights "$revision" < edited.md
contextctl --skills-root "$root" remove den-lights "$new_revision"
contextctl --skills-root "$root" mcp
```

Use the revision returned by the preceding read or write. CLI stdout is JSON.
MCP uses the same object in structuredContent and JSON text in content.

| Tool | Required string arguments | Result |
| --- | --- | --- |
| skills_list | none | skills array of summaries and invalid array of {name, error} |
| skills_read | slug | skill summary and source |
| skills_add | slug, source | skill summary |
| skills_update | slug, expected, source | skill summary |
| skills_remove | slug, expected | removed true |

A malformed or duplicate entry is listed once in `invalid`. Keep its previous
verified copy marked stale. Never choose one of several files by name. Stray
files at the folder root are ignored. Incomplete searches and transport errors
fail the whole operation.

Summaries carry name, title, description, optional connection, tools and
revision. The revision is lowercase SHA-256 hex over the exact bytes including
line endings and any final newline. Send the complete source. Edit the returned
text in place to keep unknown YAML fields. Dropping an extension key fails with
`missingExtension`. A duplicate add, stale revision or ambiguous Drive path
returns `conflict`. Fetch again and resolve with the user. Never retry a stale
write blindly. CLI errors exit nonzero. MCP tool failures set `isError`.

## Google Drive v3

1. OS Chat requests only [drive.file](https://developers.google.com/workspace/drive/api/guides/api-specific-auth)
   with its OAuth client. The user consents in OS Chat. Both sides must use that
   same client because file access is app-specific. Keep any refresh credential
   in OS Chat's encrypted owner-scoped connection. Context has no OAuth client.
2. Through that grant the broker creates a dedicated `skills` folder in the
   user's Drive, or selects an existing one available to that app. Bind its ID
   to this owner and connection. All slug folders and files must be accessible
   to that same app. A shared folder name alone is insufficient.
3. Substitute `--drive-skills FOLDER_ID` for `--skills-root DIR`. Pass a private
   inherited pipe or socket on descriptor 3. Write one UTF-8 JSON object with
   `scopes` (array containing only the full drive.file scope URL) and
   `accessToken` (short-lived string), then close the writing end. Never use
   arguments, environment, logs, disk or MCP parameters for the token. Restart
   the process with a fresh grant on expiry. A Swift host can instead inject
   the async accessToken provider into SkillLibrary for each request.
4. List metadata, select by description, read the chosen source and check its
   hash. For edits obtain authorization and send the revision reviewed. Serialize
   writes per owner and slug. Refresh the cached version only after success.

Drive allows duplicate names. Context checks all pages and rejects ambiguity.
For replacement or trash, Context checks the expected hash, reopens the path,
compares file ID and exact bytes, sends If-Match when a strong ETag is present,
and verifies the result by reading again. A 412 is a conflict. Drive has no
atomic content hash comparison. An external edit between the final read and
PATCH may be overwritten even if verification succeeds. Concurrent creates may
leave duplicates requiring reconciliation. Local writers share a directory
lock. Uncoordinated external editors can also race local writes.

On network, grant, validation or incomplete-list failures, OS Chat retains its
last verified copy for that owner, marks it stale, and reports unsaved edits.
Never replace the catalog with an empty result on error. Both `unavailable` and `conflict` can follow a successful write if
verification fails. Reconcile uncertain writes by reading again on reconnect before retrying. Never bypass a revoked
tool connection. This cache and sign-in flow belong to OS Chat and are outside
the Context implementation. Live Drive behavior still needs a consented check.


## Deployment boundary

The CLI runs on macOS. A Linux OS Chat container cannot spawn it directly.
For a first integration run the broker worker on a Mac and connect it to
OS Chat over an authenticated, owner-bound channel. Keep stdio private.
For a Linux-native worker, extract the skills target from the app dependencies,
port Darwin file operations and CryptoKit, and add Linux transport tests.
Neither deployment is part of the Context CLI.
