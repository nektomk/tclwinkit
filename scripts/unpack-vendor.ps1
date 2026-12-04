# unpack-vendor.ps1 --
#   Expand the archives in vendor/ into the build layout described by the
#   "layout" object of each row in vendor/manifest.json. This is step 1 of
#   BUILDING.md, which used to be a manual instruction ("unpack vendor/ into the
#   fixed paths the build expects") because nothing else could be trusted to get
#   the renames right.
#
#   Why the step was not automated before: seven of the fifteen archives have a
#   top-level directory that differs from the path every build script uses
#   (twapi-5.2 vs twapi-5.2.0, mpexpr-master vs mpexpr,
#   tkdnd-tkdnd-release-test-v2.9.5 vs tkdnd-2.9.5, ...). An unpack that
#   extracts in place produces a tree that no build script can find, and the
#   failure surfaces much later as a missing-file error in a makefile. The map
#   of those renames is now data, so the step can be executed instead of
#   performed by hand.
#
#   The layout used to live in a second file, scripts/vendor-layout.json, with
#   its own archive/top/version columns that had to be kept equal to the
#   manifest by hand. Since manifest schema 2 the row carries layout.scope,
#   layout.dir, layout.chains, layout.version, layout.top or layout.top_prefix
#   and layout.provides, so this script reads the manifest and the duplicate map
#   is gone (docs/NOTES.md section 12.2). What vendor-layout.json still owns is
#   the part that is not a per-archive fact: the scopePaths templates, the
#   chain list, the marker name and the derived[] list of build-created paths.
#
#   Three properties this script is built around:
#
#     * vendor/ is never written to. The archives are read-only inputs, exactly
#       as when a person did this by hand, so a half-done run cannot corrupt a
#       fetched copy.
#
#     * Nothing is unpacked that fetch-vendor.ps1 has not verified. The run
#       starts by calling it with -VerifyOnly and refuses to continue unless it
#       exits 0, so a wrong archive cannot reach a build tree and show up later
#       as an incomprehensible configure error (the dyncall 200/HTML trap,
#       docs/SOURCES.md).
#
#     * A tree is either complete or absent. Extraction goes to a scratch
#       directory on the same volume and the result is renamed into place; the
#       marker file is written only after that rename succeeds. A run killed in
#       the middle leaves an unmarked directory, which -VerifyOnly reports and
#       which a later -Force run replaces. This is the property the manual step
#       used to claim for itself ("a half-extracted tree cannot be mistaken for
#       a fetched one") and it now holds with nobody watching.
#
#   Usage:
#     scripts\unpack-vendor.ps1                  # unpack what is missing
#     scripts\unpack-vendor.ps1 -VerifyOnly      # check the trees, write nothing
#     scripts\unpack-vendor.ps1 -Adopt           # add markers to legacy/hand-unpacked trees, after a per-file honesty check
#     scripts\unpack-vendor.ps1 -DryRun          # print the plan, touch nothing
#     scripts\unpack-vendor.ps1 -Force           # replace trees that exist
#     scripts\unpack-vendor.ps1 -Chain msvc      # one toolchain only
#     scripts\unpack-vendor.ps1 -Only tkdnd,itk  # a subset of components
#     scripts\unpack-vendor.ps1 -Root D:\other   # repo root override
#
#   Exit code 0 only when every planned destination is present and marked.
#
#   ASCII-only, CRLF (docs/CONVENTIONS.md rule for .ps1).

param(
    [string]$Root = '',
    [string]$Chain = 'both',
    [string[]]$Only = @(),
    [switch]$VerifyOnly,
    [switch]$DryRun,
    [switch]$Force,
    [switch]$Adopt
)
$ErrorActionPreference = 'Stop'
if ($Adopt -and $VerifyOnly) { throw '-Adopt writes markers; it cannot be combined with -VerifyOnly' }
if ($Adopt -and $Force)       { throw '-Adopt and -Force are alternatives: -Force re-unpacks, -Adopt only marks' }
$ProgressPreference = 'SilentlyContinue'

