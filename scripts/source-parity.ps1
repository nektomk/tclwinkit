# Parity between docs/SOURCES.md (the human-facing map) and scripts/fetch-vendor.ps1
# (the machine-facing manifest).
#
# Why this is the check worth having for a public repo: SOURCES.md is the only
# place a stranger learns where the 15 vendor archives come from, and
# fetch-vendor.ps1 is the only place those origins are executed. They are two
# copies of one fact, written by hand in two notations, so they drift. A URL in
# the document but not in the script is a promise nobody fetches; a URL in the
# script but not in the document is an unpublished provenance hole, and that is
# the direction that matters for licensing because a reader cannot see it.
#
# Direction rules, so the check does not fire on legitimate prose:
#   script -> document  every u= / d= / s= / f= / c= field, plus pu= / pd= / pss=
#                       for the four movable refs;
#   document -> script  URLs inside a component table ROW only, because the
#                       document also quotes URLs as counter-examples (the
#                       dyncall 200-with-empty-HTML trap) and cites fossil
#                       canonicals inside quotations.
#
# Row-level strength: the size is required to appear on the SAME document line as
# the digest it belongs to. Matching the number anywhere in the document would
# pass on an incidental occurrence, which is a weaker claim than the manifest
# makes.
#
# Vacuous-pass guards: every row must yield all of its fields, the totals must be
# nonzero, and the totals are printed, so a future change to the manifest
# notation shows up as a count shift instead of a silent skip.
#
# Two bugs this file already paid for, both of the class recorded in
# docs/NOTES.md section 10:
#   * $doc and $Doc are ONE variable in PowerShell (names are case-insensitive),
#     so reading the document into $doc destroyed the path parameter and the tool
#     printed 447 lines of SOURCES.md inside its own verdict;
#   * field extraction anchored with (?m)^\s*key\s*= matched nothing but the first
#     assignment of each manifest row, because a row carries several per line
#     (@{ c = 'Tcl'; f = '...'; k = 'tgz'; t = '...'; }). Twelve of the fifteen
#     fields then came back empty and their parity checks were skipped quietly:
#     the tool reported findings about the one field that did extract and looked
#     like a working gate.
#
# Read-only. Exit = findings, capped at 200.
#
# Promotion to scripts/ (2026-10-28, block G): docs/SOURCES.md is a public
# provenance claim, and the claim "the map and the manifest agree" cannot be
# evidenced by a tool living in the gitignored scratch directory. CONTRIBUTING.md
# ("Layout") requires the move and the link to land in one change, so
# .github/workflows/encoding.yml runs this file and scripts/check-gates-selftest.ps1
# carries its negative control (twelve injected defects, three of which guard the
# "notation not understood" and "leg never ran" vacuous shapes).
param([string]$RepoRel = '', [string]$DocRel = 'docs/SOURCES.md', [string]$ScriptRel = 'vendor/manifest.json')
$ErrorActionPreference = 'Stop'
# One level, not two: this file lives in scripts/, so the repository root is the
# parent of $PSScriptRoot. The scratch copy computed the grandparent, which was
# right only because build/research/ is two levels deep.
$RepoRoot = Split-Path -Parent $PSScriptRoot
if ($RepoRel) { $RepoRoot = $RepoRel }
$enc = New-Object System.Text.UTF8Encoding($false)
$docFull = Join-Path $RepoRoot ($DocRel -replace '/', [System.IO.Path]::DirectorySeparatorChar)
$scrFull = Join-Path $RepoRoot ($ScriptRel -replace '/', [System.IO.Path]::DirectorySeparatorChar)
foreach ($pair in @(@($docFull, $DocRel), @($scrFull, $ScriptRel))) {
    if (-not (Test-Path -LiteralPath $pair[0])) { Write-Output ('FATAL: missing ' + $pair[1]); exit 2 }
}
$docText = $enc.GetString([System.IO.File]::ReadAllBytes($docFull)) -replace "`r`n", "`n"
$scrText = $enc.GetString([System.IO.File]::ReadAllBytes($scrFull)) -replace "`r`n", "`n"
$docLines = @($docText -split "`n")

