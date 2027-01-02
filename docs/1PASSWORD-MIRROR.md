# 1Password Mirror

1Password stays the primary password manager. A copy of the whole 1Password
account lives in the self-hosted [Bitwarden Lite](services/bitwarden.md) vault
as an escape hatch for a 1Password outage, lockout or vendor exit. The options
and the reasoning are in the spike,
[#1962](https://github.com/DevSecNinja/truenas-apps/issues/1962). This page is
the runbook and collects what the first import taught us.

Every step here touches vault data, so the owner runs it. Agents never run the
1Password `op` CLI, export, import or read vault items.

## How the Copy Is Made

The copy uses the FIDO Credential Exchange Protocol (CXP) between the
1Password and Bitwarden phone apps. No export file is written, and it is the
only route that carries passkeys.

| Data | Carried by CXP |
| - | - |
| Logins, TOTP seeds, notes, custom fields, cards, identities, SSH keys | Yes |
| Passkeys | Yes |
| Archived 1Password items | **Yes**, at the end of the payload |
| Documents and file attachments | **No**, with any import route |

Each import adds items and never deduplicates them, so every rerun starts from
an empty mirror (step 2).

## Before You Start

- **Mirror account.** A dedicated Bitwarden account holds only the mirror, so
    purging it deletes nothing else. Registration is closed
    (`BW_DISABLE_USER_REGISTRATION=true`). To create a dedicated account, merge
    [#1963](https://github.com/DevSecNinja/truenas-apps/pull/1963) (open
    registration), register, then merge
    [#1964](https://github.com/DevSecNinja/truenas-apps/pull/1964) (close it
    again), deploying after each with `dccd-app bitwarden`. The first import may
    have gone into an existing account; if that account holds anything besides
    the mirror, do not use **Purge vault** on it.
- **Free account limits.** Bitwarden stores TOTP seeds on a free account but
    shows the codes only with Premium, which on a self-hosted server needs a
    paid license. In an emergency, copy a seed into an authenticator app.
- **Phone versions.** iOS 26 or later, or Android 14 or later, with both apps
    installed and the Bitwarden app signed in to `https://vault.${DOMAINNAME}`
    as the mirror account (LAN or WireGuard).

## Steps

### 1. Pre-flight Scan

The server rejects the whole import if one field is too long (see
[Field Limits](#field-limits)). Run this read-only scan first. It prints titles
and byte sizes only, never values, writes no file, and includes archived items.
Each title, field value, field label and URL is checked against its own limit
from the table below. On card, identity and similar items every field gets the
650-byte limit, because the CLI output doesn't separate their built-in fields
from custom ones; a custom field there may be flagged although it would fit.
Password history isn't checked. The scan needs the
1Password CLI signed in, takes a few minutes for about 2,000 items, and stops
with an error if any item couldn't be read.

```powershell
& {
    $ErrorActionPreference = 'Stop'
    $list = op item list --include-archive --format json
    if ($LASTEXITCODE -ne 0 -or -not $list) { throw "op item list failed (approve the 1Password prompt, or run 'op signin' first)" }
    $items = @($list | ConvertFrom-Json)
    $utf8 = [Text.Encoding]::UTF8
    $smallFieldCategories = 'CREDIT_CARD', 'IDENTITY', 'BANK_ACCOUNT', 'DRIVER_LICENSE', 'PASSPORT', 'MEMBERSHIP', 'OUTDOOR_LICENSE', 'REWARD_PROGRAM', 'SOCIAL_SECURITY_NUMBER'
    $failed = [Collections.Generic.List[string]]::new()
    $n = 0
    $rows = foreach ($it in $items) {
        $n++; Write-Progress -Activity 'Scanning 1Password (incl. archive)' -Status $it.title -PercentComplete (100 * $n / $items.Count)
        $json = op item get $it.id --include-archive --format json
        if ($LASTEXITCODE -ne 0 -or -not $json) { $failed.Add($it.title); continue }
        $i = $json | ConvertFrom-Json
        $checks = [Collections.Generic.List[object]]::new()
        $checks.Add([pscustomobject]@{ Part = 'title'; Bytes = $utf8.GetByteCount("$($i.title)"); Limit = 650 })
        foreach ($f in $i.fields) {
            $limit = if ($f.purpose -eq 'NOTES') { 7000 } elseif ($f.purpose -eq 'USERNAME' -or $f.type -eq 'OTP' -or $i.category -in $smallFieldCategories) { 650 } else { 3500 }
            $checks.Add([pscustomobject]@{ Part = "value of '$($f.label)'"; Bytes = $utf8.GetByteCount("$($f.value)"); Limit = $limit })
            $checks.Add([pscustomobject]@{ Part = "label '$($f.label)'"; Bytes = $utf8.GetByteCount("$($f.label)"); Limit = 650 })
        }
        foreach ($u in $i.urls) { $checks.Add([pscustomobject]@{ Part = 'URL'; Bytes = $utf8.GetByteCount("$($u.href)"); Limit = 7000 }) }
        foreach ($c in $checks) { [pscustomobject]@{ Title = $i.title; Vault = $i.vault.name; State = $i.state; Part = $c.Part; Bytes = $c.Bytes; Limit = $c.Limit } }
    }
    Write-Progress -Activity 'Scanning 1Password (incl. archive)' -Completed
    'Largest values:'
    $rows | Sort-Object Bytes -Descending | Select-Object -First 10 | Format-Table -AutoSize
    'Over the safe limits (fix these before importing):'
    $rows | Where-Object { $_.Bytes -gt $_.Limit } | Format-Table -AutoSize
    if ($failed.Count -gt 0) { throw "Scan incomplete: $($failed.Count) item(s) could not be read: $($failed -join ', '). Do not purge the mirror until a full scan passes." }
}
```

For each row in the second table, shorten the value, split it over two items,
or move the text into an attached file (attachments never transfer, see
above). Archiving an item does not keep it out of the export. The
`Test-PasswordMigration` function in dotfiles
([DevSecNinja/dotfiles#1294](https://github.com/DevSecNinja/dotfiles/pull/1294),
draft) will replace this scan.

### 2. Empty the Mirror (Reruns Only)

In the web vault, signed in as the mirror: **Settings → My account → Danger
zone → Purge vault**. Skip this on the first import.

### 3. Import Over CXP

- **iOS:** in 1Password, **Settings → Advanced → Start Export**, then choose
    Bitwarden. On iOS the source app starts the transfer.
- **Android:** start the import in the Bitwarden app and choose 1Password. On
    Android the target app starts the transfer.

On failure the app shows only "Import failed. There was an issue importing all
of your passwords. No data was deleted." Check Traefik's access log first
([Troubleshooting a Failed Import](#troubleshooting-a-failed-import)):

- **400 on `/api/ciphers/import`:** the server rejected the whole batch and
    wrote nothing. Fix the cause and retry.
- **No 400:** the same message also appears when a later step fails, such as
    the sync the app runs after a successful import. Items may already be in
    the mirror, so check the web vault and purge it before you retry, or the
    retry creates duplicates.

### 4. Check the Result

The app reports how many items it imported. Document items don't transfer, so
subtract the `DOCUMENT` count from the 1Password total first. If the import
count is still lower, an item was skipped on the phone without a reason. To
find it, compare the counts per type. Several 1Password categories map to one
Bitwarden type (Password, Server and Database become Login, for example), so
compare the sums. Both commands print counts only.

```powershell
op item list --include-archive --format json | ConvertFrom-Json | Group-Object category | Sort-Object Name | Format-Table Count, Name -AutoSize
```

With the Bitwarden CLI signed in to the mirror and unlocked (`BW_SESSION` set).
`bw list` reads the CLI's local cache, so sync first. Types are 1 Login,
2 Secure note, 3 Card, 4 Identity, 5 SSH key:

```powershell
bw sync
if ($LASTEXITCODE -eq 0) { bw list items | ConvertFrom-Json | Group-Object type | Sort-Object Name | Format-Table Count, Name -AutoSize } else { Write-Error 'bw sync failed; the counts would be stale' }
```

A planned script will compare titles in memory and name the missing item.

### 5. Restore Drill

Every third run, sign in to the mirror from a private browser window, open a
few critical items and check that they match 1Password. The mirror's data is
in `vault.db`, covered by the
[Bitwarden database backup](services/bitwarden.md#database-backup) and the
dataset's [snapshot, replication and off-site layers](BACKUP.md).

## Field Limits

The server checks the length of each **encrypted** value, so the plaintext
limit is lower and is counted in UTF-8 **bytes**, not characters. Accented
letters take 2 bytes, emoji and box-drawing characters 3 to 4. Limits from the
request models of server v2026.11.3:

| Field | Encrypted limit | Plaintext maximum | Keep under |
| - | - | - | - |
| Notes, each URI | 10,000 | about 7,400 bytes | 7,000 bytes |
| Password, custom field value, SSH key, password history entry | 5,000 | about 3,700 bytes | 3,500 bytes |
| Name, username, TOTP seed, custom field name | 1,000 | about 680 bytes | 650 bytes |
| Every field of a card, identity, bank account, passport or driver's license | 1,000 | about 680 bytes | 650 bytes |

Base64 blobs, such as a PFX certificate pasted into a custom field, belong in
an attachment instead.

## Troubleshooting a Failed Import

The server rejects an import as one request: any invalid field returns HTTP
400 for the whole batch, and nothing is written. Bitwarden never logs these
validation errors, at any log level: `ModelStateValidationFilterAttribute`
returns the 400 without logging, so the Bitwarden logs stay empty. The response
body names the failing field, for example `Ciphers[592].Notes`, but the phone
app doesn't show it.

Traefik's access log does record the request and the size of the response,
which is enough to count the errors. In Dozzle, open the `traefik` container and
filter on `ciphers/import`. In VictoriaLogs (see [Queries](QUERIES.md)):

```text
{host="svlnas", container="traefik"} "/api/ciphers/import"
```

The number after the status code is the response size in bytes:
`"POST /api/ciphers/import HTTP/2.0" 400 264 ...`. For Notes errors:

| Response size | Meaning |
| - | - |
| 264 bytes | One error, item index 100 to 999 |
| 265 bytes | One error, item index 1,000 or higher |
| About 105 to 110 bytes more per error | Several errors; 485 bytes is about three |

The index is the item's position in the CXP payload, not a name. Archived items
come last, so a high index points at the archive.

## First Import (2027-01-01)

iPhone on iOS 27.3.1, Bitwarden iOS 2026.12.0, Bitwarden Lite 2026.11.3.

1. 400 with 485 bytes: three notes over the limit.
2. 400 with 264 bytes after trimming notes by characters: one note was still
    over the limit in bytes.
3. 400 with 265 bytes after the byte-based scan: an archived item, which the
    scan had missed because `op item list` skips the archive without
    `--include-archive`.
4. Success: 2,103 of 2,104 items imported. One item was skipped on the phone
    without a reason and is not yet identified.

## Sources

- [bitwarden/ios#3017](https://github.com/bitwarden/ios/issues/3017): CXP
    import fails when notes are too long (open, PM-42964)
- Bitwarden server v2026.11.3 request models:
    [CipherRequestModel](https://github.com/bitwarden/server/blob/v2026.11.3/src/Api/Vault/Models/Request/CipherRequestModel.cs),
    [CipherLoginModel](https://github.com/bitwarden/server/blob/v2026.11.3/src/Api/Vault/Models/CipherLoginModel.cs),
    [CipherFieldModel](https://github.com/bitwarden/server/blob/v2026.11.3/src/Api/Vault/Models/CipherFieldModel.cs),
    [CipherSSHKeyModel](https://github.com/bitwarden/server/blob/v2026.11.3/src/Api/Vault/Models/CipherSSHKeyModel.cs)
    and
    [ModelStateValidationFilterAttribute](https://github.com/bitwarden/server/blob/v2026.11.3/src/SharedWeb/Utilities/ModelStateValidationFilterAttribute.cs)
- [Bitwarden: Import from 1Password](https://bitwarden.com/help/import-from-1password/)
    and [Integrated authenticator](https://bitwarden.com/help/integrated-authenticator/)
- [1Password: Export your data](https://support.1password.com/export/)
