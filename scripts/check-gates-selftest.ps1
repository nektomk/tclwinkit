# check-gates-selftest.ps1 -- negative control for the five read-only gates in
# scripts/: check-encoding, verify-docs-artifact, link-audit, source-parity,
# verify-release-archives.
#
# Why this exists as a shipped script rather than a scratch run: the public
# documents claim the gates have a negative control. A claim whose evidence
# lives in a gitignored directory is not evidence -- a reader cannot reproduce
# it and the next person to touch a gate cannot re-run it. CONTRIBUTING.md
# ("Layout") says a scratch tool that earns its keep is promoted in the same
# change that links to it; this is that change.
#
# Method: build fixtures that are VALID except for exactly one injected defect
# each, run the gate against them, and require (a) a nonzero exit and (b) the
# specific assertion named. The valid baseline must PASS, otherwise a finding
# cannot be told apart from incidental noise. Both directions matter: a gate
# that has only ever been observed passing is not evidence, and a gate that
# fires on everything is not a gate either.
#
# This is what it caught on 2026-10-28, in its own first hours:
#   * the fixture builder threw TypeNotFound (ZipArchiveMode lives in
#     System.IO.Compression, not .FileSystem), wrote a 0-byte archive, and the
#     gate was fed "central directory damaged" as if it were a defect case --
#     all eight switches then produced the SAME exit code, which reads as a
#     working negative test and proves nothing. Hence Test-Fixture below.
#   * Parser::ParseFile's first [ref] is TOKENS, not errors; swapped, every
#     valid step reported a failure with an empty message.
#   * OrderedDictionary.Remove(@(...)) removes nothing silently, because @()
#     turns the lookup key into an array.
#
# Gates 3 and 4 were added on 2026-10-28 (block G) together with the auditors
# they control, promoted from build/research/ in the same change that links to
# them. What their injection loops caught while being written, all of it the
# vacuous-pass class documented in docs/NOTES.md section 10:
#   * link-audit walked 26 anchors and `continue`d past every one of them, so it
#     reported 0 findings while the anchor leg had not run -- hence the
#     "fragments actually resolved" assertion on the BASELINE, not on a case;
#   * Get-SlugSet returned a bare HashSet, which PowerShell unrolled to $null
#     when empty, so the leg died only on files without headings;
#   * source-parity extracted fields with (?m)^\s*key\s*= and got 12 of 15 empty
#     per manifest row, then reported findings about the one field that did
#     extract while looking like a working gate -- hence
#     "rows fully harvested: 3" on the baseline;
#   * three mutation fixtures tested the ABSENCE of a defect while staging the
#     evidence of one (git add -A staged the orphan the untracked case relied on)
#     -- hence "reports exactly one finding, not two" and the teardown that
#     re-verifies the baseline after every case.
# Contract: ASCII-only source (docs/CONVENTIONS.md section 5), read-only
# w.r.t. the repository -- all fixtures go under build/, which is gitignored.
# Exit code = number of failed assertions.
param(
    [string]$Repo = '',
    [switch]$Keep   # leave the fixtures on disk for inspection
)
$ErrorActionPreference = 'Stop'
if (-not $Repo) { $Repo = Split-Path -Parent $PSScriptRoot }
if (-not (Test-Path -LiteralPath $Repo)) {
    Write-Output ('FATAL: repo not found: ' + $Repo); exit 1
}

# Load BOTH assembly names and verify each type resolved. On Windows PowerShell
# 5.1 System.IO.Compression.FileSystem supplies ZipFile and ZipArchive but not
# the ZipArchiveMode enum. PowerShell 7 / .NET Core has them built in and cannot
# resolve the .NET Framework assembly names, hence SilentlyContinue.
$prevAsm = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'
Add-Type -AssemblyName System.IO.Compression | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem | Out-Null
$ErrorActionPreference = $prevAsm
foreach ($t in @('System.IO.Compression.ZipFile', 'System.IO.Compression.ZipArchive', 'System.IO.Compression.ZipArchiveMode')) {
    if (-not ($t -as [type])) { Write-Output ('FATAL: type not available: ' + $t); exit 1 }
}

$enc = New-Object System.Text.UTF8Encoding($false)
$epoch = [datetime]::new(1980, 1, 1, 0, 0, 0)
$scratch = Join-Path $Repo 'build/research/gates-selftest'
$fail = 0
function Say([string]$s) { Write-Output $s }
function Chk([bool]$ok, [string]$what) {
    if (-not $ok) { $script:fail++ }
    Say ('  ' + $(if ($ok) { 'ok   ' } else { 'FAIL ' }) + $what)
}
function Invoke-Git([string[]]$ga) {
    # Native stderr under ErrorActionPreference=Stop raises NativeCommandError,
    # which is how a healthy repository gets reported as broken.
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $o = @(& git @ga 2>&1 | Out-String -Stream)
    $ErrorActionPreference = $prev
    return ,@($o | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
}
function Run-Gate([string]$script, [string[]]$ga) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    # No @() wrapper: Out-String already yields ONE string, and wrapping it makes
    # the field an array, so `$r.out -match` then FILTERS instead of returning a
    # boolean and Chk refuses the argument transformation.
    $o = (& powershell -NoProfile -ExecutionPolicy Bypass -File $script @ga 2>&1 | Out-String)
    $c = $LASTEXITCODE
    $ErrorActionPreference = $prev
    return @{ code = $c; out = [string]$o }
}

if ($Keep -and (Test-Path -LiteralPath $scratch)) { Remove-Item -LiteralPath $scratch -Recurse -Force }
if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force }
[void](New-Item -ItemType Directory -Force -Path $scratch)

Say ('repo: ' + $Repo)
Say ('scratch: ' + $scratch)

# ===========================================================================
# gate 1: scripts/check-encoding.ps1
# ===========================================================================
$checker = Join-Path $Repo 'scripts/check-encoding.ps1'
if (-not (Test-Path -LiteralPath $checker)) { Say ('FATAL: gate not found: ' + $checker); exit 1 }
$mini = Join-Path $scratch 'repo'
[void](New-Item -ItemType Directory -Force -Path $mini)
[void](Invoke-Git @('init', '-q', '-b', 'main', $mini))
[void](Invoke-Git @('-C', $mini, 'config', 'user.email', 'fixture@invalid.example'))
[void](Invoke-Git @('-C', $mini, 'config', 'user.name', 'fixture'))
# .gitattributes mirrors the real rule closely enough for the EOL machinery
[System.IO.File]::WriteAllBytes((Join-Path $mini '.gitattributes'),
    $enc.GetBytes("* text=auto eol=lf`n*.bat text eol=crlf`n*.ps1 text eol=crlf`n"))
# dist/ is ignored so that the PE fixtures can live there without tripping
# the byte-level sections, which scan every tracked and pending file and
# would (rightly) reject the 0x0D bytes inside a PE image. The gate reads
# dist/ from disk, not from the index, so ignoring it costs the gate nothing.
[System.IO.File]::WriteAllBytes((Join-Path $mini '.gitignore'), $enc.GetBytes("dist/`n"))
[System.IO.File]::WriteAllBytes((Join-Path $mini 'good.md'), $enc.GetBytes("hello`n"))
# One file per surface the rule distinguishes: LF text, CRLF cmd, CRLF PowerShell,
# LF shell. Without the .ps1 the baseline trips the "ps1 count must be > 0" guard
# in section 3b, and a fixture that fails for a reason of its own makes every
# later finding ambiguous -- the same trap as an invented commit in gate 2.
[System.IO.File]::WriteAllBytes((Join-Path $mini 'tool.bat'), $enc.GetBytes("echo off`r`n"))
[System.IO.File]::WriteAllBytes((Join-Path $mini 'tool.ps1'), $enc.GetBytes("Write-Output 1`r`n"))
[System.IO.File]::WriteAllBytes((Join-Path $mini 'clean.sh'), $enc.GetBytes("# cafe`n"))
[void](Invoke-Git @('-C', $mini, 'add', '-A'))
[void](Invoke-Git @('-C', $mini, 'commit', '-q', '-m', 'baseline'))

Say ''
Say '=== gate 1: scripts/check-encoding.ps1 ==='
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -eq 0) ('valid mini-repo passes (exit ' + $r.code + ') -- without this the failures below prove nothing')
Chk ($r.out -match 'CHECK-ENCODING OK') 'valid mini-repo prints the success verdict'
# No build/, no dist/, no vendor/ here, so sections 4..6 must SKIP LOUDLY.
Chk ($r.out -match '(?m)^\s*skip ') 'absent artifacts produce a visible skip line, not silence'
Chk ($r.out -match 'SHA256SUMS\.txt not rendered') 'the checksum-list skip is named'
Chk ($r.out -match 'no built exes') 'the exe sections skip explicitly'
$r = Run-Gate $checker @('-Repo', $mini, '-RequireArtifacts')
Chk ($r.code -ne 0) ('-RequireArtifacts turns the same repo red (exit ' + $r.code + ')')
Chk ($r.out -match 'SHA256SUMS\.txt absent') '  and names the missing checksum list'
Chk ($r.out -match 'no exes under dist/') '  and names the missing exes'
# Section 4 reads build/release-stage/SHA256SUMS.txt, a gitignored path with no
# tracked-file surface, so without a fixture here the whole section is
# unexercised. Two real defects lived behind exactly this gap: the "-ge 1"
# comment floor accepted a header that had lost two of its three lines to an -f
# precedence bug, and the blank-line guard counted blanks AFTER filtering the
# empty strings out, so an empty separator line (docs/CONVENTIONS.md 4.2) was
# invisible to it. Each case gets a green baseline first, because a case that
# only ever fails proves nothing.
$sumsDir = Join-Path $mini 'build\release-stage'
[void](New-Item -ItemType Directory -Force -Path $sumsDir)
$sumsFile = Join-Path $sumsDir 'SHA256SUMS.txt'
$hdr = @(('# tclwinkit {0} -- SHA-256 of the release assets' -f '0.1'),
         '# verify:  sha256sum -c SHA256SUMS.txt',
         '#      or:  certutil -hashfile <file> SHA256')
$names = @('tclwinkit-msvc-0.1.zip', 'tclwinkit-mingw-0.1.zip',
           'tclwinkit-docs-0.1.zip')
$ent = @()
for ($i = 0; $i -lt $names.Count; $i++) { $ent += (('{0:x64}' -f ($i + 1)) + ' *' + $names[$i]) }
function Write-Sums([string[]]$L) {
    [System.IO.File]::WriteAllText($sumsFile, (($L -join "`n") + "`n"), $enc)
}
Write-Sums @($hdr + $ent)
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -eq 0) ('valid checksum list passes (exit ' + $r.code + ') -- baseline for the three cases below')
Chk ($r.out -match 'comment header lines: 3') '  baseline counts all three header lines'
Chk ($r.out -match 'blank lines inside the list: 0') '  baseline reports zero blank lines'
Write-Sums @(@($hdr[0]) + $ent)
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -ne 0) ('rejects a header that lost two of three lines (exit ' + $r.code + ')')
Chk ($r.out -match 'comment header lines: 1') '  and reports the surviving count'
Write-Sums @($hdr + @('') + $ent)
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -ne 0) ('rejects an empty separator line inside the list (exit ' + $r.code + ')')
Chk ($r.out -match 'blank lines inside the list: 1') '  and names the blank line'
[System.IO.File]::WriteAllText($sumsFile, ((($hdr + $ent) -join "`r`n") + "`r`n"), $enc)
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -ne 0) ('rejects a CRLF checksum list (exit ' + $r.code + ')')
Chk ($r.out -match 'FAIL SHA256SUMS\.txt: CR=0') '  and the failure is attributed to the CR/BOM line, not to a coincidence'
# The pre-0.3 shape: four loose executables plus the docs archive. A release that
# went back to shipping binaries has to be rejected on NAME SHAPE alone, because
# the hash cross-check skips in a mini-repo where no artifact exists -- without
# these two cases the new structural assertions would be unexercised.
$oldNames = @('tclwinkit-0.1-msvc-x64-console.exe', 'tclwinkit-0.1-msvc-x64-gui.exe',
              'tclwinkit-0.1-mingw-x64-console.exe', 'tclwinkit-0.1-mingw-x64-gui.exe',
              'tclwinkit-docs-0.1.zip')