# powershell -File passes "-Only a,b,c" as ONE string, while -File-free
# invocation binds it as an array; normalize so both forms work.
if ($Only.Count -eq 1 -and $Only[0] -match ',') {
    $Only = @($Only[0] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
}

# $PSScriptRoot is not populated during parameter binding on Windows
# PowerShell 5.1, so the root is resolved in the body, not in param().
# Same rule as fetch-vendor.ps1.
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
$Vendor  = Join-Path $Root 'vendor'
$Build   = Join-Path $Root 'build'
$Scratch = Join-Path $Build '_unpack'
$ManifestPath = Join-Path $Vendor 'manifest.json'
$RulesPath = Join-Path $PSScriptRoot 'vendor-layout.json'
$Utf8 = New-Object System.Text.UTF8Encoding($false)

if (-not (Test-Path -LiteralPath $ManifestPath)) { throw 'manifest missing: ' + $ManifestPath }
if (-not (Test-Path -LiteralPath $RulesPath)) { throw 'layout rules missing: ' + $RulesPath }

# Two sources, one owner each. The per-archive row (archive, kind, scope, dir,
# chains, top/top_prefix, provides, adopt) comes from the manifest, which is the
# single source of vendor versions (docs/NOTES.md section 12.2); the path
# templates and the marker name come from vendor-layout.json, which no longer
# duplicates the row. Explicit UTF-8 for both: PS 5.1 falls back to the ANSI
# code page for a BOM-less file, and the manifest is BOM-less by rule.
# The manifest is read through the shared reader (scripts/vendor-manifest.ps1),
# so the error handling -- a missing file, an unreadable JSON, a manifest with
# no archives -- is the same everywhere and is NAMED. The rules file is read
# here directly: it is not the manifest, and the helper only exposes the
# manifest.
. (Join-Path $PSScriptRoot 'vendor-manifest.ps1')
$Manifest = Get-VendorManifest -Root $Root
$Layout = Get-VendorRules -Root $Root
$ScopePaths = $Layout.rules.scopePaths
$MarkerName = $Layout.rules.marker
if (-not $ScopePaths -or -not $MarkerName) { throw 'layout rules incomplete (scopePaths/marker): ' + $RulesPath }

# The rows are projected onto the shape the rest of this file already used
# (component/archive/kind/top/top_prefix/scope/dir/chains/provides/adopt), so
# nothing below has to know where they came from. A missing layout block is a
# hard error rather than a skipped row: a silently dropped archive is a tree
# that never gets unpacked and fails much later in a makefile.
function Read-LayoutRows($m) {
    $out = @()
    foreach ($a in @($m.archives)) {
        if (-not $a.layout) { throw 'manifest row ' + $a.component + ' has no layout object' }
        $L = $a.layout
        foreach ($k in @('scope', 'dir')) {
            if (-not $L.$k) { throw 'manifest row ' + $a.component + ' has no layout.' + $k }
        }
        # pscustomobject, not a hashtable: the helpers below ask
        # $Entry.PSObject.Properties.Name whether a row carries 'chains', 'top',
        # 'top_prefix', 'provides' or 'adopt', and a hashtable answers that with
        # its own four methods -- so a hashtable row looks like it has no chains
        # and every core/ext row throws 'needs a chain but the entry has none'.
        # Built as an ordered dictionary and cast at the end, because a
        # pscustomobject rejects a property assignment after construction.
        $h = [ordered]@{
            component = $a.component; archive = $a.file; kind = $a.kind
            scope = $L.scope; dir = $L.dir
        }
        if ($L.chains) { $h['chains'] = @($L.chains) }
        if ($L.top) { $h['top'] = $L.top }
        if ($L.top_prefix) { $h['top_prefix'] = $L.top_prefix }
        if ($L.provides) { $h['provides'] = @($L.provides) }
        if ($L.adopt) { $h['adopt'] = $L.adopt }
        $out += [pscustomobject]$h
    }
    return $out
}
$Rows = Read-LayoutRows $Manifest

function Get-ShaHex([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLower()
}

function Get-DestPaths($Entry) {
    # A common entry has no chains key: it is one tree shared by both toolchains.
    # core/ext entries carry the chains they are unpacked for. scopePaths are
    # repo-relative ("build/{chain}"), so they hang off $Root, not off $Build --
    # joining them to $Build produced build\build\msvc.
    $base = $ScopePaths.($Entry.scope)
    if ($null -eq $base -or $base -eq '') { throw 'unknown scope "' + $Entry.scope + '" for ' + $Entry.component }
    $sep = [System.IO.Path]::DirectorySeparatorChar
    $out = @()
    if ($Entry.PSObject.Properties.Name -contains 'chains') {
        foreach ($ch in @($Entry.chains)) {
            $rel = ($base -replace '\{chain\}', $ch) -replace '/', $sep
            $out += [pscustomobject]@{ dest = (Join-Path (Join-Path $Root $rel) $Entry.dir); chain = $ch }
        }
    } else {
        if ($base -match '\{chain\}') { throw 'scope ' + $Entry.scope + ' needs a chain but the entry has none' }
        $rel = $base -replace '/', $sep
        $out += [pscustomobject]@{ dest = (Join-Path (Join-Path $Root $rel) $Entry.dir); chain = '' }
    }
    return $out
}

function Test-TopName($Entry, [string]$Name) {
    # '' when $Name is the top-level directory the map expects, else the reason.
    # Fixed-top entries must match exactly. Movable entries carry top_prefix
    # instead of top, because on GitHub the ref name IS the directory name:
    # tktreectrl-main/ (branch form) and tktreectrl-<sha>/ (commit-pinned form)
    # are both correct, and a fixed top would reject whichever form
    # fetch-vendor.ps1 did not measure. Same reason that script leaves t='' on
    # those rows (docs/SOURCES.md, "movable git refs").
    $props = $Entry.PSObject.Properties.Name
    if ($props -contains 'top') {
        if ($Name -eq $Entry.top) { return '' }
        return 'top "' + $Name + '", map says "' + $Entry.top + '"'
    }
    if ($props -contains 'top_prefix') {
        $pfx = $Entry.top_prefix
        if ($Name.Length -gt $pfx.Length -and $Name.StartsWith($pfx, [System.StringComparison]::Ordinal)) { return '' }
        return 'top "' + $Name + '", map requires prefix "' + $pfx + '"'
    }
    return 'entry ' + $Entry.component + ' has neither top nor top_prefix'
}

function Test-Dest([string]$Dest, $Entry, [string]$ArchiveSha) {
    # Returns '' when the tree is present and marked from this very archive,
    # otherwise the reason it is not usable.
    if (-not (Test-Path -LiteralPath $Dest)) { return 'MISSING' }
    $files = @(Get-ChildItem -LiteralPath $Dest -Recurse -File -Force -EA SilentlyContinue)
    if ($files.Count -eq 0) { return 'EMPTY (no files)' }
    $markPath = Join-Path $Dest $MarkerName
    if (-not (Test-Path -LiteralPath $markPath)) { return 'UNMARKED (' + $files.Count + ' files, no ' + $MarkerName + ')' }
    $mark = $null
    try { $mark = Get-Content -LiteralPath $markPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return 'marker unreadable' }
    if ($mark.component -ne $Entry.component) { return 'marker names ' + $mark.component }
    if ($mark.archive -ne $Entry.archive) { return 'marker names ' + $mark.archive }
    # No schema check on purpose. The field records which file described the row
    # when the tree was unpacked (1 = vendor-layout.json, 2 = the manifest), so
    # trees unpacked before the move carry 1 and stay valid: nothing about the
    # bytes changed. It is provenance, not a compatibility gate.
    $why = Test-TopName $Entry $mark.top
    if ($why) { return $why }
    if ($mark.sha256 -ne $ArchiveSha) { return 'marker sha ' + $mark.sha256.Substring(0, 12) + '..., vendor is ' + $ArchiveSha.Substring(0, 12) + '...' }
    # The Tcl tree carries the eight pkg directories that have no archive of
    # their own; if they are absent, the entry that provides them is a lie.
    if ($Entry.PSObject.Properties.Name -contains 'provides') {
        foreach ($p in @($Entry.provides)) {
            $sub = Join-Path (Join-Path $Dest 'pkgs') $p
            if (-not (Test-Path -LiteralPath $sub)) { return 'provided dir absent: pkgs\' + $p }
        }
    }
    return ''
}


function Test-AdoptTree([string]$Dest, $Entry, [string]$ArchiveSha) {
    # Returns an object { ok; top; why } . ok=$true means the existing
    # UNMARKED tree is honestly the unpack of this archive: patch differences
    # declared in patches.json (file, and rename_file from/to both sides) and
    # replacements declared in adopt.replaced are tolerated, and
    # adopt.optional_missing tolerates absence of build-regenerated files
    # (e.g. tclIndex). The archive is still extracted so "top" is the real top
    # name the marker must record, and every other archive file is
    # byte-compared. Patch/replace/optional paths use '/' separators like the
    # JSON does; tree-relative paths are normalized to '/' before comparing.
    $files = @(Get-ChildItem -LiteralPath $Dest -Recurse -File -Force -EA SilentlyContinue)
    if ($files.Count -eq 0) { return @{ ok = $false; why = 'EMPTY (no files)' } }
    $patch = Join-Path $Root 'patches\patches.json'
    $set = @{}
    $renames = @{}
    if (Test-Path -LiteralPath $patch) {
        $pm = Get-Content -LiteralPath $patch -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($en in @($pm.entries)) {
            if ($en.component -ne $Entry.component) { continue }
            if ($en.file) { $set[$en.file] = $true }
            if ($en.rename_file -and $en.rename_file.to) {
                $set[$en.rename_file.to] = $true
                if ($en.rename_file.from) { $renames[$en.rename_file.from] = $en.rename_file.to }
            }
        }
    }
    $optional = @()
    if ($Entry.PSObject.Properties.Name -contains 'adopt') {
        if ($Entry.adopt.PSObject.Properties.Name -contains 'optional_missing') {
            $optional = @($Entry.adopt.optional_missing)
        }
        if ($Entry.adopt.PSObject.Properties.Name -contains 'replaced') {
            foreach ($r in @($Entry.adopt.replaced)) { $set[$r] = $true }
        }
    }
    $sc = Join-Path $Scratch ('adopt-' + $Entry.component + '-' + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path $sc | Out-Null
    try {
        $archPath = Join-Path $Vendor $Entry.archive
        if ($Entry.kind -eq 'zip') {
            [System.IO.Compression.ZipFile]::ExtractToDirectory($archPath, $sc)
        } else {
            $flag = if ($Entry.kind -eq 'txz') { '-xJf' } else { '-xzf' }
            & tar $flag $archPath '-C' $sc 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { return @{ ok = $false; why = 'archive not extractable: ' + $Entry.archive } }
        }
        $tops = @(Get-ChildItem -LiteralPath $sc -Directory)
        if ($tops.Count -ne 1) { return @{ ok = $false; why = 'archive has ' + $tops.Count + ' top-level dirs' } }
        $whyTop = Test-TopName $Entry $tops[0].Name
        if ($whyTop) { return @{ ok = $false; why = $whyTop } }
        $refRoot = $tops[0].FullName
        $refFiles = @(Get-ChildItem -LiteralPath $refRoot -Recurse -File -Force)
        $missing = @()
        $changed = @()
        foreach ($rf in $refFiles) {
            $rel = $rf.FullName.Substring($refRoot.Length).TrimStart('\', '/').Replace('\', '/')
            $tf = Join-Path $Dest $rel
            if (-not (Test-Path -LiteralPath $tf)) {
                if ($renames.ContainsKey($rel)) {
                    $tn = Join-Path $Dest ($renames[$rel].Replace('/', '\'))
                    if (Test-Path -LiteralPath $tn) { continue }
                }
                if (-not ($optional -contains $rel)) { $missing += $rel }
                continue
            }
            if ($set.ContainsKey($rel)) { continue }
            $ha = (Get-FileHash -LiteralPath $rf.FullName -Algorithm SHA256).Hash
            $hb = (Get-FileHash -LiteralPath $tf -Algorithm SHA256).Hash
            if ($ha -ne $hb) { $changed += $rel }
        }
        if ($missing.Count -or $changed.Count) {
            $why = @()
            if ($missing.Count) { $why += 'missing ' + $missing.Count + ': ' + (($missing | Select-Object -First 5) -join ', ') }
            if ($changed.Count) { $why += 'changed ' + $changed.Count + ': ' + (($changed | Select-Object -First 5) -join ', ') }
            return @{ ok = $false; why = ($why -join '; ') }
        }
        return @{ ok = $true; top = $tops[0].Name; why = '' }
    } finally {
        if (Test-Path -LiteralPath $sc) { Remove-Item -LiteralPath $sc -Recurse -Force -EA SilentlyContinue }
    }
}
# ---------------------------------------------------------------- the plan ---
$plan = @()
foreach ($e in $Rows) {
    if ($Only.Count) {
        $want = $false
        foreach ($o in $Only) { if ($o -ieq $e.component) { $want = $true; break } }
        if (-not $want) { continue }
    }
    foreach ($d in (Get-DestPaths $e)) {
        # A shared (common-scope) tree has no chain, so -Chain keeps it: both
        # toolchains read the same tcllib tree.
        if ($Chain -ne 'both' -and $d.chain -ne '' -and $d.chain -ne $Chain) { continue }
        $plan += [pscustomobject]@{ entry = $e; dest = $d.dest; chain = $d.chain }
    }
}
if ($plan.Count -eq 0) { throw 'the plan is empty: -Only/-Chain matched nothing in the manifest' }

# Two rows landing on one destination is a manifest defect, not a plan: the
# second unpack would replace the first tree while both markers claim their own
# component, and the build would then read one component's files under another's
# name. Checked on the full plan, before -Only/-Chain can hide the pair, because
# the collision is a property of the manifest and not of this run.
$seen = @{}
foreach ($p in $plan) {
    $key = $p.dest.ToLowerInvariant()
    if ($seen.ContainsKey($key) -and $seen[$key] -ne $p.entry.component) {
        throw ('manifest defect: ' + $seen[$key] + ' and ' + $p.entry.component + ' both unpack to ' + $p.dest)
    }
    $seen[$key] = $p.entry.component
}

'mode: '    + $(if ($DryRun) { 'dry run' } elseif ($VerifyOnly) { 'verify only' } elseif ($Adopt) { 'adopt' } else { 'unpack' }) + $(if ($Force) { ', force' } else { '' })
'root: '    + $Root
'manifest: ' + $ManifestPath + '  (schema ' + $Manifest.schema + ', ' + $Rows.Count + ' rows)'
'rules: '   + $RulesPath + '  (schema ' + $Layout.schema + ', path templates and marker)'
'plan: '    + $plan.Count + ' tree(s)'
''

if ($DryRun) {
    foreach ($p in $plan) {
        '{0,-12} {1,-7} {2}' -f $p.entry.component, $(if ($p.chain) { $p.chain } else { 'shared' }), $p.dest
    }
    ''
    'DRY RUN DONE (nothing written)'
    exit 0
}

# ----------------------------------------------------- precondition: vendor ---
if (-not $VerifyOnly) {
    $fv = Join-Path $PSScriptRoot 'fetch-vendor.ps1'
    if (-not (Test-Path -LiteralPath $fv)) { throw 'fetch-vendor.ps1 not found: ' + $fv }
    'precondition: fetch-vendor.ps1 -VerifyOnly'
    $fvOut = @(& $fv -VerifyOnly -Root $Root 2>&1 | Out-String -Stream)
    $fvRc = $LASTEXITCODE
    foreach ($l in $fvOut) { if ($l -match '^(verdict|FETCH-VENDOR)') { '            ' + $l } }
    if ($fvRc -ne 0) {
        'PRECONDITION FAILED: fetch-vendor.ps1 -VerifyOnly rc=' + $fvRc + ' for'
        '                   vendor dir: ' + (Join-Path $Root 'vendor')
        '                   (a throwaway -Root needs its own copy of vendor/)'
        '                   refusing to unpack'
        exit 1
    }
    ''
}

# ------------------------------------------------------------------- run ---
Add-Type -AssemblyName System.IO.Compression.FileSystem
$ok = 0; $skipped = 0; $failed = @()
foreach ($p in $plan) {
    $e = $p.entry
    $archPath = Join-Path $Vendor $e.archive
    $tag = '{0,-12} {1,-7}' -f $e.component, $(if ($p.chain) { $p.chain } else { 'shared' })
    if (-not (Test-Path -LiteralPath $archPath)) {
        $failed += ($e.component + ': archive not in vendor/: ' + $e.archive)
        ($tag + 'MISSING ARCHIVE ' + $e.archive)
        continue
    }
    $sha = Get-ShaHex $archPath
    $state = Test-Dest $p.dest $e $sha
    if ($state -eq '' -and (-not $Force -or $VerifyOnly)) {
        # -Force falls through even here: a marked tree is exactly the case the
        # flag exists for. Before 2026-10-29 this early skip ran first, so
        # -Force silently did nothing to any tree that had ever verified, which
        # is the state a patched tree is in -- step 2 needs "give me pristine
        # bytes back" to work on a patched tree, not only on a damaged one.
        $skipped++
        ($tag + 'ok (marked, ' + $e.archive + ')')
        continue
    }
    if ($VerifyOnly) {
        $failed += ($e.component + ' ' + $p.dest + ': ' + $state)
        ($tag + 'BAD  ' + $state)
        continue
    }
    # -Adopt: an existing UNMARKED tree that passes the honesty check gets its
    # marker written in place; nothing is unpacked, nothing is deleted.
    if ($Adopt -and $state -like 'UNMARKED*') {
        $ad = Test-AdoptTree $p.dest $e $sha
        if ($ad.ok) {
            $marker = [ordered]@{
                schema    = $Manifest.schema
                component = $e.component
                archive   = $e.archive
                kind      = $e.kind
                top       = $ad.top
                sha256    = $sha
                scope     = $e.scope
                dir       = $e.dir
            }
            if ($p.chain) { $marker['chain'] = $p.chain }
            [System.IO.File]::WriteAllText((Join-Path $p.dest $MarkerName), ($marker | ConvertTo-Json -Depth 4), $Utf8)
            $n = @(Get-ChildItem -LiteralPath $p.dest -Recurse -File -Force).Count
            $ok++
            ($tag + 'adopted (' + $n + ' files, marker ' + $MarkerName + ')')
        } else {
            $failed += ($e.component + ' ' + $p.dest + ': adopt refused: ' + $ad.why)
            ($tag + 'ADOPT-REFUSED ' + $ad.why)
        }
        continue
    }
    if ($state -ne 'MISSING' -and -not $Force) {
        $failed += ($e.component + ' ' + $p.dest + ': ' + $state + ' (use -Force)')
        ($tag + 'REFUSED ' + $state)
        continue
    }
    if ($state -ne 'MISSING' -and $Force) {
        Remove-Item -LiteralPath $p.dest -Recurse -Force
    }

    # Extract to a scratch directory on the same volume, then rename. A move
    # inside one volume is a directory rename, so no partial tree is ever
    # visible under the final name.
    $sc = Join-Path $Scratch ($e.component + '-' + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path $sc | Out-Null
    $destParent = Split-Path -Parent $p.dest
    New-Item -ItemType Directory -Force -Path $destParent | Out-Null
    try {
        if ($e.kind -eq 'zip') {
            [System.IO.Compression.ZipFile]::ExtractToDirectory($archPath, $sc)
        } else {
            $flag = if ($e.kind -eq 'txz') { '-xJf' } else { '-xzf' }
            & tar $flag $archPath '-C' $sc 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'tar ' + $flag + ' failed (rc=' + $LASTEXITCODE + ')' }
        }
        $tops = @(Get-ChildItem -LiteralPath $sc -Directory)
        if ($tops.Count -ne 1) { throw 'archive unpacked to ' + $tops.Count + ' top-level directories, map expects one' }
        $topWhy = Test-TopName $e $tops[0].Name
        if ($topWhy) { throw $topWhy }
        Move-Item -LiteralPath $tops[0].FullName -Destination $p.dest
        $marker = [ordered]@{
            schema    = $Manifest.schema
            component = $e.component
            archive   = $e.archive
            kind      = $e.kind
            top       = $tops[0].Name
            sha256    = $sha
            scope     = $e.scope
            dir       = $e.dir
        }
        if ($p.chain) { $marker['chain'] = $p.chain }
        [System.IO.File]::WriteAllText((Join-Path $p.dest $MarkerName), ($marker | ConvertTo-Json -Depth 4), $Utf8)
        $n = @(Get-ChildItem -LiteralPath $p.dest -Recurse -File -Force).Count
        $ok++
        ($tag + 'unpacked (' + $n + ' files)')
    } catch {
        $failed += ($e.component + ' ' + $p.dest + ': ' + $_.Exception.Message)
        ($tag + 'FAILED ' + $_.Exception.Message)
        if (Test-Path -LiteralPath $p.dest) { Remove-Item -LiteralPath $p.dest -Recurse -Force -EA SilentlyContinue }
    } finally {
        if (Test-Path -LiteralPath $sc) { Remove-Item -LiteralPath $sc -Recurse -Force -EA SilentlyContinue }
    }
}
if (-not $VerifyOnly) {
    if (Test-Path -LiteralPath $Scratch) {
        $left = @(Get-ChildItem -LiteralPath $Scratch -Recurse -Force -EA SilentlyContinue)
        if ($left.Count -eq 0) { Remove-Item -LiteralPath $Scratch -Recurse -Force -EA SilentlyContinue }
    }
}

''
'verdict: ' + $(if ($VerifyOnly) { 'ok ' + $skipped + '  bad ' + $failed.Count } else { 'unpacked ' + $ok + '  already ok ' + $skipped + '  failed ' + $failed.Count })
if ($failed.Count) {
    foreach ($f in $failed) { '  ' + $f }
    'UNPACK-VENDOR FAILED'
    exit 1
}
'UNPACK-VENDOR OK'
exit 0