# The rows used to be harvested from scripts/fetch-vendor.ps1 with a regex over
# its inline $Rows block. They now live in vendor/manifest.json (docs/NOTES.md
# section 12), so they are parsed as JSON -- a real parser, not a regex that can
# quietly match nothing. The regex harvest is gone with the inline table it read.
$manifest = $null
try { $manifest = $scrText | ConvertFrom-Json } catch {
    Write-Output ('FINDING ' + $ScriptRel + ' is not readable JSON: ' + $_.Exception.Message)
    Write-Output 'SOURCE-PARITY FAILED'
    exit 1
}
if (-not $manifest.archives) {
    Write-Output ('FINDING ' + $ScriptRel + ' yielded no archives array (must exist): nothing to compare')
    Write-Output 'SOURCE-PARITY FAILED'
    exit 1
}

# thousands separators used by the size column, built from code points so this
# file stays ASCII-only like every other .ps1
$sepClass = '[' + [string][char]0x20 + [string][char]0xA0 + [string][char]0x2009 + [string][char]0x202F + ']'
# Tokenise sizes on the RAW line and only then collapse separators inside the
# token. Stripping separators from the whole line first (what this file shipped
# with) glues the tail of a hex digest onto the following size:
#   "...b23ae30   999 449 B"  ->  one run ending in 30999449
# so exactly the three pinned digests that end in a digit failed a check their
# document passes, while mpexpr's (ends in "c") did not. The lookbehind and
# lookahead keep a digit run inside a digest from being read as a size at all.
$tokenRe = '(?<![0-9A-Za-z])\d(?:' + $sepClass + '?\d)*(?![0-9A-Za-z])'
function Get-SizeTokens([string]$line) {
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($m in [regex]::Matches($line, $tokenRe)) { $out.Add(($m.Value -replace $sepClass, '')) }
    return $out
}
function Test-SizeOnLine([string]$line, [string]$want) {
    foreach ($t in (Get-SizeTokens $line)) { if ($t -eq $want) { return $true } }
    return $false
}

# --- harvest the manifest ---------------------------------------------------
$rows = @($manifest.archives)
Write-Output ('manifest rows: ' + $rows.Count + '   document lines: ' + $docLines.Count)
if ($rows.Count -eq 0) {
    Write-Output 'FINDING manifest yielded 0 rows (must be > 0): nothing to compare'
    Write-Output 'SOURCE-PARITY FAILED'
    exit 1
}
$findings = 0
$statRows = 0
$statUrls = 0
$statDigests = 0
$statSizes = 0
$statFiles = 0
$statPins = 0
$statSameLine = 0
$compNames = @()
$scriptUrls = New-Object System.Collections.Generic.HashSet[string]