$oldEnt = @()
for ($i = 0; $i -lt $oldNames.Count; $i++) { $oldEnt += (('{0:x64}' -f ($i + 1)) + ' *' + $oldNames[$i]) }
Write-Sums @($hdr + $oldEnt)
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -ne 0) ('rejects the pre-0.3 loose-exe checksum list (exit ' + $r.code + ')')
Chk ($r.out -match 'listed names outside the two known families: 4') '  and names all four loose exe as outside the archive families'
Write-Sums @($hdr + @($ent[0], $ent[2]))
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -ne 0) ('rejects a list missing one toolchain archive (exit ' + $r.code + ')')
Chk ($r.out -match 'listed exe archives: 1/2') '  and reports the missing toolchain count'
Chk ($r.out -match 'toolchain archives covered exactly once \(misses: mingw=0\)') '  and names which toolchain is missing'
Remove-Item -LiteralPath $sumsFile -Force
[void](Remove-Item -LiteralPath $sumsDir -Recurse -Force)
Chk (-not (Test-Path -LiteralPath $sumsFile)) 'checksum fixture removed so the tracked-file cases start clean'

$defects = @(
    @{ n = 'CRLF in a .md worktree file';  b = { param($p) [System.IO.File]::WriteAllBytes($p, $enc.GetBytes("a`r`nb`r`n")) };            f = 'bad-crlf.md';  needle = 'WORKTREE WRONG' },
    @{ n = 'UTF-8 BOM in a .tcl file';     b = { param($p) [System.IO.File]::WriteAllBytes($p, ([byte[]](0xEF, 0xBB, 0xBF) + $enc.GetBytes('puts hi' + "`n"))) }; f = 'bad-bom.tcl'; needle = 'BOM:' },
    @{ n = 'non-ASCII byte in a .sh file'; b = { param($p) [System.IO.File]::WriteAllBytes($p, $enc.GetBytes("# caf" + [string][char]0x00E9 + "`n")) }; f = 'bad-ascii.sh'; needle = 'NON-ASCII:' },
    @{ n = 'LF where the rule wants CRLF'; b = { param($p) [System.IO.File]::WriteAllBytes($p, $enc.GetBytes("Write-Output 1`n")) };      f = 'bad-lf.ps1';   needle = 'CR MISMATCH' }
)
foreach ($d in $defects) {
    $fp = Join-Path $mini $d.f
    & $d.b $fp
    [void](Invoke-Git @('-C', $mini, 'add', '-A'))
    [void](Invoke-Git @('-C', $mini, 'commit', '-q', '-m', $d.n))
    $r = Run-Gate $checker @('-Repo', $mini)
    Chk ($r.code -ne 0) ('rejects: ' + $d.n + ' (exit ' + $r.code + ')')
    Chk ($r.out -match [regex]::Escape($d.needle)) ('  and names it (' + $d.needle + ')')
    # restore the baseline so the next defect is the only one present
    Remove-Item -LiteralPath $fp -Force
    [void](Invoke-Git @('-C', $mini, 'rm', '-q', '-f', $d.f))
    [void](Invoke-Git @('-C', $mini, 'commit', '-q', '-m', 'removed'))
}
# Section 3b (PowerShell syntax) needs a case of its own: a .ps1 that is CRLF
# (so the CR rule is satisfied) and ASCII-only, but does not parse. None of the
# byte sections see it. That gap is why bytes alone were never enough to claim a
# script is runnable, and why no CI job here executes the build scripts.
$syn = Join-Path $mini 'broken-syntax.ps1'
[System.IO.File]::WriteAllBytes($syn, $enc.GetBytes("if ( {`r`n"))
[void](Invoke-Git @('-C', $mini, 'add', '-A'))
[void](Invoke-Git @('-C', $mini, 'commit', '-q', '-m', 'syntax'))
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -ne 0) ('rejects: a .ps1 that does not parse (exit ' + $r.code + ')')
Chk ($r.out -match 'SYNTAX:') '  and section 3b names it, not just the byte sections'
Remove-Item -LiteralPath $syn -Force
[void](Invoke-Git @('-C', $mini, 'rm', '-q', '-f', 'broken-syntax.ps1'))
[void](Invoke-Git @('-C', $mini, 'commit', '-q', '-m', 'remove syntax defect'))
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -eq 0) ('baseline is clean again after removing it (exit ' + $r.code + ')')

# Section 3c needs a case of its own, and it is the one section 3b cannot
# catch: a .ps1 that PARSES under the runner's PowerShell 7 and fails only
# under 5.1. The ternary is exactly that -- valid syntax in 7, "Unexpected
# token '?'" in 5.1 -- and it is what a gate written with it would be. A
# reader may have 5.1, and scripts/check-gates-selftest.ps1 itself runs the
# gates under it, so a script that only parses under 7 is a script that
# breaks on the machines that use it.
$tern = Join-Path $mini 'ps7-only-syntax.ps1'
[System.IO.File]::WriteAllBytes($tern, $enc.GetBytes("`$x = @(1,2) ? @(3,4) : @(5,6)`r`n"))
[void](Invoke-Git @('-C', $mini, 'add', '-A'))
[void](Invoke-Git @('-C', $mini, 'commit', '-q', '-m', 'ps7 only syntax'))
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -ne 0) ('rejects: a .ps1 that parses under 7 but not under 5.1 (exit ' + $r.code + ')')
Chk ($r.out -match 'SYNTAX 5\.1:') '  and section 3c names it'
Remove-Item -LiteralPath $tern -Force
[void](Invoke-Git @('-C', $mini, 'rm', '-q', '-f', 'ps7-only-syntax.ps1'))
[void](Invoke-Git @('-C', $mini, 'commit', '-q', '-m', 'remove ps7-only defect'))
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -eq 0) ('baseline is clean again after removing that too (exit ' + $r.code + ')')

# Sections 5 and 6 need built artifacts, and the mini-repo has none, so they
# skip. They are also the sections that shipped a defect: on 2026-11-17 a
# machine crash left dist\msvc\tkwin.exe as 18 428 697 zero bytes, and the
# gate passed it -- the PE offset read as 0, the timestamp read as 0, and
# "far from the wall clock" was read as "deterministic". A gate that cannot
# tell a destroyed image from a reproducibly linked one is not a gate.
$miniExes = @('msvc/tclwin.exe', 'msvc/tclsafe.exe', 'msvc/tkwin.exe', 'msvc/tksafe.exe',
               'mingw/tclwin.exe', 'mingw/tkwin.exe')
function New-FixtureExe([uint32]$ts) {
    # A minimal PE image: the "MZ" magic, the PE header offset at 0x3C, and
    # the "PE\0\0" signature followed by a COFF header whose TimeDateStamp
    # field carries the given value. The gate reads exactly these bytes, so
    # the fixture needs exactly them.
    $b = New-Object byte[] 256
    $b[0] = 0x4D; $b[1] = 0x5A
    $le = [BitConverter]::GetBytes([int32]0x80)
    [Array]::Copy($le, 0, $b, 0x3C, 4)
    $b[0x80] = 0x50; $b[0x81] = 0x45; $b[0x82] = 0; $b[0x83] = 0
    $tb = [BitConverter]::GetBytes($ts)
    [Array]::Copy($tb, 0, $b, 0x88, 4)
    return ,$b
}
foreach ($f in $miniExes) {
    $fp = Join-Path $mini ('dist/' + $f)
    [void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $fp))
    [System.IO.File]::WriteAllBytes($fp, (New-FixtureExe 315532800))
}
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -eq 0) ('six well-formed PE images pass section 5 (exit ' + $r.code + ') -- baseline for the two cases below')
Chk ($r.out -match 'exes with a pinned TimeDateStamp: 6/6') '  and the count assertion holds'
# The defect of 2026-11-17, reproduced: the image is nothing but zero bytes.
$zeroed = Join-Path $mini 'dist/msvc/tkwin.exe'
[System.IO.File]::WriteAllBytes($zeroed, (New-Object byte[] 256))
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -ne 0) ('rejects an exe that is nothing but zero bytes (exit ' + $r.code + ')')
Chk ($r.out -match 'msvc/tkwin\.exe  no MZ signature') '  and names the missing MZ signature'
Chk ($r.out -notmatch 'image hash') '  and no longer calls the destroyed image a deterministic image hash'
# The same class of damage one step further in: the magic is there, but the
# PE header offset points at something that is not a PE header.
$noPe = Join-Path $mini 'dist/msvc/tkwin.exe'
$partial = New-Object byte[] 256
$partial[0] = 0x4D; $partial[1] = 0x5A
$le2 = [BitConverter]::GetBytes([int32]0x80)
[Array]::Copy($le2, 0, $partial, 0x3C, 4)
[System.IO.File]::WriteAllBytes($noPe, $partial)
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -ne 0) ('rejects an exe whose PE signature is wrong (exit ' + $r.code + ')')
Chk ($r.out -match 'no PE signature at offset 0x80') '  and names it'
[System.IO.File]::WriteAllBytes($noPe, (New-FixtureExe 315532800))
$r = Run-Gate $checker @('-Repo', $mini)
Chk ($r.code -eq 0) ('baseline is clean again after removing both defects (exit ' + $r.code + ')')

# A repo with zero tracked files must not read as a pass: every loop below
# degenerates to "0 violations" and the gate turns green on nothing.
$bare = Join-Path $scratch 'bare'
[void](New-Item -ItemType Directory -Force -Path $bare)
[void](Invoke-Git @('init', '-q', '-b', 'main', $bare))
$r = Run-Gate $checker @('-Repo', $bare)
Chk ($r.code -ne 0) ('a 0-tracked-file repo fails instead of passing vacuously (exit ' + $r.code + ')')
Chk ($r.out -match 'must be > 0') '  and the failure names the vacuous-pass guard'

# ===========================================================================
# gate 2: scripts/verify-docs-artifact.ps1
# ===========================================================================
$verifier = Join-Path $Repo 'scripts/verify-docs-artifact.ps1'
if (-not (Test-Path -LiteralPath $verifier)) { Say ('FATAL: gate not found: ' + $verifier); exit 1 }
$zdir = Join-Path $scratch 'zip'
[void](New-Item -ItemType Directory -Force -Path $zdir)
$root = 'tclwinkit-docs-0.1'   # cosmetic: the gate reads the root from the archive

