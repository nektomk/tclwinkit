# make-notices.ps1 -- generate THIRD-PARTY-NOTICES.md from its template.
#
# What this is for. The notices document is the mandatory attribution for
# every bundled component: it names the component, its version, its license
# and its copyright holders. The VERSION in those tables is a fact about the
# vendor tree, and the vendor manifest is the single source of that fact
# (docs/NOTES.md section 12.2). So the document carries the versions twice:
# once as prose, and once as a copy in a table that nobody re-checks.
#
# This script closes that copy. THIRD-PARTY-NOTICES.md.in holds the document
# with {{Component.version}} and {{Component.dir}} placeholders, and this
# script substitutes the manifest values. The generated file is TRACKED (like
# LICENSES/, which make-licenses.ps1 produces the same way), so a reader can
# read the document without running anything, and -Check proves the tracked
# file still agrees with the template and the manifest.
#
# Only two kinds of value are substituted:
#
#   layout.version   the version the unpacked tree declares about itself
#                    (AC_INIT / configure.ac / pkgIndex.tcl). This is what the
#                    notices publish, because the notices say what the
#                    component IS, not how the archive was named.
#   layout.dir       the directory the tree is unpacked into. It appears in
#                    the document where a path inside the tree is quoted
#                    (tcl9.0.4/compat/zlib, tk9.0.4/xlib/X11/).
#
# What is NOT substituted, and why:
#
#   * the kit.vfs package names (tcllib2.0, treectrl2.5.2, cawt, twapi).
#     Those are what the PACKAGE declares, not what the manifest says: the
#     treectrl package is named "treectrl" while the vendor row is
#     "tktreectrl", and CAWT and TWAPI carry no version at all. They stay
#     literals (docs/NOTES.md section 12.1: never derive one version from
#     another).
#   * versions of components that are NOT vendor rows: zlib 1.3.2, Bison
#     3.8.2, libpng 1.6.58, the tklib module versions (mentry 4.3.1,
#     tablelist 7.4.1, wcb 4.1.1). Those are bundles inside another archive
#     or module-level versions; the manifest has no row for them, and a
#     placeholder that cannot be filled would be a lie.
#   * the section numbers (### 1.1, ### 2.2): they LOOK like versions, and a
#     blind token substitution would rewrite them.
#
# The placeholders are named per component, and that is not decoration: the
# version tokens are ambiguous. "0.9" is both tklib's and dyncall's, "9.0.4"
# is both Tcl's and Tk's, "1.1" is both TclReadLine's and a section number,
# and "4.1.1" is both iwidgets' and the tklib module wcb's. A substitution by
# token would corrupt the document; a substitution by name cannot.
#
# Usage:
#     pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/make-notices.ps1
#     pwsh ... -File scripts/make-notices.ps1 -Check     # CI: verify, don't write
#
# Read-only apart from the generated file. Exit code 0 on success.
[CmdletBinding()]
param(
    [string]$Repo,
    [switch]$Check
)

$ErrorActionPreference = 'Stop'
# $PSScriptRoot is not populated during parameter binding on Windows PowerShell 5.1
if (-not $Repo) {
    $here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Definition }
    $Repo = Split-Path -Parent $here
}
$Repo = (Resolve-Path -LiteralPath $Repo).Path

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$TemplatePath = Join-Path $Repo 'THIRD-PARTY-NOTICES.md.in'
$OutputPath = Join-Path $Repo 'THIRD-PARTY-NOTICES.md'
# Only the TEMPLATE is required. The generated document is the output, and a
# first run on a tree where it does not exist yet must produce it, not fail:
# requiring it would make the generator unable to create the file it exists to
# create.
if (-not (Test-Path -LiteralPath $TemplatePath)) { throw 'required file missing: ' + $TemplatePath }

# The manifest is read through the shared reader, so a missing file, an
# unreadable JSON or a manifest with no rows is a NAMED error rather than a
# null that surfaces later as a document full of empty placeholders.
. (Join-Path $Repo 'scripts\vendor-manifest.ps1')
$Manifest = Get-VendorManifest -Root $Repo

# The placeholder set. It is built from the manifest rows, so a new vendor
# component is available without touching this script; only the components
# the notices actually mention get a placeholder.
$values = @{}
foreach ($a in @($Manifest.archives)) {
    $c = $a.component
    if (-not $a.layout) { throw ('vendor manifest row ' + $c + ' has no layout object') }
    if ($a.layout.version) { $values[$c + '.version'] = $a.layout.version }
    if ($a.layout.dir) { $values[$c + '.dir'] = $a.layout.dir }
}
Write-Output ('manifest rows: ' + @($Manifest.archives).Count + '   placeholder values: ' + $values.Count)