foreach ($a in $rows) {
    $isMovable = [bool]$a.movable
    $rowMiss = @()
    foreach ($k in @('component', 'file', 'kind', 'url', 'sha256', 'size')) {
        if ($null -eq $a.$k -or [string]$a.$k -eq '') { $rowMiss += $k }
    }
    if ($isMovable) {
        foreach ($k in @('pin_url', 'pin_sha256', 'pin_size')) {
            if ($null -eq $a.$k -or [string]$a.$k -eq '') { $rowMiss += $k }
        }
    }
    if ($rowMiss.Count) {
        $flat = ($a | ConvertTo-Json -Compress -Depth 4)
        Write-Output ('FINDING manifest row did not yield: ' + ($rowMiss -join ',') + '   row: ' + $flat.Substring(0, [Math]::Min(70, $flat.Length)))
        $findings++
        continue
    }
    $statRows++
    $c = [string]$a.component
    $f = [string]$a.file
    $u = [string]$a.url
    $d = [string]$a.sha256
    $s = [string]$a.size
    $compNames += $c
    [void]$scriptUrls.Add($u)
    if (-not $docText.Contains($u)) {
        Write-Output ('FINDING URL fetched but not published in ' + $DocRel + ': ' + $u + '   (' + $c + ')')
        $findings++
    }
    $statUrls++
    if (-not $docText.Contains($f)) {
        Write-Output ('FINDING vendored filename not published in ' + $DocRel + ': ' + $f + '   (' + $c + ')')
        $findings++
    }
    $statFiles++
    $digLines = @($docLines | Where-Object { $_.Contains($d) })
    if ($digLines.Count -eq 0) {
        Write-Output ('FINDING SHA-256 enforced but not published in ' + $DocRel + ': ' + $d + '   (' + $c + ')')
        $findings++
    } else {
        $statDigests++
        $hit = $false
        foreach ($dl in $digLines) { if (Test-SizeOnLine $dl $s) { $hit = $true; break } }
        if ($hit) { $statSameLine++ }
        if (-not $hit) {
            Write-Output ('FINDING size ' + $s + ' is not on any ' + $DocRel + ' line carrying digest ' + $d.Substring(0, 12) + '...   (' + $c + ')')
            $findings++
        }
        $statSizes++
    }
    if ($isMovable) {
        $pu = [string]$a.pin_url
        $pd = [string]$a.pin_sha256
        $pss = [string]$a.pin_size
        if (-not $docText.Contains($pu)) {
            Write-Output ('FINDING pinned URL not published in ' + $DocRel + ': ' + $pu + '   (' + $c + ')')
            $findings++
        }
        if (-not $docText.Contains($pd)) {
            Write-Output ('FINDING pinned SHA-256 not published in ' + $DocRel + ': ' + $pd + '   (' + $c + ')')
            $findings++
        }
        $pinHit = $false
        foreach ($pl in @($docLines | Where-Object { $_.Contains($pd) })) {
            if (Test-SizeOnLine $pl $pss) { $pinHit = $true; break }
        }
        if (-not $pinHit) {
            Write-Output ('FINDING pinned size ' + $pss + ' is not on a ' + $DocRel + ' line carrying the pinned digest   (' + $c + ')')
            $findings++
        }
        $statPins++
    }
}Write-Output ('rows fully harvested: ' + $statRows + '   URLs: ' + $statUrls + '   digests: ' + $statDigests + '   sizes: ' + $statSizes + '   filenames: ' + $statFiles + '   pin triples: ' + $statPins)
Write-Output ('rows whose size shares a document line with its digest: ' + $statSameLine + '/' + $statDigests)
if ($statRows -eq 0) {
    Write-Output 'FINDING 0 rows harvested (must be > 0): the manifest notation is not understood'
    Write-Output 'SOURCE-PARITY FAILED'
    exit 1
}
if ($statUrls -eq 0 -or $statDigests -eq 0) {
    Write-Output 'FINDING 0 URLs or 0 digests checked (must be > 0): the parity is vacuous'
    Write-Output 'SOURCE-PARITY FAILED'
    exit 1
}

# --- the version column -----------------------------------------------------
# The map's SECOND column is the version the tree declares about itself
# (docs/SOURCES.md, "How to read this map"), and the manifest carries the same
# fact as layout.version. Until now nothing compared them: the map published
# its versions by hand and the manifest kept its own, so a bump moved one and
# not the other and the published map went stale without a word.
#
# The check is per ROW, not per document: the version must appear in the cell
# of the component's OWN table row. That is stronger than "the version appears
# somewhere in the document", and it is the only form that can work here --
# the version tokens are ambiguous. "0.9" is both tklib's and dyncall's,
# "9.0.4" is both Tcl's and Tk's, "1.1" is both TclReadLine's and a section
# number, and "4.1.1" is both iwidgets' and the tklib module wcb's. A
# document-wide search would pass on the wrong row and would be a weaker
# claim than the manifest makes.
#
# The eight PROVIDED packages are checked differently, and the difference
# matters. They arrive inside the Tcl tarball and have no manifest row of
# their own: layout.provides names their DIRECTORY (itcl4.3.8,
# tdbcsqlite3-1.1.13, ...), and that directory name is the only place the
# manifest records them. The map publishes their version in the version column
# and their directory in the prose that follows the table. So the check is:
# the map must publish a version cell for the package, and the map must name
# the directory somewhere. Deriving a version from the directory name is
# exactly what docs/NOTES.md section 12.1 forbids -- one value may not be
# computed from another -- and it is not even well defined here:
# "sqlite3.53.0" is "sqlite" at 3.53.0, and "tdbcsqlite3-1.1.13" has no
# version at all without a hyphen-aware parse.
$versionRows = 0
$versionOk = 0
$providesOk = 0
$providesTotal = 0
# The component name as the MAP writes it. One legitimate divergence is
# declared, exactly as for the table-row check below: the manifest names the
# UPSTREAM REPOSITORY (tktreectrl) while the map names the PACKAGE as it
# declares itself (treectrl).
$versionAlias = @{ tktreectrl = 'treectrl' }
# The map's rows, indexed by the component name in the FIRST cell.
# The map's rows: the component name is in the FIRST cell and the version in
# the SECOND, and a row may name SEVERAL components ("tdbcmysql,
# tdbcpostgres"). So the name cell is split on commas and each name is
# indexed to the version cell of its row.
$mapRows = @{}
foreach ($dl in $docLines) {
    $rm = [regex]::Match($dl, '^\|\s*([^|]+?)\s*\|\s*([^|]*?)\s*\|')
    if (-not $rm.Success) { continue }
    $nm = $rm.Groups[1].Value.Trim()
    if ($nm -match '^\*\*' -and $nm -match '\*\*$') { $nm = $nm.Trim('*').Trim() }
    foreach ($one in ($nm -split ',')) {
        $key = $one.Trim().ToLowerInvariant()
        if (-not $key) { continue }
        if (-not $mapRows.ContainsKey($key)) { $mapRows[$key] = $rm.Groups[2].Value }
    }
}
Write-Output ('map rows with a version cell: ' + $mapRows.Count)
foreach ($a in $rows) {
    if (-not $a.layout) { continue }
    $want = [string]$a.layout.version
    if (-not $want) { continue }
    $c = [string]$a.component
    $probe = $c
    if ($versionAlias.ContainsKey($c)) { $probe = $versionAlias[$c] }
    if (-not $mapRows.ContainsKey($probe.ToLowerInvariant())) { continue }
    $versionRows++
    $cell = $mapRows[$probe.ToLowerInvariant()]
    # The cell may carry markdown emphasis around the version (treectrl's is
    # written **2.5.2**), so the comparison is on the digits, and the digits
    # must be bounded: a version must not match inside a longer one.
    if ([regex]::IsMatch($cell, '(?<![\d.])' + [regex]::Escape($want) + '(?![\d.])')) {
        $versionOk++
    } else {
        Write-Output ('FINDING version published in ' + $DocRel + ' is not the declared version for ' + $c + ': map says "' + $cell.Trim() + '", manifest says ' + $want)
        $findings++
    }
}
Write-Output ('version cells checked against layout.version: ' + $versionOk + '/' + $versionRows)
if ($versionRows -eq 0) {
    Write-Output 'FINDING 0 version cells checked (must be > 0): the version column is not being compared'
    Write-Output 'SOURCE-PARITY FAILED'
    exit 1
}