function New-DocsFixture([string]$outPath, [string]$defect = '') {
    # Build a docs archive that satisfies every assertion in
    # scripts/verify-docs-artifact.ps1 except, optionally, the one named by
    # $defect. The entry list is assembled FIRST so MANIFEST.txt describes it
    # truthfully; switches that change the file set or a byte count therefore
    # have to run before the manifest is generated, or the fixture would carry
    # a second unintended defect and the test would stop distinguishing cases.
    # Local, not $script:: the function runs nine times and each run must start
    # from an empty list; a script-scoped dictionary would accumulate entries
    # across fixtures and make the second case inherit the first one's defect.
    $files = New-Object System.Collections.Specialized.OrderedDictionary

    $files['LICENSE'] = $enc.GetBytes("MIT license text`n")
    $licDir = Join-Path $Repo 'LICENSES'
    if (-not (Test-Path -LiteralPath $licDir)) { throw ('LICENSES/ not found under ' + $Repo) }
    # Ordinal order, not culture order: Sort-Object -Property FullName compares
    # in the caller's locale and has no -Culture parameter on PS 5.1 (verified),
    # so the line order of MANIFEST.txt would vary per box.
    $rel = New-Object System.Collections.Generic.List[string]
    foreach ($f in (Get-ChildItem -LiteralPath $licDir -Recurse -File)) {
        $rel.Add($f.FullName.Substring($licDir.Length + 1).Replace('\', '/'))
    }
    $rel.Sort([System.StringComparer]::Ordinal)
    foreach ($rp in $rel) {
        $files[('LICENSES/' + $rp)] = [System.IO.File]::ReadAllBytes((Join-Path $licDir ($rp -replace '/', [System.IO.Path]::DirectorySeparatorChar)))
    }
    $files['THIRD-PARTY-NOTICES.md'] = $enc.GetBytes("# notices`n`n[lic](LICENSES/zlib/LICENSE)`n`n[repo](patches/README.md)`n")
    # The generated line must name a REAL commit with its REAL committer date,
    # because the gate resolves the stamp against `git show -s --format=%cI`.
    # An invented commit makes the BASELINE fixture fail for a reason of its own
    # and then every defect case reports the same finding.
    $headShort = ((Invoke-Git @('-C', $Repo, 'rev-parse', '--short', 'HEAD')) -join '').Trim()
    $headCi = ((Invoke-Git @('-C', $Repo, 'show', '-s', '--format=%cI', 'HEAD')) -join '').Trim()
    $dto = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParse($headCi, [ref]$dto)) { throw ('cannot parse %cI: ' + $headCi) }
    $headUtc = $dto.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    if ($headShort -notmatch '^[0-9a-f]{7,40}$') { throw ('HEAD short sha unexpected: ' + $headShort) }
    $files['VERSIONS.txt'] = $enc.GetBytes("generated: $headUtc (commit $headShort)`n")

    # --- file-set / size-changing defects go HERE --------------------------
    if ($defect -eq 'BadTime') { $files['late.txt'] = $enc.GetBytes("text`n") }
    if ($defect -eq 'Backslash') { $files['weird\name.txt'] = $enc.GetBytes("x`n") }
    if ($defect -eq 'BomNotices') {
        $files['THIRD-PARTY-NOTICES.md'] = [byte[]](0xEF, 0xBB, 0xBF) + [byte[]]$files['THIRD-PARTY-NOTICES.md']
    }

    $manifestLines = @("# $root file manifest (" + $files.Count + " files)", '')
    foreach ($k in $files.Keys) {
        $manifestLines += ('{0,9}  {1}' -f ([int64]$files[$k].Length), $k)
    }
    $manifest = ($manifestLines -join "`n") + "`n"
    $files['MANIFEST.txt'] = $enc.GetBytes($manifest)

    # --- content-only defects go AFTER the manifest ------------------------
    if ($defect -eq 'GhostManifest') {
        $manifest = $manifest -replace ('\(' + ($files.Count - 1) + ' files\)'), ('(' + $files.Count + ' files)')
        $manifest += '        9  nope/gone.txt' + "`n"
        $files['MANIFEST.txt'] = $enc.GetBytes($manifest)
    }
    if ($defect -eq 'SizeLieManifest') {
        $rows = @($manifest -split "`n")
        for ($i = 0; $i -lt $rows.Count; $i++) {
            if ($rows[$i] -match '^(\s*)(\d+)(  LICENSE)$') {
                $rows[$i] = ('{0,9}' -f ([int64]$Matches[2] + 7)) + $Matches[3]
                break
            }
        }
        $files['MANIFEST.txt'] = $enc.GetBytes(($rows -join "`n"))
    }
    if ($defect -eq 'WallClockVersions') {
        # same real commit, wrong stamp: this is the "generator used Get-Date"
        # regression, so only the date may move
        $files['VERSIONS.txt'] = $enc.GetBytes("generated: 2031-01-01T00:00:00Z (commit $headShort)`n")
    }
    if ($defect -eq 'CrlfManifest') {
        # Decode first: -replace against a byte[] stringifies the whole array.
        # Parentheses required too: a method call binds tighter than -replace,
        # so GetBytes($cur -replace ...) parses as GetBytes with two arguments.
        $cur = $enc.GetString([byte[]]$files['MANIFEST.txt']) -replace "`r`n", "`n"
        $files['MANIFEST.txt'] = $enc.GetBytes(($cur -replace "`n", "`r`n"))
    }
    if ($defect -eq 'DropLicenseFile') {
        # $victim[0], not $victim: @() wraps the pipeline in an array, and
        # OrderedDictionary.Remove(object) then looks up the ARRAY as a key,
        # finds nothing, and silently deletes nothing -- the fixture would be
        # valid and the gate correctly green.
        $victim = @($files.Keys | Where-Object { $_ -like 'LICENSES/*' } | Select-Object -Last 1)
        if ($victim.Count -ne 1) { throw ('DropLicenseFile: expected one victim, got ' + $victim.Count) }
        $before = $files.Count
        $files.Remove($victim[0])
        if ($files.Count -ne $before - 1) { throw ('DropLicenseFile: removal did not take (' + $victim[0] + ')') }
    }

    $dir = Split-Path -Parent $outPath
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Force -Path $dir) }
    if (Test-Path -LiteralPath $outPath) { Remove-Item -LiteralPath $outPath -Force }
    $fsOut = [System.IO.File]::Create($outPath)
    $za = New-Object System.IO.Compression.ZipArchive($fsOut, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        $dirs = New-Object System.Collections.Generic.HashSet[string]
        # The archive root itself is an entry: the walk below only visits
        # RELATIVE paths, and the gate identifies the root by the first entry
        # named '<something>/', so without this seed the fixture reads as a bag
        # of loose files and every structural assertion fails at once.
        [void]$dirs.Add('')
        foreach ($k in $files.Keys) {
            $parts = $k -split '/'
            $acc = ''
            for ($i = 0; $i -lt $parts.Count - 1; $i++) {
                $acc += $parts[$i] + '/'
                [void]$dirs.Add($acc)
            }
        }
        $dl = New-Object System.Collections.Generic.List[string]
        $dl.AddRange([string[]]@($dirs))
        $dl.Sort([System.StringComparer]::Ordinal)
        foreach ($d in $dl) {
            $nm = $root + '/' + $d
            if ($d -eq '') { $nm = $root + '/' }
            $e = $za.CreateEntry($nm)
            $e.LastWriteTime = $epoch
        }
        foreach ($k in $files.Keys) {
            $when = $epoch
            if ($defect -eq 'BadTime' -and $k -eq 'late.txt') { $when = [datetime]::new(2026, 10, 28, 9, 0, 0) }
            $e = $za.CreateEntry($root + '/' + $k)
            $e.LastWriteTime = $when
            $s = $e.Open()
            try { $b = $files[$k]; $s.Write($b, 0, $b.Length) } finally { $s.Dispose() }
        }
    } finally {
        $za.Dispose(); $fsOut.Dispose()
    }
    return $outPath
}
function Test-Fixture([string]$outPath) {
    # Entry count, or -1 when the archive cannot be opened at all. A fixture is
    # itself software and it already failed once this way, so nothing is handed
    # to a gate before this says the archive is readable.
    if (-not (Test-Path -LiteralPath $outPath)) { return -1 }
    if ((Get-Item -LiteralPath $outPath).Length -lt 22) { return -1 }   # bare EOCD is 22 B
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $z = [System.IO.Compression.ZipFile]::OpenRead($outPath)
        try { return $z.Entries.Count } finally { $z.Dispose() }
    } catch { return -1 }
    $ErrorActionPreference = $prev
}

Say ''
Say '=== gate 2: scripts/verify-docs-artifact.ps1 ==='
$baseline = Join-Path $zdir 'baseline.zip'
$prev = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try { [void](New-DocsFixture $baseline '') } catch { Say ('  fixture error: ' + $_.Exception.Message) }
$ErrorActionPreference = $prev
$bn = Test-Fixture $baseline
Chk ($bn -gt 50) ('baseline fixture opens as a zip with ' + $bn + ' entries (must be > 50)')
$r = Run-Gate $verifier @('-Zip', $baseline)
Chk ($r.code -eq 0) ('valid synthetic archive passes (exit ' + $r.code + ')')
if ($r.code -ne 0) {
    @($r.out -split "`r?`n" | Where-Object { $_ -match 'FAIL' }) | Select-Object -First 6 | ForEach-Object { '      ' + $_.Trim() }
}
$cases = @(
    @{ n = 'entry not pinned to the DOS epoch';   d = 'BadTime';           needle = 'NOT PINNED' },
    @{ n = 'backslash in an entry name';          d = 'Backslash';         needle = 'backslash entry names' },
    @{ n = 'MANIFEST lists a path not archived';   d = 'GhostManifest';     needle = 'LISTED BUT ABSENT' },
    @{ n = 'MANIFEST size disagrees by 7 bytes';   d = 'SizeLieManifest';   needle = 'SIZE DIFFERS' },
    @{ n = 'VERSIONS stamp is not its commit';     d = 'WallClockVersions'; needle = 'VERSIONS.txt stamp' },
    @{ n = 'MANIFEST.txt shipped as CRLF';         d = 'CrlfManifest';      needle = 'LF-only=False' },
    @{ n = 'NOTICES shipped with a BOM';           d = 'BomNotices';        needle = 'no BOM=False' },
    @{ n = 'a LICENSES file dropped from the zip'; d = 'DropLicenseFile';   needle = 'MISSING IN ZIP' }
)
foreach ($c in $cases) {
    $zp = Join-Path $zdir ('broken-' + $c.d + '.zip')
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { [void](New-DocsFixture $zp $c.d) } catch { Say ('  fixture error: ' + $_.Exception.Message) }
    $ErrorActionPreference = $prev
    $n = Test-Fixture $zp
    Chk ($n -gt 50) ('fixture opens with ' + $n + ' entries: ' + $c.n)
    if ($n -le 50) { continue }
    $r = Run-Gate $verifier @('-Zip', $zp)
    Chk ($r.code -ne 0) ('  rejects: ' + $c.n + ' (exit ' + $r.code + ')')
    Chk ($r.out -match [regex]::Escape($c.needle)) ('    and names it (' + $c.needle + ')')
}
$r = Run-Gate $verifier @('-Zip', (Join-Path $zdir 'nope.zip'))
Chk ($r.code -ne 0) ('a missing archive exits nonzero instead of reporting a clean run (exit ' + $r.code + ')')

# ===========================================================================
# gate 3: scripts/link-audit.ps1
# ===========================================================================
# The auditor walks every relative link and every #fragment of the 18 tracked
# markdown files and reports zero findings on the real repository. "Zero" from a
# tool that has never been observed to fire is not evidence, and unlike the
# encoding gate this one guards a claim a reader of the public repository acts
# on: that the documentation's cross-links resolve. Six branches of its decision
# are exercised here, one per case.
Say ''
Say '=== gate 3: scripts/link-audit.ps1 ==='
$laTool = Join-Path $Repo 'scripts/link-audit.ps1'
if (-not (Test-Path -LiteralPath $laTool)) { Say ('FATAL: gate not found: ' + $laTool); exit 1 }

function Run-LinkAudit([string]$path) {
    $prev2 = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $o2 = (& powershell -NoProfile -ExecutionPolicy Bypass -File $laTool -Repo $path 2>&1 | Out-String)
    $c2 = $LASTEXITCODE
    $ErrorActionPreference = $prev2
    return @{ code = $c2; out = [string]$o2 }
}
function Write-FixFile([string]$fxBase, [string]$fxRel, [string]$fxBody) {
    $fp2 = Join-Path $fxBase ($fxRel -replace '/', [System.IO.Path]::DirectorySeparatorChar)
    $dir2 = Split-Path -Parent $fp2
    if (-not (Test-Path -LiteralPath $dir2)) { [void](New-Item -ItemType Directory -Force -Path $dir2) }
    [System.IO.File]::WriteAllBytes($fp2, $enc.GetBytes($fxBody))
    return $fp2
}