$template = $Utf8NoBom.GetString([System.IO.File]::ReadAllBytes($TemplatePath))
# The template is LF (like the generated file); the repository normalizes
# markdown to LF in the index and in the worktree.
$template = $template -replace "`r`n", "`n"

# Substitute by name. The regex is built from the placeholder names, so an
# unknown placeholder in the template is left alone and reported below rather
# than silently dropped.
$names = @($values.Keys | Sort-Object -Property @{ Expression = { $_.Length } } -Descending)
$pattern = '\{\{(' + (($names | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')\}\}'
$out = [regex]::Replace($template, $pattern, {
    param($m)
    $values[$m.Groups[1].Value]
})

# Every placeholder must have been filled. An unfilled one would ship a
# literal "{{Tcl.version}}" into the attribution document -- and it is also
# how a placeholder for a component the manifest no longer has is caught.
$leftover = @([regex]::Matches($out, '\{\{([A-Za-z_][A-Za-z0-9_.]*)\}\}') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
if ($leftover.Count -gt 0) {
    Write-Output ('FINDING unfilled placeholders: ' + ($leftover -join ', '))
    Write-Output 'NOTICES FAILED'
    exit 1
}
# How many of the manifest's values the document actually uses is
# INFORMATION, not a defect: the notices mention fifteen components but quote
# an unpack directory for only four of them (Tcl, Tk, mpexpr, TclReadLine),
# so most of the .dir values have no place in the text. The count is taken
# from the TEMPLATE, because after the substitution the placeholders are
# gone.
$used = @([regex]::Matches($template, '\{\{([A-Za-z_][A-Za-z0-9_.]*)\}\}') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
$unused = @($names | Where-Object { $used -notcontains $_ })
Write-Output ('placeholders in the template: ' + $used.Count + '   manifest values not quoted: ' + $unused.Count)

# The generated document is the OUTPUT, so it may not exist yet: a tree where
# it was never generated must still be able to generate it. Its absence is
# then a difference to report, not a fatal error.
$hasOutput = Test-Path -LiteralPath $OutputPath
$current = ''
if ($hasOutput) {
    $current = $Utf8NoBom.GetString([System.IO.File]::ReadAllBytes($OutputPath))
    $current = $current -replace "`r`n", "`n"
}

if ($Check) {
    if ($current -ceq $out) {
        Write-Output 'THIRD-PARTY-NOTICES.md matches the template and the manifest'
        Write-Output 'NOTICES OK'
        exit 0
    }
    if (-not $hasOutput) {
        Write-Output 'FINDING THIRD-PARTY-NOTICES.md does not exist: run scripts/make-notices.ps1 to generate it from the template'
        Write-Output 'NOTICES FAILED'
        exit 1
    }
    # Name the difference: a whole-document diff would be unreadable, and the
    # question a reader asks is "which version moved".
    $a = @($current -split "`n")
    $b = @($out -split "`n")
    Write-Output ('FINDING THIRD-PARTY-NOTICES.md differs from the template: ' + $a.Count + ' lines now, ' + $b.Count + ' lines expected')
    $n = [Math]::Min($a.Count, $b.Count)
    $shown = 0
    for ($i = 0; $i -lt $n; $i++) {
        if ($a[$i] -cne $b[$i]) {
            Write-Output ('  line ' + ($i + 1) + ':')
            Write-Output ('    tracked : ' + $a[$i])
            Write-Output ('    expected: ' + $b[$i])
            $shown++
            if ($shown -ge 10) { break }
        }
    }
    if ($a.Count -ne $b.Count) { Write-Output ('  line count differs: ' + $a.Count + ' vs ' + $b.Count) }
    Write-Output 'NOTICES FAILED'
    exit 1
}

if ($hasOutput -and ($current -ceq $out)) {
    Write-Output 'THIRD-PARTY-NOTICES.md is already up to date'
    Write-Output 'NOTICES OK'
    exit 0
}
[System.IO.File]::WriteAllText($OutputPath, $out, $Utf8NoBom)
Write-Output ('wrote THIRD-PARTY-NOTICES.md (' + $out.Length + ' chars, LF, no BOM)')
Write-Output 'NOTICES OK'
exit 0