# The provided packages: the map must publish a version cell for them and must
# name their directory. The version cell is matched by the package's own name
# as the map writes it (sqlite, tdbc::sqlite3), which is NOT the directory
# name, so the directories are checked separately against the prose.
#
# Two shapes the map really uses, both of which the first version of this
# check got wrong (measured, three false findings):
#   * the version in a directory name may carry a HYPHEN: "tdbcsqlite3-1.1.13"
#     ends in "-1.1.13", so a regex that grabs the trailing digits stops at
#     "3-1.1.13" and compares a version the map never published;
#   * the map may put TWO packages in one row: "| tdbcmysql, tdbcpostgres |",
#     so a lookup by the whole cell text finds nothing for either name.
$provideNames = @{
    'itcl4.3.8' = 'itcl'
    'thread3.0.6' = 'thread'
    'sqlite3.53.0' = 'sqlite'
    'tdbc1.1.13' = 'tdbc'
    'tdbcsqlite3-1.1.13' = 'tdbc::sqlite3'
    'tdbcodbc1.1.13' = 'tdbc::odbc'
    'tdbcmysql1.1.13' = 'tdbcmysql'
    'tdbcpostgres1.1.13' = 'tdbcpostgres'
}
foreach ($a in $rows) {
    if (-not $a.layout) { continue }
    foreach ($p in @($a.layout.provides)) {
        if (-not $p) { continue }
        $providesTotal++
        # NO ternary operator here: "? :" is PowerShell 7 syntax, and this
        # gate is run by scripts/check-gates-selftest.ps1 under Windows
        # PowerShell 5.1, where it is a PARSER error -- the whole gate dies
        # with "Unexpected token '?'" instead of reporting anything.
        $mapName = $p
        if ($provideNames.ContainsKey($p)) { $mapName = $provideNames[$p] }
        # The version cell of the row that NAMES this package. The name cell
        # may list several packages ("tdbcmysql, tdbcpostgres"), and each of
        # them is indexed to that row's version cell.
        $cell = ''
        if ($mapRows.ContainsKey($mapName.ToLowerInvariant())) { $cell = $mapRows[$mapName.ToLowerInvariant()] }
        # The version the directory name carries: the trailing number, with an
        # optional hyphen before it ("tdbcsqlite3-1.1.13" -> "1.1.13",
        # "itcl4.3.8" -> "4.3.8"). The number does NOT have to start the name:
        # the first version of this pattern required a leading hyphen or the
        # start of the string, so "itcl4.3.8" matched NOTHING and the package
        # was counted as checked without being compared (measured: the stale
        # "| itcl | 4.3.7 |" passed the gate).
        $dv = [regex]::Match($p, '(?:-)?(\d[\d.]*)$')
        if (-not $cell) {
            Write-Output ('FINDING provided package ' + $p + ' has no row with a version cell in ' + $DocRel)
            $findings++
            continue
        }
        if (-not $dv.Success) {
            # The directory name carries no version, so there is nothing to
            # compare the map's cell against. That is a FINDING, not a pass:
            # counting it as checked is the vacuous-success shape this gate
            # exists to avoid.
            Write-Output ('FINDING provided package directory carries no version to compare: ' + $p)
            $findings++
            continue
        }
        $want = $dv.Groups[1].Value
        if ([regex]::IsMatch($cell, '(?<![\d.-])' + [regex]::Escape($want) + '(?![\d.])')) {
            $providesOk++
        } else {
            Write-Output ('FINDING provided package ' + $p + ' is published with version "' + $cell.Trim() + '" but its directory carries ' + $want)
            $findings++
        }
    }
}
Write-Output ('provided packages checked: ' + $providesOk + '/' + $providesTotal)
if ($providesTotal -eq 0) {
    Write-Output 'FINDING 0 provided packages checked (must be > 0): layout.provides was not read'
    Write-Output 'SOURCE-PARITY FAILED'
    exit 1
}