$laGood = Join-Path $scratch 'links-good'
[void](New-Item -ItemType Directory -Force -Path $laGood)
[void](Invoke-Git @('init', '-q', '-b', 'main', $laGood))
[void](Invoke-Git @('-C', $laGood, 'config', 'user.email', 'fixture@invalid.example'))
[void](Invoke-Git @('-C', $laGood, 'config', 'user.name', 'fixture'))
# .gitignore mirrors the real repository: without it the "gitignored target"
# case below would take the "not tracked" branch and that branch would never run.
[void](Write-FixFile $laGood '.gitignore' "build/`ndist/`nvendor/`n")
[void](Write-FixFile $laGood 'docs/NOTE.md' "# note`n")
[void](Write-FixFile $laGood 'README.md' "# t`n`n[docs](docs/NOTE.md)`n[anchor](#t)`n[frag](docs/NOTE.md#note)`n[ext](https://example.com/x)`n[dir](docs/)`n")
[void](Invoke-Git @('-C', $laGood, 'add', '-A'))
[void](Invoke-Git @('-C', $laGood, 'commit', '-q', '-m', 'baseline'))
$r = Run-LinkAudit $laGood
Chk ($r.code -eq 0) ('valid mini-repo passes (exit ' + $r.code + ') -- without this the findings below prove nothing')
Chk ($r.out -match 'LINK-AUDIT OK') '  and prints the success verdict'
Chk ($r.out -match 'relative=[1-9]') ('  and walked the relative links (' + ((@($r.out -split "`r?`n") | Where-Object { $_ -match 'links: total' }) -join '').Trim() + ')')
# The anchor leg must be seen PASSING a real fragment here, not only failing one
# later: a check that can only ever report a finding is indistinguishable from a
# check that reports findings because it never looked. This is the exact shape
# that made the first version of the auditor vacuous (26 anchors counted, zero
# resolved), so it is asserted on the baseline, not on a defect case.
Chk ($r.out -match 'fragments actually resolved against headings: [2-9]') '  and resolved at least two fragments against headings (the anchor leg is not vacuous)'
Chk ($r.out -notmatch 'DEAD ANCHOR|DEAD FRAGMENT') '  and the baseline fragments PASS, so a later DEAD FRAGMENT is about the defect and not about the leg'

# Six distinct branches, so no two cases are the same test wearing a different
# name. Each case owns its FILE: the dead-link case originally overwrote
# docs/NOTE.md, which the baseline links to, so tearing it down created a second,
# unintended dead link and every later case reported 2 findings instead of 1.
$laCases = @(
    @{ n = 'dead relative link';           file = 'docs/A-dead.md';      body = "[gone](../nope.md)`n";           needle = 'DEAD LINK';   pre = '' },
    @{ n = 'link into a gitignored path';  file = 'docs/B-ignored.md';   body = "[dist](../dist/kit.exe)`n";      needle = 'GITIGNORED';  pre = @('dist/kit.exe', 'MZ') },
    @{ n = 'untracked-but-present target'; file = 'docs/C-untracked.md'; body = "[orphan](./drafts/orphan.md)`n"; needle = 'NOT tracked'; pre = @('docs/drafts/orphan.md', 'orphan') },
    @{ n = 'dead in-file anchor';          file = 'docs/D-anchor.md';    body = "# host`n`n[x](#no-such-heading)`n"; needle = 'DEAD ANCHOR'; pre = '' },
    @{ n = 'dead fragment in a good file'; file = 'docs/E-frag.md';      body = "[note](NOTE.md#nope)`n";         needle = 'DEAD FRAGMENT'; pre = '' },
    # The heading below sits inside a fence: GitHub does not link to it and
    # neither may the auditor. Backticks are single-quoted so they stay literal.
    @{ n = 'anchor only inside a code fence'; file = 'docs/F-fence.md';  body = (@('[x](#inside)', '```', '# inside', '```', '') -join "`n"); needle = 'DEAD ANCHOR'; pre = '' }
)
foreach ($lc in $laCases) {
    if ($lc.pre) { [void](Write-FixFile $laGood $lc.pre[0] $lc.pre[1]) }
    [void](Write-FixFile $laGood $lc.file $lc.body)
    # Stage ONLY the linking document. `git add -A` here would defeat the point of
    # the untracked case: it stages docs/drafts/orphan.md, the target becomes
    # tracked, the "on disk but not in the index" branch never runs, and the case
    # degrades into a passing link that exits 0 (measured: it did, twice).
    [void](Invoke-Git @('-C', $laGood, 'add', '--', $lc.file))
    [void](Invoke-Git @('-C', $laGood, 'commit', '-q', '-m', $lc.n))
    $r = Run-LinkAudit $laGood
    $laNf = @($r.out -split "`r?`n" | Where-Object { $_ -match '^FINDING ' }).Count
    Chk ($r.code -ne 0) ('rejects: ' + $lc.n + ' (exit ' + $r.code + ')')
    Chk ($laNf -eq 1) ('  reports exactly one finding, not two (findings=' + $laNf + ')')
    Chk ($r.out -match [regex]::Escape($lc.needle)) ('  and names it (' + $lc.needle + ')')
    # tear down and prove the baseline is whole again
    [void](Invoke-Git @('-C', $laGood, 'rm', '-q', '-f', $lc.file))
    [void](Invoke-Git @('-C', $laGood, 'commit', '-q', '-m', ('removed ' + $lc.n)))
    $rb = Run-LinkAudit $laGood
    Chk ($rb.code -eq 0) ('  baseline passes again after teardown (exit ' + $rb.code + ')')
}

$laEmpty = Join-Path $scratch 'links-empty'
[void](New-Item -ItemType Directory -Force -Path $laEmpty)
[void](Invoke-Git @('init', '-q', '-b', 'main', $laEmpty))
[void](Write-FixFile $laEmpty 'a.txt' "x`n")
[void](Invoke-Git @('-C', $laEmpty, 'add', '-A'))
[void](Invoke-Git @('-C', $laEmpty, 'commit', '-q', '-m', 'no md'))
$r = Run-LinkAudit $laEmpty
Chk ($r.code -ne 0) ('a repo with 0 tracked .md fails instead of passing vacuously (exit ' + $r.code + ')')
Chk ($r.out -match 'must be > 0') '  and names the guard'

# ===========================================================================
# gate 4: scripts/source-parity.ps1
# ===========================================================================
# docs/SOURCES.md and scripts/fetch-vendor.ps1 are two hand-written notations of
# one fact -- where the 15 vendor archives come from -- and the direction that
# matters for licensing is the one a reader cannot see: an origin the manifest
# fetches but the document does not publish.
Say ''
Say '=== gate 4: scripts/source-parity.ps1 ==='
$spTool = Join-Path $Repo 'scripts/source-parity.ps1'
if (-not (Test-Path -LiteralPath $spTool)) { Say ('FATAL: gate not found: ' + $spTool); exit 1 }
$spFix = Join-Path $scratch 'parity'

$hex = '0123456789abcdef'
$hex64 = $hex * 4                                  # 64 chars, ends in 'f'
$dTcl = $hex64
$dImg = ('fedcba9876543210' * 4)                   # 64, ends in '0' but BACKTICKED
$dTt = $hex64.Substring(0, 63) + '8'               # 64, ends in a digit, BACKTICKED
$dPin = $hex64.Substring(0, 63) + '0'              # 64, ends in a digit, BARE  <-- regression shape
$uTcl = 'https://example.invalid/tcl.tar.gz'
$uImg = 'https://example.invalid/img.tar.gz'
$uTt = 'https://example.invalid/tt.tar.gz'
$uPin = 'https://example.invalid/tt-pin.tar.gz'
$fTcl = 'tcl9.0.4-src.tar.gz'
$fImg = 'Img-2.1.2.tar.gz'
$fTt = 'tktreectrl-2.5.1.tar.gz'

$spDoc = @(
    '# Vendor sources'
    ''
    '| component | version | source | method | SHA-256 | size, B |'
    '|---|---|---|---|---|---|'
    ('| Tcl | 9.0.4 | `' + $uTcl + '` | GET | `' + $dTcl + '` | 11 866 337 |')
    ('| Img | 2.1.2 | `' + $uImg + '` | GET | `' + $dImg + '` | 12 544 404 |')
    ('| treectrl | 2.5.2 | `' + $uTt + '` | codeload | `' + $dTt + '` | 998 346 |')
    # The provided package: it arrives inside the Tcl tarball and has no row
    # of its own, so the map publishes it as a row of its own and the
    # manifest records it as a directory in the Tcl row's layout.provides.
    '| itcl | 4.3.8 | bundle in the Tcl tarball | - | derived | - |'
    ''
    'Pinned form of the movable ref (bare, as the real map writes it):'
    ''
    '```'
    ('tktreectrl    ' + $uPin)
    ($dPin + '   999 449 B')
    '```'
    ''
    'Archive -> tree:'
    ''
    ('* `' + $fTcl + '` -> build/tcl9.0.4/')
    ('* `' + $fImg + '` -> build/ext/Img-2.1.2/')
    ('* `' + $fTt + '` -> build/ext/')
    ''
) -join "`n"

# The rows are JSON now (vendor/manifest.json), so the fixture is a JSON file.
# It keeps the same three components and the same deliberately-bare pinned digest
# as the PowerShell table it replaced, so every injection below still asks the
# same question about the same shape.
$spScr = @(
    '{'
    '  "schema": 2,'
    '  "archives": ['
    '    {'
    '      "component": "Tcl",'
    ('      "file": "' + $fTcl + '",')
    '      "kind": "tgz",'
    ('      "url": "' + $uTcl + '",')
    ('      "sha256": "' + $dTcl + '",')
    '      "size": 11866337,'
    '      "movable": false,'
    '      "layout": { "scope": "core", "dir": "tcl9.0.4", "version": "9.0.4", "top": "tcl9.0.4", "provides": [ "itcl4.3.8" ] }'
    '    },'
    '    {'
    '      "component": "Img",'
    ('      "file": "' + $fImg + '",')
    '      "kind": "tgz",'
    ('      "url": "' + $uImg + '",')
    ('      "sha256": "' + $dImg + '",')
    '      "size": 12544404,'
    '      "movable": false,'
    '      "layout": { "scope": "ext", "dir": "Img-2.1.2", "version": "2.1.2", "top": "Img-2.1.2" }'
    '    },'
    '    {'
    '      "component": "tktreectrl",'
    ('      "file": "' + $fTt + '",')
    '      "kind": "tgz",'
    ('      "url": "' + $uTt + '",')
    ('      "sha256": "' + $dTt + '",')
    '      "size": 998346,'
    '      "movable": true,'
    ('      "pin_url": "' + $uPin + '",')
    ('      "pin_sha256": "' + $dPin + '",')
    '      "pin_size": 999449,'
    '      "layout": { "scope": "ext", "dir": "tktreectrl-2.5.1", "version": "2.5.2", "top_prefix": "tktreectrl-" }'
    '    }'
    '  ]'
    '}'
    ''
) -join "`n"

function Write-Parity([string]$docTxt, [string]$scrTxt) {
    if (Test-Path -LiteralPath $spFix) { Remove-Item -LiteralPath $spFix -Recurse -Force }
    [void](New-Item -ItemType Directory -Force -Path (Join-Path $spFix 'docs'))
    [void](New-Item -ItemType Directory -Force -Path (Join-Path $spFix 'vendor'))
    [System.IO.File]::WriteAllBytes((Join-Path $spFix 'docs\SOURCES.md'), $enc.GetBytes(($docTxt -replace "`r`n", "`n")))
    [System.IO.File]::WriteAllBytes((Join-Path $spFix 'vendor\manifest.json'), $enc.GetBytes(($scrTxt -replace "`r`n", "`n")))
}
function Run-SourceParity {
    $prev2 = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $o2 = (& powershell -NoProfile -ExecutionPolicy Bypass -File $spTool -RepoRel $spFix 2>&1 | Out-String)
    $c2 = $LASTEXITCODE
    $ErrorActionPreference = $prev2
    return @{ code = $c2; out = [string]$o2 }
}

