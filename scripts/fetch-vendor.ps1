# fetch-vendor.ps1 --
#   Download the vendor archives into vendor/ and verify each one before it is
#   allowed to touch the build trees. The rows come from vendor/manifest.json,
#   which publishes them in docs/SOURCES.md.
#
#   Why this exists: vendor/ is not in git (67.65 MB, .gitignore), so the
#   manifest plus this script are the whole interface between "public repository"
#   and "buildable from source". A wrong archive that reaches the trees does not
#   report itself as a download failure -- it shows up much later as an
#   incomprehensible configure error far from the cause, which is the same
#   class of problem as a missing MSYSTEM (see docs/ENVIRONMENT.md).
#
#   Verification is threefold per row: size, SHA-256, and readability as an
#   archive with the expected top-level entry. The third one is not
#   decoration. https://www.dyncall.org/pub/dyncall-0.9.tar.gz answers
#   HTTP 200 with Content-Type: text/html and Content-Length: 0, so checking
#   the status code alone lets an HTML page into the build; the size check
#   would catch it but would not name the reason.
#
#   Transport is curl.exe, deliberately: downloads.sourceforge.net returns
#   403 to a browser User-Agent, and the measured-good configuration is "no
#   custom UA" (docs/SOURCES.md, "Known-bad URLs"). Invoke-WebRequest would
#   put a WindowsPowerShell UA on the wire and prdownloads.sourceforge.net
#   is 403 for everything, so neither default nor fallback belongs here.
#
#   Four upstreams are MOVABLE git branches (tktreectrl, mpexpr, itk,
#   TclReadLine). By default this script fetches the branch form, which is
#   byte-identical to what the shipped kits were built from. -UsePins fetches
#   the commit-pinned form instead: same files (verified per-file for all
#   four), different bytes, because GitHub names the top-level directory
#   after the ref it archived. Both digests are recorded in docs/SOURCES.md,
#   so switching forms means updating the table, not hitting a false reject.
#
#   Usage:
#     scripts\fetch-vendor.ps1                 # fetch what is missing or bad
#     scripts\fetch-vendor.ps1 -VerifyOnly     # check vendor/ , download nothing
#     scripts\fetch-vendor.ps1 -UsePins        # prefer the immutable commit form
#     scripts\fetch-vendor.ps1 -Force          # re-download even a good copy
#     scripts\fetch-vendor.ps1 -Root D:\other  # repo root override
#
#   Exit code 0 only if every row is present and verified.
#
#   ASCII-only, CRLF (docs/CONVENTIONS.md rule for .ps1).