# --- document -> script, table rows only ------------------------------------
$tableRows = @([regex]::Matches($docText, '(?m)^\|[^|]+\|[^|]+\|[^|]*https?://[^|]+\|'))
Write-Output ('document URL-bearing table rows: ' + $tableRows.Count)
if ($tableRows.Count -eq 0) {
    Write-Output ('FINDING ' + $DocRel + ' yielded 0 URL-bearing table rows (must be > 0): no reverse comparison possible')
    Write-Output 'SOURCE-PARITY FAILED'
    exit 1
}
$reverse = 0
foreach ($tr in $tableRows) {
    foreach ($um in [regex]::Matches($tr.Value, 'https?://[^\s`|)\]]+')) {
        $u = $um.Value.TrimEnd('.', ',', ';')
        $reverse++
        if (-not $scriptUrls.Contains($u)) {
            Write-Output ('FINDING URL in a ' + $DocRel + ' table row is never fetched by ' + $ScriptRel + ': ' + $u)
            $findings++
        }
    }
}
Write-Output ('reverse direction URLs checked: ' + $reverse)

# --- component names --------------------------------------------------------
# One legitimate divergence exists and is declared rather than tolerated: the
# manifest names the UPSTREAM REPOSITORY (tktreectrl, the GitHub depot) while the
# map names the PACKAGE as it declares itself (AC_INIT([treectrl],[2.5.2]) --
# docs/SOURCES.md has a whole subsection on why the directory says 2.5.1 and the
# tree says 2.5.2). The alias is applied only if the aliased name really is a
# table row, so renaming that row still fires.
$aliasMap = @{ tktreectrl = 'treectrl' }
$missingComp = @()
$aliasedComp = @()
foreach ($c in $compNames) {
    $probe = $c
    if ($aliasMap.ContainsKey($c)) { $probe = $aliasMap[$c] }
    if (-not [regex]::IsMatch($docText, '(?m)^\|\s*' + [regex]::Escape($probe) + '\s*\|')) { $missingComp += $c }
    elseif ($probe -ne $c) { $aliasedComp += ($c + ' -> ' + $probe) }
}
if ($aliasedComp.Count) {
    Write-Output ('declared name aliases (manifest -> map, both present): ' + ($aliasedComp -join ', '))
}
Write-Output ('manifest component names: ' + $compNames.Count + '   without a table row in ' + $DocRel + ': ' + $missingComp.Count)
foreach ($c in $missingComp) {
    Write-Output ('FINDING component fetched but with no table row in ' + $DocRel + ': ' + $c)
    $findings++
}

Write-Output ''
Write-Output ('findings: ' + $findings)
if ($findings -eq 0) { Write-Output 'SOURCE-PARITY OK' } else { Write-Output 'SOURCE-PARITY FAILED' }
if ($findings -gt 200) { exit 200 }
exit $findings