# The fixture deliberately reproduces the shape that broke the checker on the
# real documents: the pinned digest is written BARE with its size after it, so
# stripping whitespace from the whole line merges the tail of the hex digest into
# the size. Three assertions lock that shape in -- a future edit that makes the
# fixture "tidier" must not be able to retire the regression quietly.
$spPinLine = ((@($spDoc -split "`n") | Where-Object { $_.Contains($dPin) }) -join '')
$spTtLine = ((@($spDoc -split "`n") | Where-Object { $_.Contains($dTt) }) -join '')
Chk ($dPin.Length -eq 64 -and [char]::IsDigit($dPin[$dPin.Length - 1])) 'fixture: the pinned digest is 64 hex and ENDS IN A DIGIT'
Chk ($spPinLine.Contains($dPin) -and -not $spPinLine.Contains([string][char]96)) 'fixture: that digest appears BARE (no backticks) next to its size'
Chk ($spTtLine.Contains([string][char]96)) 'fixture: the branch digest is backticked, so only the pin line exercises the merge'
Write-Parity $spDoc $spScr
$r = Run-SourceParity
Chk ($r.code -eq 0) ('valid fixture passes (exit ' + $r.code + ') -- without this the findings below prove nothing')
if ($r.code -ne 0) { foreach ($ln in ($r.out -split "`r?`n")) { if ($ln.Trim()) { Say ('      | ' + $ln.Trim()) } } }
Chk ($r.out -match 'rows fully harvested: 3') '  and harvested all 3 manifest rows (a count of 0 means the notation was not understood)'
Chk ($r.out -match 'version cells checked against layout.version: 3/3') '  and compared all 3 version cells with the manifest'
Chk ($r.out -match 'provided packages checked: 1/1') '  and compared the provided package with its directory'
Chk ($r.out -match 'pin triples: 1') '  and exercised the pinned-ref leg once'
Chk ($r.out -match 'with its digest: 3/3') '  and matched every size on its digest line'
Chk ($r.out -match 'tktreectrl -> treectrl') '  and reported the declared name alias'
Chk ($r.out -match 'SOURCE-PARITY OK') '  and printed the success verdict'

# Twelve branches. The last three are vacuity guards, not content defects: they
# ask what happens when the parser understands nothing at all, which is the case
# a parity check is most likely to survive silently.
$spCases = @(
    @{ n = 'URL fetched but not published';            docMut = { param($di, $si) $di.Replace($uTcl, 'gone') }; scrMut = $null; needle = 'URL fetched but not published' },
    @{ n = 'digest enforced but not published';        docMut = { param($di, $si) $di.Replace($dTcl, 'gone') }; scrMut = $null; needle = 'SHA-256 enforced but not published' },
    @{ n = 'size moved off the digest line';           docMut = { param($di, $si) $di.Replace('| 11 866 337 |', '| - |') }; scrMut = $null; needle = 'is not on any' },
    @{ n = 'vendored filename not published';          docMut = { param($di, $si) $di.Replace($fTcl, 'gone') }; scrMut = $null; needle = 'vendored filename not published' },
    @{ n = 'URL in the map but never fetched';         docMut = { param($di, $si) $di.Replace('| Img |', ('| Ghost | 1.0 | `https://example.invalid/ghost.tar.gz` | GET | `0` | 1 |' + "`n" + '| Img |')) }; scrMut = $null; needle = 'never fetched by' },
    @{ n = 'component row renamed (alias must not swallow)'; docMut = { param($di, $si) $di.Replace('| treectrl |', '| Renamed |') }; scrMut = $null; needle = 'no table row' },
    @{ n = 'pinned URL not published';                 docMut = { param($di, $si) $di.Replace($uPin, 'gone') }; scrMut = $null; needle = 'pinned URL not published' },
    @{ n = 'pinned digest not published';              docMut = { param($di, $si) $di.Replace($dPin, 'gone') }; scrMut = $null; needle = 'pinned SHA-256 not published' },
    @{ n = 'pinned size off the pinned line';          docMut = { param($di, $si) $di.Replace(($dPin + '   999 449 B'), ($dPin + '   B')) }; scrMut = $null; needle = 'pinned size' },
    @{ n = 'manifest row lost a field';                docMut = $null; scrMut = { param($si, $di) $si.Replace('"size": 11866337,', '') }; needle = 'did not yield' },
    @{ n = 'manifest notation unrecognised';           docMut = $null; scrMut = { param($si, $di) $si.Replace('"archives"', '"archivez"') }; needle = 'yielded no archives array' },
    @{ n = 'map has no URL-bearing table rows';        docMut = { param($di, $si) $di.Replace($uTcl, 'gone').Replace($uImg, 'gone').Replace($uTt, 'gone') }; scrMut = $null; needle = '0 URL-bearing table rows' },
    # The version column. The check is per ROW, so a version shared by two
    # components (tklib and dyncall are both 0.9) must still be caught on the
    # row that went stale -- that is the whole point of resolving the row by
    # name instead of searching the document.
    @{ n = 'the map publishes a stale version';        docMut = { param($di, $si) $di.Replace('| Tcl | 9.0.4 |', '| Tcl | 9.0.3 |') }; scrMut = $null; needle = 'declared version for Tcl' },
    @{ n = 'the manifest version moved';               docMut = $null; scrMut = { param($si, $di) $si.Replace('"version": "2.1.2"', '"version": "2.1.3"') }; needle = 'declared version for Img' },
    @{ n = 'a provided package has a stale version';   docMut = { param($di, $si) $di.Replace('| itcl | 4.3.8 |', '| itcl | 4.3.7 |') }; scrMut = $null; needle = 'provided package itcl4.3.8' },
    @{ n = 'a provided package has no version cell';   docMut = { param($di, $si) $di.Replace('| itcl | 4.3.8 |', '| itcl | |') }; scrMut = $null; needle = 'provided package itcl4.3.8' }
)
foreach ($sc in $spCases) {
    $spDt = $spDoc
    $spSt = $spScr
    if ($sc.docMut) { $spDt = & ($sc.docMut) $spDoc $spScr }
    if ($sc.scrMut) { $spSt = & ($sc.scrMut) $spScr $spDoc }
    Write-Parity $spDt $spSt
    $r = Run-SourceParity
    Chk ($r.code -ne 0) ('rejects: ' + $sc.n + ' (exit ' + $r.code + ')')
    Chk ($r.out -match [regex]::Escape($sc.needle)) ('  and names it (' + $sc.needle + ')')
}
Write-Parity $spDoc $spScr
$r = Run-SourceParity
Chk ($r.code -eq 0) ('the undamaged fixture passes again after all ' + $spCases.Count + ' injections (exit ' + $r.code + ')')

# ===========================================================================
# gate 5: scripts/verify-release-archives.ps1
# ===========================================================================
# This verifier reads a whole tree (-Repo), not a single zip, so its fixture is
# a miniature repository: a version source, dist\<chain>\ executables, the two
# archives, and a SHA256SUMS.txt that describes them. Every case rebuilds that
# tree from scratch and then breaks exactly one thing. Cases that rebuild an
# archive also rewrite the checksum list afterwards, so the case is not reported
# as failing for a second, unintended reason -- the same discipline the docs
# fixture above documents.
$raGate = Join-Path $Repo 'scripts/verify-release-archives.ps1'
if (-not (Test-Path -LiteralPath $raGate)) { Say ('FATAL: gate not found: ' + $raGate); exit 1 }
# Add-ZipDir / Add-ZipFile pin entry timestamps to the DOS epoch; a fixture
# built with the raw .NET API instead would fail the pinning assertion in the
# baseline and every case would then report the same finding.
. (Join-Path $Repo 'scripts\zip-entry.ps1')

$raVer    = '9.9'
$raChains = @('msvc', 'mingw')
$raDir    = Join-Path $scratch 'relarch'