param(
    [string]$Root = '',
    [switch]$VerifyOnly,
    [switch]$UsePins,
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# $PSScriptRoot is not populated during parameter binding on Windows
# PowerShell 5.1, so the root is resolved in the body, not in param().
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
$Vendor = Join-Path $Root 'vendor'
$Curl   = Join-Path $env:SystemRoot 'System32\curl.exe'

# The shared manifest reader. Dot-sourced from THIS repository (the helper is
# code), while the manifest it reads is the one under -Root (the data) -- see
# the note above Read-ManifestRows.
. (Join-Path $PSScriptRoot 'vendor-manifest.ps1')

function Get-ShaHex([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLower()
}

function Test-ArchiveShape([string]$Path, [string]$Kind, [string]$Top) {
    # '' when the bytes really are an archive of the expected shape,
    # otherwise the reason. See the header note on the 200/HTML trap.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if ($Kind -eq 'zip') {
        try {
            $zr = [System.IO.Compression.ZipFile]::OpenRead($Path)
            try { $names = @($zr.Entries | ForEach-Object { $_.FullName }) } finally { $zr.Dispose() }
        } catch { return 'not a readable zip: ' + $_.Exception.GetType().Name }
        if ($names.Count -eq 0) { return 'zip lists no entries' }
    } else {
        $flag = if ($Kind -eq 'txz') { 'tJf' } else { 'tzf' }
        $names = & tar "-$flag" $Path 2>$null
        if ($LASTEXITCODE -ne 0) { return 'tar -' + $flag + ' failed (rc=' + $LASTEXITCODE + ')' }
        if (@($names).Count -eq 0) { return 'archive lists no entries' }
    }
    if ($Top) {
        $pat = $Top + '*'
        if (-not (@($names | Where-Object { $_ -like $pat }).Count)) {
            return 'no "' + $Top + '" inside; first entry is "' + @($names)[0] + '"'
        }
    }
    return ''
}

# The rows live in vendor/manifest.json, the single source of the vendor
# versions, digests and unpack layout (docs/NOTES.md section 12). They used to be
# an inline $Rows table here, which made this file one of three authorities and
# left source-parity.ps1 parsing PowerShell with a regex. The manifest is read
# from the repository being verified (-Root), not from the one this file lives in.
#
# The manifest is read through the shared reader (scripts/vendor-manifest.ps1),
# so a missing file, an unreadable JSON and a manifest with no rows are NAMED
# errors here as everywhere else. Note the two roots: the HELPER is the one
# next to this script -- it is code -- while the MANIFEST is the one under -Root
# -- it is data, and -Root may be a different checkout entirely.
#
# Row fields kept in the old short spelling so the verification loop below reads
# unchanged:
#   c component  f filename in vendor/  k kind  u URL  d sha256  s size
#   t expected top-level entry inside the archive: layout.top + '/' when the row
#     pins one, '' otherwise. The empty case is deliberate on movable rows
#     (GitHub names the archive top after the ref, so the branch and the pinned
#     form differ) and on TWAPI (its tag is v5.2 while its file is 5.2.0). Size
#     and digest already imply the shape, so nothing weakens.
#   movable  pu/pd/pss  the commit-pinned form, present on movable rows only
function Read-ManifestRows {
    $m = Get-VendorManifest -Root $Root -ManifestRel 'vendor/manifest.json'
    $out = @()
    foreach ($a in @($m.archives)) {
        $top = ''
        if ($a.layout.top) { $top = $a.layout.top + '/' }
        $row = @{
            c = $a.component; f = $a.file; k = $a.kind; t = $top
            u = $a.url; d = $a.sha256; s = [int]$a.size
            movable = [bool]$a.movable
        }
        if ($a.movable) {
            $row.pu = $a.pin_url
            $row.pd = $a.pin_sha256
            $row.pss = [int]$a.pin_size
        }
        $out += $row
    }
    return $out
}

$Rows = Read-ManifestRows
if (-not $VerifyOnly -and -not (Test-Path $Curl)) {
    throw 'curl.exe not found at ' + $Curl + '; see docs/SOURCES.md on transport'
}
if (-not (Test-Path $Vendor)) { New-Item -ItemType Directory -Path $Vendor | Out-Null }

'mode: ' + $(if ($VerifyOnly) { 'verify only' } else { 'fetch' }) +
    $(if ($UsePins) { ', pinned forms of movable refs' } else { '' }) +
    $(if ($Force) { ', force re-download' } else { '' })
'root: ' + $Root
'vendor: ' + $Vendor + '  (' + @(Get-ChildItem $Vendor -File -EA SilentlyContinue).Count + ' files)'
''

function Test-Local([string]$Path, [string]$Dig, [int]$Size, [string]$Kind, [string]$Top) {
    # Defined before the loop that calls it: PowerShell resolves a function
    # at execution time, so a definition placed after the loop would not
    # exist yet on the first row.
    #
    # Order matters: size is free, the digest reads the whole file, and the
    # archive listing is the slowest -- so a wrong-shaped download gets named
    # before the expensive hash of a large file, and the size mismatch that
    # the dyncall trap produces is reported without hashing 431 KB of HTML.
    $len = (Get-Item -LiteralPath $Path).Length
    if ($len -ne $Size) { return 'size ' + $len + ' B, expected ' + $Size + ' B' }
    $got = Get-ShaHex $Path
    if ($got -cne $Dig) { return 'sha256 ' + $got + ', expected ' + $Dig }
    $why = Test-ArchiveShape $Path $Kind $Top
    if ($why) { return $why }
    return ''
}

$ok = 0; $bad = 0; $missing = @()
foreach ($r in $Rows) {
    $url = $r.u; $dig = $r.d; $size = $r.s; $form = 'branch'
    if ($UsePins -and $r.movable) { $url = $r.pu; $dig = $r.pd; $size = $r.pss; $form = 'pinned' }
    $dest = Join-Path $Vendor $r.f
    # -12, not -11: the longest component name is TclReadLine at exactly 11
    # characters, so an 11-wide column leaves no separator and the verdict line
    # printed "TclReadLinebranch MISSING" (observed on a fresh clone).
    $line = ('{0,-12}' -f $r.c) + ('{0,-7}' -f $form)

    $haveGood = $false
    if ((Test-Path $dest) -and -not $Force) {
        $why = Test-Local $dest $dig $size $r.k $r.t
        if (-not $why) { $haveGood = $true }
        elseif ($VerifyOnly) { $bad++; $line += 'BAD  ' + $why; $line; continue }
    }
    if ($haveGood) { $ok++; $line += 'ok (verified local copy)'; $line; continue }
    if ($VerifyOnly) {
        # NOT $bad++: an absent archive is not a bad archive. Counting it twice
        # made the verdict read "ok 0  bad 15  missing 15" for 15 files, i.e. it
        # reported thirty problems where there are fifteen (observed on a fresh
        # clone, which is the only place this branch ever runs).
        $line += 'MISSING'; $missing += $r.f; $line; continue
    }

    # Download to a scratch name first: a half-written or wrong file must
    # never land on top of a copy that might have been good.
    $tmp = $dest + '.part'
    Remove-Item $tmp -EA SilentlyContinue
    & $Curl -sS -L --fail --retry 2 -o $tmp $url 2>$null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $tmp)) {
        $bad++; $line += 'DOWNLOAD FAILED (curl rc=' + $LASTEXITCODE + ')'; $line
        Remove-Item $tmp -EA SilentlyContinue
        continue
    }
    $why = Test-Local $tmp $dig $size $r.k $r.t
    if ($why) {
        $bad++; $line += 'REJECTED: ' + $why
        $line
        '           kept aside as ' + (Split-Path $tmp -Leaf) + ' for inspection'
        continue
    }
    Move-Item -LiteralPath $tmp -Destination $dest -Force
    $ok++; $line += 'downloaded and verified'
    $line
}

''
'verdict: ok ' + $ok + '  bad ' + $bad + '  missing ' + $missing.Count
if ($bad) { exit 1 }
if ($missing.Count) { exit 1 }
'FETCH-VENDOR OK'
exit 0