function Write-RelArchZip([string]$raRoot, [string]$chain, [string[]]$exeNames, [string]$mode) {
    $name = 'tclwinkit-' + $chain + '-' + $raVer
    $path = Join-Path $raRoot ('build\release-stage\' + $name + '.zip')
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    $srcDir = Join-Path $raRoot ('dist\' + $chain)
    $za = [System.IO.Compression.ZipFile]::Open($path, 'Create')
    try {
        if ($mode -ne 'NoTopDir') { Add-ZipDir -Zip $za -Name ($name + '/') }
        foreach ($exe in ($exeNames | Sort-Object)) {
            $entryName = ($name + '/' + $exe)
            if ($mode -eq 'NoTopDir') { $entryName = $exe }
            if ($mode -eq 'Backslash') { $entryName = ($name + '\' + $exe) }
            $src = Join-Path $srcDir $exe
            if (-not (Test-Path -LiteralPath $src)) {
                # An entry whose source is NOT in dist: the ExtraFile case. The
                # blob is written under release-stage rather than dist, so it
                # cannot be mistaken for a shipped executable.
                $src = Join-Path $raRoot ('build\release-stage\extra-' + $exe)
                [System.IO.File]::WriteAllBytes($src, $enc.GetBytes("not shipped in dist $chain`n"))
            }
            if ($mode -eq 'BadTime') {
                $e = $za.CreateEntry($entryName, [System.IO.Compression.CompressionLevel]::Optimal)
                # deliberately left unstamped: CreateEntry takes the current
                # time, which is the drift the pinning assertion exists to catch
                $in = [System.IO.File]::OpenRead($src)
                try {
                    $o = $e.Open()
                    try { $in.CopyTo($o) } finally { $o.Dispose() }
                } finally { $in.Dispose() }
            } else {
                Add-ZipFile -Zip $za -Source $src -Name $entryName
            }
        }
    } finally { $za.Dispose() }
}

function Write-RelArchSum([string]$raRoot) {
    $stage = Join-Path $raRoot 'build\release-stage'
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# SHA256SUMS.txt -- tclwinkit ' + $raVer)
    $lines.Add('# fixture for gate 5 of check-gates-selftest')
    $lines.Add("# lines are '<sha256> *<asset>'")
    foreach ($ch in $raChains) {
        $n = 'tclwinkit-' + $ch + '-' + $raVer + '.zip'
        $p = Join-Path $stage $n
        if (Test-Path -LiteralPath $p) {
            $lines.Add(((Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower() + ' *' + $n))
        }
    }
    [System.IO.File]::WriteAllText((Join-Path $stage 'SHA256SUMS.txt'), (($lines -join "`n") + "`n"), $enc)
}

function New-RelArchFixture([string]$raRoot) {
    if (Test-Path -LiteralPath $raRoot) { Remove-Item -LiteralPath $raRoot -Recurse -Force }
    foreach ($d in @('src\kit\vfs\lib', 'dist\msvc', 'dist\mingw', 'build\release-stage')) {
        [void](New-Item -ItemType Directory -Force -Path (Join-Path $raRoot $d))
    }
    [System.IO.File]::WriteAllText((Join-Path $raRoot 'src\kit\vfs\lib\kit_init.tcl'),
        ("namespace eval ::winkit {`n    variable version " + $raVer + "`n}`n"), $enc)
    # Distinct bytes per chain and per flavour: identical blobs would let a
    # cross-chain mix-up pass as byte-identical content.
    foreach ($ch in $raChains) {
        foreach ($exe in @('tclwin.exe', 'tkwin.exe')) {
            [System.IO.File]::WriteAllBytes((Join-Path $raRoot ('dist\' + $ch + '\' + $exe)),
                $enc.GetBytes(('fixture ' + $ch + ' ' + $exe + "`n" + ('x' * 2048))))
        }
    }
    foreach ($ch in $raChains) {
        Write-RelArchZip $raRoot $ch @('tclwin.exe', 'tkwin.exe') ''
    }
    Write-RelArchSum $raRoot
}

Say ''
Say '=== gate 5: scripts/verify-release-archives.ps1 ==='
New-RelArchFixture $raDir
$r = Run-Gate $raGate @('-Repo', $raDir)
Chk ($r.code -eq 0) ('valid synthetic tree passes (exit ' + $r.code + ')')
if ($r.code -ne 0) {
    @($r.out -split "`r?`n" | Where-Object { $_ -match 'FAIL' }) | Select-Object -First 6 | ForEach-Object { '      ' + $_.Trim() }
}

$raCases = @(
    @{ n = 'checksum list lies about an archive'; needle = 'SHA256SUMS.txt entry matches the file on disk'; mut = {
        param($raRoot)
        # (?m) matters: without it ^ anchors only at the start of the whole
        # string and the replacement silently does nothing, which would turn
        # this case into a vacuous pass.
        $p = Join-Path $raRoot 'build\release-stage\SHA256SUMS.txt'
        $t = [System.IO.File]::ReadAllText($p)
        $t = $t -replace '(?m)^[0-9a-f]{64}( \*tclwinkit-msvc-)', (('0' * 64) + '$1')
        [System.IO.File]::WriteAllText($p, $t, $enc)
    } },
    @{ n = 'checksum list has no entry for an archive'; needle = 'has no entry for'; mut = {
        param($raRoot)
        $p = Join-Path $raRoot 'build\release-stage\SHA256SUMS.txt'
        $keep = @([System.IO.File]::ReadAllLines($p) | Where-Object { $_ -notmatch 'tclwinkit-mingw-' })
        [System.IO.File]::WriteAllText($p, (($keep -join "`n") + "`n"), $enc)
    } },
    @{ n = 'one archive is missing'; needle = 'expected archive present'; mut = {
        param($raRoot)
        Remove-Item -LiteralPath (Join-Path $raRoot 'build\release-stage\tclwinkit-mingw-9.9.zip') -Force
    } },
    @{ n = 'an archive of another version left beside them'; needle = 'unexpected archive of another version'; mut = {
        param($raRoot)
        Copy-Item -LiteralPath (Join-Path $raRoot 'build\release-stage\tclwinkit-msvc-9.9.zip') `
                  -Destination (Join-Path $raRoot 'build\release-stage\tclwinkit-msvc-9.8.zip')
    } },
    @{ n = 'no top-level directory in the archive'; needle = 'directory entries: 0'; mut = {
        param($raRoot)
        Write-RelArchZip $raRoot 'msvc' @('tclwin.exe', 'tkwin.exe') 'NoTopDir'
        Write-RelArchSum $raRoot
    } },
    @{ n = 'entry timestamps not pinned'; needle = 'not pinned to 1980-01-01'; mut = {
        param($raRoot)
        Write-RelArchZip $raRoot 'msvc' @('tclwin.exe', 'tkwin.exe') 'BadTime'
        Write-RelArchSum $raRoot
    } },
    @{ n = 'backslash in an entry name'; needle = 'backslash entry names'; mut = {
        param($raRoot)
        Write-RelArchZip $raRoot 'msvc' @('tclwin.exe', 'tkwin.exe') 'Backslash'
        Write-RelArchSum $raRoot
    } },
    @{ n = 'an executable dropped from the archive'; needle = 'dist files absent from the archive'; mut = {
        param($raRoot)
        Write-RelArchZip $raRoot 'msvc' @('tclwin.exe') ''
        Write-RelArchSum $raRoot
    } },
    @{ n = 'archive carries a file that is not in dist'; needle = 'archive entries with no dist source'; mut = {
        param($raRoot)
        Write-RelArchZip $raRoot 'msvc' @('tclwin.exe', 'tkwin.exe', 'tksafe.exe') ''
        Write-RelArchSum $raRoot
    } },
    @{ n = 'dist holds a file outside the allowlist'; needle = 'outside the allowlist'; mut = {
        param($raRoot)
        # One stray file trips two assertions on purpose: it is not on the
        # allowlist AND it is not packed. Both describe the same defect, so the
        # case still names it; this is not a second unrelated failure.
        [System.IO.File]::WriteAllBytes((Join-Path $raRoot 'dist\mingw\leftover.exe'), $enc.GetBytes("stray`n"))
    } },
    @{ n = 'dist lost an executable the archive still carries'; needle = 'holds 1 file(s)'; mut = {
        param($raRoot)
        Remove-Item -LiteralPath (Join-Path $raRoot 'dist\msvc\tkwin.exe') -Force
    } }
)
foreach ($c in $raCases) {
    New-RelArchFixture $raDir
    & ($c.mut) $raDir
    $r = Run-Gate $raGate @('-Repo', $raDir)
    Chk ($r.code -ne 0) ('  rejects: ' + $c.n + ' (exit ' + $r.code + ')')
    Chk ($r.out -match [regex]::Escape($c.needle)) ('    and names it (' + $c.needle + ')')
}
New-RelArchFixture $raDir
$r = Run-Gate $raGate @('-Repo', $raDir)
Chk ($r.code -eq 0) ('the undamaged fixture passes again after all ' + $raCases.Count + ' injections (exit ' + $r.code + ')')

# ===========================================================================
# gate 6: scripts/layout-parity.ps1
# ===========================================================================
# The layout gate compares the directories the build scripts address with the
# directories the manifest says will be unpacked. Its fixture is a miniature
# REPOSITORY, not a pair of documents: the gate reads the tracked scripts of
# the tree it is given, so the fixture has to be a git repo with scripts
# tracked in it.
#
# The fixture carries a FOUR-ROW manifest and two scripts addressing exactly
# those four trees. A bigger manifest would make the baseline fail for the
# RIGHT reason (rows nobody addresses), which is a different gate and a
# different test.
Say ''
Say '=== gate 6: scripts/layout-parity.ps1 ==='
$lpTool = Join-Path $Repo 'scripts/layout-parity.ps1'
if (-not (Test-Path -LiteralPath $lpTool)) { Say ('FATAL: gate not found: ' + $lpTool); exit 1 }
$lpFix = Join-Path $scratch 'layout'

# The four trees the fixture's scripts address, and the scripts that do it.
# The third script uses the SECOND addressing form -- Join-Path <scope>
# 'name\...' -- because a script may name a vendor tree either way. Measured
# 2026-12-04: the gate understood only the first form, and when the
# assemble scripts were translated onto the manifest helper it reported
# tklib, iwidgets and TclReadLine as addressed by nobody -- while
# make-licenses.ps1 was addressing all three through this very form.
$lpFiles = @{
    'scripts/build-msvc-ext.bat' = 'set X=%EXT%\rl_json-0.17.8' + "`n" + 'set Y=%EXT%\tkdnd-2.9.5' + "`n"
    'scripts/assemble-msvc-kit.ps1' = '$Ext = "$Root\build\msvc\ext"' + "`n" +
                                       '$Common = "$Root\build\common"' + "`n" +
                                       'Copy-Item "$Ext\twapi-5.2.0\library\*.tcl" x' + "`n" +
                                       'Copy-Item "$Common\tcllib-2.0\modules\*" y' + "`n"
    'scripts/make-licenses.ps1' = '$common = Join-Path $Repo ''build\common''' + "`n" +
                                  '$ext = Join-Path $Repo ''build\msvc\ext''' + "`n" +
                                  '$Copy = @{ ''tklib/license.terms'' = (Join-Path $common ''tklib-0.9\license.terms'') }' + "`n" +
                                  '$Copy = @{ ''twapi/LICENSE'' = (Join-Path $ext ''twapi-5.2.0\LICENSE'') }' + "`n"
}
$lpKeep = @('rl_json', 'tkdnd', 'TWAPI', 'tcllib', 'tklib')

function Write-LayoutFixture($mutManifest, $mutRules, $mutFiles) {
    if (Test-Path -LiteralPath $lpFix) { Remove-Item -LiteralPath $lpFix -Recurse -Force }
    [void](New-Item -ItemType Directory -Force -Path (Join-Path $lpFix 'scripts'))
    [void](New-Item -ItemType Directory -Force -Path (Join-Path $lpFix 'vendor'))
    $body = @{}
    foreach ($k in $lpFiles.Keys) { $body[$k] = $lpFiles[$k] }
    if ($mutFiles) { foreach ($k in $mutFiles.Keys) { $body[$k] = $mutFiles[$k] } }
    foreach ($k in $body.Keys) {
        [System.IO.File]::WriteAllBytes((Join-Path $lpFix ($k -replace '/', '\')), $enc.GetBytes(($body[$k] -replace "`r`n", "`n")))
    }
    $rules = Get-Content -LiteralPath (Join-Path $Repo 'scripts/vendor-layout.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($mutRules) { $rules = & $mutRules $rules }
    [System.IO.File]::WriteAllBytes((Join-Path $lpFix 'scripts\vendor-layout.json'), $enc.GetBytes((($rules | ConvertTo-Json -Depth 8) -replace "`r`n", "`n")))
    $man = Get-Content -LiteralPath (Join-Path $Repo 'vendor/manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $man.archives = @($man.archives | Where-Object { $lpKeep -contains $_.component })
    if ($mutManifest) { $man = & $mutManifest $man }
    [System.IO.File]::WriteAllBytes((Join-Path $lpFix 'vendor\manifest.json'), $enc.GetBytes((($man | ConvertTo-Json -Depth 8) -replace "`r`n", "`n")))
    # The gate reads the tracked scripts of the tree it is given, so the
    # fixture has to be a git repository with them tracked.
    [void](Invoke-Git @('init', '-q', '-b', 'main', $lpFix))
    [void](Invoke-Git @('-C', $lpFix, 'config', 'user.email', 'fixture@invalid.example'))
    [void](Invoke-Git @('-C', $lpFix, 'config', 'user.name', 'fixture'))
    [void](Invoke-Git @('-C', $lpFix, 'add', '-A'))
}
function Run-LayoutParity {
    $prev3 = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $o3 = (& powershell -NoProfile -ExecutionPolicy Bypass -File $lpTool -Repo $lpFix 2>&1 | Out-String)
    $c3 = $LASTEXITCODE
    $ErrorActionPreference = $prev3
    return @{ code = $c3; out = [string]$o3 }
}

Write-LayoutFixture $null $null $null
$r = Run-LayoutParity
Chk ($r.code -eq 0) ('valid fixture passes (exit ' + $r.code + ') -- without this the findings below prove nothing')
if ($r.code -ne 0) { foreach ($ln in ($r.out -split "`r?`n")) { if ($ln.Trim()) { Say ('      | ' + $ln.Trim()) } } }
Chk ($r.out -match 'manifest destinations: 5') '  and harvested the 5 manifest destinations (a count of 0 means the notation was not understood)'
Chk ($r.out -match 'script destinations: 5') '  and harvested the 5 script destinations'
Chk ($r.out -match 'LAYOUT-PARITY OK') '  and printed the success verdict'
# The baseline fails by NAME if the gate cannot see the Join-Path form:
# tklib is addressed ONLY that way in the fixture, so a gate that understands
# one form reports "which no build script addresses" and the baseline fails.
Chk ($r.out -notmatch 'tklib') '  and did not lose the Join-Path-addressed tree'

# Eleven branches. The last one is a vacuity guard: it asks what happens when
# the script side understands nothing at all, which is the case a parity check
# is most likely to survive silently.
$lpCases = @(
    @{ n = 'script addresses an unknown directory'; needle = 'no manifest row produces';
       man = $null; rules = $null; files = @{ 'scripts/build-msvc-ext.bat' = 'set X=%EXT%\rl_json-0.17.8' + "`n" + 'set Y=%EXT%\ghost-1.0' + "`n" } },
    # The %ROOT%-rooted form is its own case: it is the way msvc-env.bat spells
    # the core trees, and a prefix table without it silently drops that file
    # from the consumer set. Measured 2026-12-04: with %ROOT% missing, a real
    # tcl9.0.5 injected into msvc-env.bat passed the gate.
    @{ n = 'a %ROOT%-rooted path names an unknown tree'; needle = 'no manifest row produces';
       man = $null; rules = $null; files = @{ 'scripts/msvc-env.bat' = 'set "TCLROOT=%ROOT%\build\msvc\tcl9.0.5"' + "`n" } },
    @{ n = 'manifest row nobody addresses'; needle = 'which no build script addresses';
       man = { param($m)
            $extra = $m.archives | Where-Object { $_.component -eq 'rl_json' } | ConvertTo-Json -Depth 8 | ConvertFrom-Json
            $extra.component = 'orphan'; $extra.file = 'orphan-1.0.tar.gz'
            $extra.layout = [pscustomobject]@{ scope = 'ext'; dir = 'orphan-1.0'; chains = @('msvc'); version = '1.0'; top = 'orphan-1.0' }
            $m.archives = @($m.archives) + @($extra); $m };
       rules = $null; files = $null },
    @{ n = 'script and manifest disagree about the scope'; needle = 'but the manifest produces';
       man = { param($m) ($m.archives | Where-Object { $_.component -eq 'tcllib' }).layout.scope = 'ext'; $m }; rules = $null; files = $null },
    @{ n = 'two rows share one destination'; needle = 'share the destination';
       man = { param($m) ($m.archives | Where-Object { $_.component -eq 'tkdnd' }).layout.dir = 'rl_json-0.17.8'; $m }; rules = $null; files = $null },
    @{ n = 'manifest row without a layout'; needle = 'has no layout object';
       man = { param($m) ($m.archives | Where-Object { $_.component -eq 'rl_json' }).PSObject.Properties.Remove('layout'); $m }; rules = $null; files = $null },
    @{ n = 'manifest row without layout.dir'; needle = 'has no layout.dir';
       man = { param($m) ($m.archives | Where-Object { $_.component -eq 'rl_json' }).layout.PSObject.Properties.Remove('dir'); $m }; rules = $null; files = $null },
    @{ n = 'manifest scope no template covers'; needle = 'which no template covers';
       man = { param($m) ($m.archives | Where-Object { $_.component -eq 'rl_json' }).layout.scope = 'nowhere'; $m }; rules = $null; files = $null },
    @{ n = 'manifest is not readable JSON'; needle = 'is not readable JSON';
       man = $null; rules = $null; files = $null; raw = '{ not json' },
    @{ n = 'manifest yields no archives array'; needle = 'yielded no archives array';
       man = $null; rules = $null; files = $null; raw = '{"schema": 2}' },
    @{ n = 'layout rules declare no scopePaths'; needle = 'declare no scopePaths';
       man = $null; rules = { param($r) $r.rules.PSObject.Properties.Remove('scopePaths'); $r }; files = $null },
    @{ n = 'no script addresses anything'; needle = '0 script destinations harvested';
       man = $null; rules = $null; files = @{ 'scripts/build-msvc-ext.bat' = 'rem nothing here' + "`n";
                  'scripts/assemble-msvc-kit.ps1' = 'rem nothing here either' + "`n";
                  'scripts/make-licenses.ps1' = 'rem nothing here either' + "`n" } }
)
foreach ($lc in $lpCases) {
    Write-LayoutFixture $lc.man $lc.rules $lc.files
    if ($lc.raw) {
        [System.IO.File]::WriteAllBytes((Join-Path $lpFix 'vendor\manifest.json'), $enc.GetBytes($lc.raw))
    }
    $r = Run-LayoutParity
    Chk ($r.code -ne 0) ('rejects: ' + $lc.n + ' (exit ' + $r.code + ')')
    Chk ($r.out -match [regex]::Escape($lc.needle)) ('  and names it (' + $lc.needle + ')')
}
Write-LayoutFixture $null $null $null
$r = Run-LayoutParity
Chk ($r.code -eq 0) ('the undamaged fixture passes again after all ' + $lpCases.Count + ' injections (exit ' + $r.code + ')')

# ===========================================================================
# gate 7: scripts/vendor-manifest.ps1 -- the shared reader
# ===========================================================================
# The helper exists so the build scripts stop repeating directory names, and
# that is only worth anything if it returns EXACTLY the paths the scripts
# hardcode today. So this gate asserts the paths against literals that were
# read out of the build scripts -- not out of the manifest, which would make
# the assertion circular.
#
# It also asserts the thing that makes the helper worth having: the three
# version-like values stay INDEPENDENT. tktreectrl's tree declares 2.5.2 while
# its archive and its directory say 2.5.1, so a helper that derived the
# directory from the version, or the version from the directory, would answer
# 2.5.1 for all three.
Say ''
Say '=== gate 7: scripts/vendor-manifest.ps1 ==='
$vmTool = Join-Path $Repo 'scripts/vendor-manifest.ps1'
if (-not (Test-Path -LiteralPath $vmTool)) { Say ('FATAL: helper not found: ' + $vmTool); exit 1 }

# The paths the build scripts hardcode today. The source of each is named:
# msvc-env.bat, build-msvc-ext2.bat, build-docs-artifact.ps1,
# assemble-msvc-kit.ps1, make-licenses.ps1.
$vmPaths = @(
    @{ c = 'Tcl';         chain = 'msvc';  p = 'build\msvc\tcl9.0.4' },
    @{ c = 'Tcl';         chain = 'mingw'; p = 'build\mingw\tcl9.0.4' },
    @{ c = 'Tk';          chain = 'msvc';  p = 'build\msvc\tk9.0.4' },
    @{ c = 'Tk';          chain = 'mingw'; p = 'build\mingw\tk9.0.4' },
    @{ c = 'tcllib';      chain = 'msvc';  p = 'build\common\tcllib-2.0' },
    @{ c = 'tklib';       chain = 'msvc';  p = 'build\common\tklib-0.9' },
    @{ c = 'iwidgets';    chain = 'msvc';  p = 'build\common\iwidgets-4.1.1' },
    @{ c = 'CAWT';        chain = 'msvc';  p = 'build\common\cawt-3.1.1' },
    @{ c = 'TclReadLine'; chain = 'msvc';  p = 'build\common\TclReadLine' },
    @{ c = 'Img';         chain = 'msvc';  p = 'build\msvc\ext\Img-2.1.2' },
    @{ c = 'Img';         chain = 'mingw'; p = 'build\mingw\ext\Img-2.1.2' },
    @{ c = 'TWAPI';       chain = 'msvc';  p = 'build\msvc\ext\twapi-5.2.0' },
    @{ c = 'dyncall';     chain = 'msvc';  p = 'build\msvc\ext\dyncall-0.9' },
    @{ c = 'rl_json';     chain = 'msvc';  p = 'build\msvc\ext\rl_json-0.17.8' },
    @{ c = 'tkdnd';       chain = 'msvc';  p = 'build\msvc\ext\tkdnd-2.9.5' },
    @{ c = 'tktreectrl';  chain = 'msvc';  p = 'build\msvc\ext\tktreectrl-2.5.1' },
    @{ c = 'mpexpr';      chain = 'msvc';  p = 'build\msvc\ext\mpexpr' },
    @{ c = 'itk';         chain = 'msvc';  p = 'build\msvc\ext\itk-4.2.7' }
)
$vmProv = @(
    @{ p = 'itcl4.3.8';          e = 'build\msvc\tcl9.0.4\pkgs\itcl4.3.8' },
    @{ p = 'thread3.0.6';        e = 'build\msvc\tcl9.0.4\pkgs\thread3.0.6' },
    @{ p = 'tdbcsqlite3-1.1.13'; e = 'build\msvc\tcl9.0.4\pkgs\tdbcsqlite3-1.1.13' }
)

# The helper is dot-sourced into this process, so its functions land here.
. $vmTool
$vmFail = 0
foreach ($e in $vmPaths) {
    $got = Get-VendorDir -Component $e.c -Chain $e.chain -Root $Repo
    $rel = $got.Substring($Repo.Length + 1)
    if ($rel -cne $e.p) {
        Say ('      MISMATCH ' + $e.c + ' ' + $e.chain + ': expected ' + $e.p + ' got ' + $rel)
        $vmFail++
    }
}
Chk ($vmFail -eq 0) ('the helper returns the paths the build scripts hardcode (' + $vmPaths.Count + ' cases)')
foreach ($x in $vmProv) {
    $got = Get-ProviderDir -Provider 'Tcl' -Package $x.p -Chain 'msvc' -Root $Repo
    $rel = $got.Substring($Repo.Length + 1)
    if ($rel -cne $x.e) {
        Say ('      PROVIDER MISMATCH ' + $x.p + ': expected ' + $x.e + ' got ' + $rel)
        $vmFail++
    }
}
Chk ($vmFail -eq 0) ('and the provided packages resolve inside their provider (' + $vmProv.Count + ' cases)')

# The three version-like values stay independent.
$vmDir = Get-VendorDirName -Component 'tktreectrl' -Root $Repo
$vmVer = Get-VendorVersion -Component 'tktreectrl' -Root $Repo
$vmFile = (Get-VendorRow -Component 'tktreectrl' -Root $Repo).file
Chk ($vmDir -ceq 'tktreectrl-2.5.1') ('the directory name is the layout.dir (got ' + $vmDir + ')')
Chk ($vmVer -ceq '2.5.2') ('the declared version is the layout.version (got ' + $vmVer + ')')
Chk ($vmFile -ceq 'tktreectrl-2.5.1.tar.gz') ('the archive name is the file field (got ' + $vmFile + ')')
Chk ($vmDir -cne $vmVer) 'the directory name and the declared version differ (they must not be merged)'

# The two roots are not mixed up: apply-patches.ps1 and make-patches.ps1 read
# the manifest from -Root (a throwaway copy of the trees) while the rules live
# next to the script, in the repository.
$vmAlt = Join-Path $scratch 'alt-rules'
[void](New-Item -ItemType Directory -Force -Path (Join-Path $vmAlt 'scripts'))
$vmAltRules = Get-Content -LiteralPath (Join-Path $Repo 'scripts/vendor-layout.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$vmAltRules.rules.scopePaths.ext = 'build/{chain}/EXT-ELSEWHERE'
[System.IO.File]::WriteAllText((Join-Path $vmAlt 'scripts\vendor-layout.json'), ($vmAltRules | ConvertTo-Json -Depth 8), $enc)
$vmAltPath = Get-VendorDir -Component 'itk' -Chain 'msvc' -Root $Repo -RulesRoot $vmAlt
Chk ($vmAltPath.Substring($Repo.Length + 1) -ceq 'build\msvc\EXT-ELSEWHERE\itk-4.2.7') 'the rules root is honoured separately from the tree root'

# The named errors: a missing manifest, an unreadable one, a package the row
# does not provide, a scope no template covers.
$vmErr = 0
function Vm-ExpectThrow([scriptblock]$sb, [string]$needle) {
    try { $null = & $sb; return 1 } catch {
        if ($_.Exception.Message -notlike ('*' + $needle + '*')) { return 1 }
        return 0
    }
}
$vmErr += Vm-ExpectThrow { Get-VendorManifest -Root (Join-Path $scratch 'no-such-root') } 'vendor manifest missing'
$vmErr += Vm-ExpectThrow { Get-ProviderDir -Provider 'Tcl' -Package 'nosuch' -Root $Repo } 'does not provide'
$vmErr += Vm-ExpectThrow { Get-VendorScopePath -Scope 'nowhere' -Root $Repo } 'no path template for scope'
Chk ($vmErr -eq 0) ('the helper names every failure it reports (3 cases)')

# An unknown component is NOT an error: Get-VendorRow returns $null, by
# contract. A caller that cannot accept a null checks for it.
Chk ($null -eq (Get-VendorRow -Component 'Nope' -Root $Repo)) 'an unknown component returns null'
Chk ($null -eq (Get-VendorRow -Component 'tcl' -Root $Repo)) 'the component lookup is case-sensitive (tcl != Tcl)'

# ===========================================================================
# gate 8: scripts/make-notices.ps1 -- the generated notices document
# ===========================================================================
# THIRD-PARTY-NOTICES.md is generated from THIRD-PARTY-NOTICES.md.in with the
# manifest's versions, and the tracked copy must agree with both. The gate
# needs no vendor tree -- it reads the manifest, the template and the tracked
# document -- so it can run anywhere, and encoding.yml runs it on every push.
#
# The fixture is a miniature copy of that trio. Each case breaks exactly one
# of the three and the gate must fail AND name the difference: a gate that
# only says "mismatch" leaves the reader to find it.
Say ''
Say '=== gate 8: scripts/make-notices.ps1 ==='
$mnTool = Join-Path $Repo 'scripts/make-notices.ps1'
if (-not (Test-Path -LiteralPath $mnTool)) { Say ('FATAL: gate not found: ' + $mnTool); exit 1 }
$mnFix = Join-Path $scratch 'notices'
[void](New-Item -ItemType Directory -Force -Path (Join-Path $mnFix 'scripts'))
[void](New-Item -ItemType Directory -Force -Path (Join-Path $mnFix 'vendor'))
function Write-NoticesFixture($mutDoc, $mutTemplate, $mutManifest, $rawManifest) {
    foreach ($rel in @('scripts/make-notices.ps1', 'scripts/vendor-manifest.ps1')) {
        $src = (Get-Content -LiteralPath (Join-Path $Repo ($rel -replace '/', '\')) -Raw) -replace "`r`n", "`n"
        [System.IO.File]::WriteAllBytes((Join-Path $mnFix ($rel -replace '/', '\')), $enc.GetBytes($src))
    }
    $doc = Get-Content -LiteralPath (Join-Path $Repo 'THIRD-PARTY-NOTICES.md') -Raw
    $tpl = Get-Content -LiteralPath (Join-Path $Repo 'THIRD-PARTY-NOTICES.md.in') -Raw
    if ($mutDoc) { $doc = & $mutDoc $doc }
    if ($mutTemplate) { $tpl = & $mutTemplate $tpl }
    $docText = $doc -replace "`r`n", "`n"
    $tplText = $tpl -replace "`r`n", "`n"
    [System.IO.File]::WriteAllBytes((Join-Path $mnFix 'THIRD-PARTY-NOTICES.md'), $enc.GetBytes($docText))
    [System.IO.File]::WriteAllBytes((Join-Path $mnFix 'THIRD-PARTY-NOTICES.md.in'), $enc.GetBytes($tplText))
    if ($rawManifest) {
        [System.IO.File]::WriteAllBytes((Join-Path $mnFix 'vendor\manifest.json'), $enc.GetBytes($rawManifest))
    } else {
        $man = Get-Content -LiteralPath (Join-Path $Repo 'vendor/manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($mutManifest) { $man = & $mutManifest $man }
        $manText = ($man | ConvertTo-Json -Depth 8) -replace "`r`n", "`n"
        [System.IO.File]::WriteAllBytes((Join-Path $mnFix 'vendor\manifest.json'), $enc.GetBytes($manText))
    }
}
function Run-NoticesCheck {
    $prev4 = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $o4 = (& powershell -NoProfile -ExecutionPolicy Bypass -File $mnTool -Check -Repo $mnFix 2>&1 | Out-String)
    $c4 = $LASTEXITCODE
    $ErrorActionPreference = $prev4
    return @{ code = $c4; out = [string]$o4 }
}

Write-NoticesFixture $null $null $null $null
$r = Run-NoticesCheck
Chk ($r.code -eq 0) ('the valid fixture passes (exit ' + $r.code + ') -- without this the cases below prove nothing')
Chk ($r.out -match 'NOTICES OK') '  and prints the success verdict'

# Five cases. The last three are the ones that matter most: an unfilled
# placeholder, a missing template and an unreadable manifest are all ways the
# gate could degrade into a vacuous pass.
$mnCases = @(
    @{ n = 'the document disagrees with the template'; needle = 'tracked :'
       doc = { param($d) $d -replace '\| Tk core \+ `ttk` \| 9\.0\.4 \|', '| Tk core + `ttk` | 9.0.5 |' }
       tpl = $null; man = $null; raw = $null },
    @{ n = 'the manifest version moved'; needle = 'expected:'
       doc = $null
       tpl = { param($t) $t -replace '\{\{tkdnd\.version\}\}', '9.9.9' }
       man = $null; raw = $null },
    @{ n = 'a placeholder that no manifest row fills'; needle = 'unfilled placeholders'
       doc = $null
       tpl = { param($t) $t -replace '\{\{Tcl\.version\}\}', '{{Tcl.NOSUCH}}' }
       man = $null; raw = $null },
    @{ n = 'the template is missing'; needle = 'required file missing'
       doc = $null; tpl = $null; man = $null; raw = $null; dropTemplate = $true },
    @{ n = 'the manifest is not readable JSON'; needle = 'not readable JSON'
       doc = $null; tpl = $null; man = $null; raw = '{ not json' }
)
foreach ($mc in $mnCases) {
    Write-NoticesFixture $mc.doc $mc.tpl $mc.man $mc.raw
    if ($mc.dropTemplate) { Remove-Item -LiteralPath (Join-Path $mnFix 'THIRD-PARTY-NOTICES.md.in') -Force }
    $r = Run-NoticesCheck
    Chk ($r.code -ne 0) ('rejects: ' + $mc.n + ' (exit ' + $r.code + ')')
    Chk ($r.out -match [regex]::Escape($mc.needle)) ('  and names it (' + $mc.needle + ')')
}
Write-NoticesFixture $null $null $null $null
$r = Run-NoticesCheck
Chk ($r.code -eq 0) ('the fixture passes again after all ' + $mnCases.Count + ' injections (exit ' + $r.code + ')')

# ===========================================================================
# gate 9: scripts/fetch-vendor.ps1 -- the manifest reader it shares
# ===========================================================================
# fetch-vendor.ps1 is the only script here that DOWNLOADS, so a full run of it
# belongs to the sources job and not to this file. What this file proves is the
# part that can run anywhere: how it reads the manifest. It reads it through
# scripts/vendor-manifest.ps1, so a broken manifest must produce the SAME
# named error every other reader produces -- and that is worth a gate, because
# the alternative is a fetcher that fails with a null dereference on a
# half-written manifest and says nothing about which file was wrong.
#
# The fixture needs no archives: the fetcher reads the manifest BEFORE it looks
# at vendor/, so a manifest defect is reported before any download is even
# considered.
Say ''
Say '=== gate 9: scripts/fetch-vendor.ps1 ==='
$fvTool = Join-Path $Repo 'scripts/fetch-vendor.ps1'
if (-not (Test-Path -LiteralPath $fvTool)) { Say ('FATAL: gate not found: ' + $fvTool); exit 1 }
$fvFix = Join-Path $scratch 'fetch'
[void](New-Item -ItemType Directory -Force -Path (Join-Path $fvFix 'scripts'))
[void](New-Item -ItemType Directory -Force -Path (Join-Path $fvFix 'vendor'))
function Write-FetchFixture([string]$manifestText, [switch]$NoManifest) {
    foreach ($rel in @('scripts/fetch-vendor.ps1', 'scripts/vendor-manifest.ps1')) {
        # The intermediate variable is load-bearing: $enc.GetBytes($x -replace ...)
        # parses as GetBytes(byte[], index) and PowerShell cannot find that
        # overload.
        $src = (Get-Content -LiteralPath (Join-Path $Repo ($rel -replace '/', '\')) -Raw) -replace "`r`n", "`n"
        [System.IO.File]::WriteAllBytes((Join-Path $fvFix ($rel -replace '/', '\')), $enc.GetBytes($src))
    }
    $mp = Join-Path $fvFix 'vendor\manifest.json'
    if (Test-Path -LiteralPath $mp) { Remove-Item -LiteralPath $mp -Force }
    if (-not $NoManifest) {
        $mt = $manifestText -replace "`r`n", "`n"
        [System.IO.File]::WriteAllBytes($mp, $enc.GetBytes($mt))
    }
}
function Run-FetchVerify {
    $prev5 = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $o5 = (& powershell -NoProfile -ExecutionPolicy Bypass -File $fvTool -VerifyOnly -Root $fvFix 2>&1 | Out-String)
    $c5 = $LASTEXITCODE
    $ErrorActionPreference = $prev5
    return @{ code = $c5; out = [string]$o5 }
}

$fvGood = Get-Content -LiteralPath (Join-Path $Repo 'vendor/manifest.json') -Raw -Encoding UTF8
Write-FetchFixture $fvGood
$r = Run-FetchVerify
# The fixture has no archives, so the fetcher reaches the verification loop and
# reports every row missing -- which is the POINT: it got past the manifest.
Chk ($r.out -notmatch 'vendor manifest') '  and read the manifest without an error'
Chk ($r.out -match 'missing 15') '  and went on to verify the archives it found none of'

$fvCases = @(
    @{ n = 'the manifest is missing';           raw = ''; noManifest = $true; needle = 'vendor manifest missing' },
    @{ n = 'the manifest is not readable JSON'; raw = '{ not json'; noManifest = $false; needle = 'not readable JSON' },
    @{ n = 'the manifest has no archives array'; raw = '{"schema": 2}'; noManifest = $false; needle = 'yielded no archives array' }
)
foreach ($fc in $fvCases) {
    if ($fc.noManifest) { Write-FetchFixture '' -NoManifest } else { Write-FetchFixture $fc.raw }
    $r = Run-FetchVerify
    Chk ($r.code -ne 0) ('rejects: ' + $fc.n + ' (exit ' + $r.code + ')')
    Chk ($r.out -match [regex]::Escape($fc.needle)) ('  and names it (' + $fc.needle + ')')
}
Write-FetchFixture $fvGood
$r = Run-FetchVerify
Chk ($r.out -notmatch 'vendor manifest') ('the fixture reads the manifest again after all ' + $fvCases.Count + ' injections')

# ===========================================================================
# the encoding gates, against the real repository and the real artifacts
# ===========================================================================
Say ''
Say '=== the two encoding gates against this checkout ==='
# Gates 3 and 4 are NOT re-run against the real repository here: encoding.yml runs each
# of them as its own step, so doing it twice would only double the wall time of
# the job that has to stay cheap. Their ability to fail is what this file proves.
$hasArtifacts = (Test-Path -LiteralPath (Join-Path $Repo 'dist/msvc/tclwin.exe'))
$r = Run-Gate $checker @('-Repo', $Repo)
Chk ($r.code -eq 0) ('check-encoding on this checkout (exit ' + $r.code + $(if ($hasArtifacts) { ', artifacts present' } else { ', no artifacts' }) + ')')
if ($hasArtifacts) {
    $r2 = Run-Gate $checker @('-Repo', $Repo, '-RequireArtifacts')
    Chk ($r2.code -eq 0) ('check-encoding -RequireArtifacts with artifacts present (exit ' + $r2.code + ')')
    $r3 = Run-Gate $verifier @()
    Chk ($r3.code -eq 0) ('verify-docs-artifact on the real dist/ archive (exit ' + $r3.code + ')')
    # The release archives are built by a separate step, so they may be absent
    # even when dist/ is populated. Skip loudly rather than report a green run
    # that never looked at them.
    $raReal = @(Get-ChildItem -LiteralPath (Join-Path $Repo 'build\release-stage') -Filter 'tclwinkit-*.zip' -File -ErrorAction SilentlyContinue)
    if ($raReal.Count -ge 1) {
        $r4 = Run-Gate $raGate @('-Repo', $Repo)
        Chk ($r4.code -eq 0) ('verify-release-archives on the real build/release-stage archives (exit ' + $r4.code + ')')
    } else {
        Say '  skip  no release archives in build/release-stage; run build-release-archives.ps1 to exercise that leg'
    }
} else {
    Say '  skip  no built exes in dist/; the -RequireArtifacts leg and the real-archive legs need them'
}

Say ''
if (-not $Keep) {
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    Say ('scratch removed: ' + $scratch)
} else {
    Say ('scratch kept: ' + $scratch)
}
Say ('RESULT: failures ' + $fail)
if ($fail -eq 0) { 'CHECK-GATES-SELFTEST OK' } else { 'CHECK-GATES-SELFTEST FAILED' }
if ($fail -gt 200) { exit 200 }
exit $fail
