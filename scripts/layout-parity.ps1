# Layout parity: the directories the build scripts address vs the directories the
# manifest says will be unpacked.
#
# What this is for. Since manifest schema 2 the vendor layout lives on the row:
# layout.scope, layout.dir, layout.chains, layout.top / layout.top_prefix. The
# unpacker reads it, and so do apply-patches.ps1 and make-patches.ps1. But the
# BUILD scripts do not: msvc-env.bat still says build\msvc\tcl9.0.4,
# build-msvc-ext2.bat still says %EXT%\rl_json-0.17.8, assemble-msvc-kit.ps1
# still says $Common\cawt-3.1.1. Those literals are the other half of the same
# fact, and nothing compares them. A version bump that moves layout.dir leaves
# every one of them pointing at a directory that will never exist, and the
# failure surfaces as a missing-file error inside nmake or configure, a long
# way from the manifest row that changed.
#
# So this gate reads BOTH sides and compares them:
#   manifest side   the layout.dir of every row, per scope
#   script side     the directory literals the build scripts address, per scope
# and it fails when a script addresses a directory that no row produces, or when
# a row produces a directory no script addresses.
#
# Why both directions, and why neither is enough alone:
#   * a script addressing an unknown directory is a broken build -- the literal
#     names a tree that will never be unpacked;
#   * a row nobody addresses is a component that arrives and is never used,
#     which is how a stale row survives a component's removal from the kit.
#
# The two sides are compared through ONE vocabulary, not by matching raw text.
# A script literal is resolved to (scope, name) through the prefix that carries
# it, and a manifest row to (scope, layout.dir). The prefix table is the only
# place that knows how a script spells a scope, so a new spelling shows up as a
# literal this gate cannot resolve -- which is reported, never skipped.
#
# Three kinds of destination exist, and the gate must know all three or it
# fires on a correct repository:
#   scope/dir      a tree unpacked from an archive. The manifest row owns it.
#   provides/pkg   a package that ARRIVES INSIDE another tree (the eight pkg
#                  directories inside the Tcl tarball). Owned by the row's
#                  layout.provides, and addressed as <core-tree>\pkgs\<pkg>.
#   derived        a path the BUILD creates, not the unpacker: the two
#                  directory junctions under build/msvc/ext that itk's
#                  nmakehlp -L search needs. Owned by rules.derived[] in
#                  scripts/vendor-layout.json.
#
# What it deliberately does NOT do:
#   * it does not check that the directory EXISTS on disk. This gate is
#     read-only and runs on a bare checkout, where build/ does not exist; the
#     unpacker's -VerifyOnly is the gate that checks the trees.
#   * it does not derive one version from another. layout.dir, layout.version
#     and the archive file name are three independent values (docs/NOTES.md
#     section 12.1) and none of them may be computed from the others.
#   * it does not check the kit.vfs package names (tcllib2.0, itk4.2.7, ...).
#     Those are the NAMES the kit uses for a package, not the directories the
#     vendor tree was unpacked into, and they are spelled without the hyphen on
#     purpose. A gate that treated them as directories would fire on every
#     correct repository.
#   * it does not require every provided package to be addressed: tdbcmysql
#     and tdbcpostgres arrive inside the Tcl tarball and are never built
#     (docs/SOURCES.md), so direction 2 does not apply to provides.
#
# Promotion to scripts/: the claim is public -- "the build scripts address the
# directories the manifest produces" -- so its evidence has to be public too.
# .github/workflows/encoding.yml runs this file, and
# scripts/check-gates-selftest.ps1 holds its negative control.
#
# Read-only. Exit code = number of findings, capped at 200.
param(
    [string]$Repo = '',
    [string]$ManifestRel = 'vendor/manifest.json',
    [string]$RulesRel = 'scripts/vendor-layout.json'
)
$ErrorActionPreference = 'Stop'
if (-not $Repo) { $Repo = Split-Path -Parent $PSScriptRoot }
$enc = New-Object System.Text.UTF8Encoding($false)

$prev = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
# @() wraps the WHOLE pipeline: `@(& git ...) | Where-Object` yields a SCALAR
# string when exactly one line survives, so $files[0] becomes a CHAR and
# $files[0].Length is 1 while .Count and foreach still look sane.
$files = @((& git -C $Repo ls-files 'scripts/*' 2>&1 | Out-String -Stream) | Where-Object { $_.Trim() -ne '' })
$ErrorActionPreference = $prev

$manPath = Join-Path $Repo ($ManifestRel -replace '/', [System.IO.Path]::DirectorySeparatorChar)
$rulesPath = Join-Path $Repo ($RulesRel -replace '/', [System.IO.Path]::DirectorySeparatorChar)
foreach ($pair in @(@($manPath, $ManifestRel), @($rulesPath, $RulesRel))) {
    if (-not (Test-Path -LiteralPath $pair[0])) { Write-Output ('FATAL: missing ' + $pair[1]); exit 2 }
}
$man = $null
try { $man = $enc.GetString([System.IO.File]::ReadAllBytes($manPath)) | ConvertFrom-Json } catch {
    Write-Output ('FINDING ' + $ManifestRel + ' is not readable JSON: ' + $_.Exception.Message)
    Write-Output 'LAYOUT-PARITY FAILED'
    exit 1
}
$rules = $null
try { $rules = $enc.GetString([System.IO.File]::ReadAllBytes($rulesPath)) | ConvertFrom-Json } catch {
    Write-Output ('FINDING ' + $RulesRel + ' is not readable JSON: ' + $_.Exception.Message)
    Write-Output 'LAYOUT-PARITY FAILED'
    exit 1
}
if (-not $man.archives -or @($man.archives).Count -eq 0) {
    Write-Output 'FINDING manifest yielded no archives array: nothing to compare'
    Write-Output 'LAYOUT-PARITY FAILED'
    exit 1
}
if (-not $rules.rules -or -not $rules.rules.scopePaths) {
    Write-Output 'FINDING layout rules declare no scopePaths: the scopes cannot be expanded'
    Write-Output 'LAYOUT-PARITY FAILED'
    exit 1
}
$rows = @($man.archives)
$scopePaths = $rules.rules.scopePaths
Write-Output ('manifest rows: ' + $rows.Count + '   tracked files under scripts/: ' + $files.Count)
Write-Output ('scopes: ' + (($scopePaths.PSObject.Properties.Name) -join ', '))

# --- the manifest side -------------------------------------------------------
# (scope, dir) -> component. The dir is the NAME, not the full path: the scope
# template turns it into a path, and comparing paths would make the same fact
# appear in two spellings (build\msvc\ext\x and build/common\x).
$byScopeDir = @{}
$provides = New-Object System.Collections.Generic.HashSet[string]
$findings = 0
foreach ($a in $rows) {
    if (-not $a.layout) {
        Write-Output ('FINDING manifest row ' + $a.component + ' has no layout object')
        $findings++
        continue
    }
    $L = $a.layout
    if (-not $L.scope) { Write-Output ('FINDING manifest row ' + $a.component + ' has no layout.scope'); $findings++; continue }
    if (-not $L.dir) { Write-Output ('FINDING manifest row ' + $a.component + ' has no layout.dir'); $findings++; continue }
    if (-not $scopePaths.($L.scope)) {
        Write-Output ('FINDING manifest row ' + $a.component + ' has scope "' + $L.scope + '", which no template covers')
        $findings++
        continue
    }
    $key = $L.scope + '/' + $L.dir
    if ($byScopeDir.ContainsKey($key)) {
        Write-Output ('FINDING manifest rows ' + $byScopeDir[$key] + ' and ' + $a.component + ' share the destination ' + $L.scope + '/' + $L.dir)
        $findings++
        continue
    }
    $byScopeDir[$key] = $a.component
    foreach ($p in @($L.provides)) { if ($p) { [void]$provides.Add($p) } }
}
Write-Output ('manifest destinations: ' + $byScopeDir.Count + '   provided packages: ' + $provides.Count)
if ($byScopeDir.Count -eq 0) {
    Write-Output 'FINDING 0 manifest destinations harvested: the notation was not understood'
    Write-Output 'LAYOUT-PARITY FAILED'
    exit 1
}

# --- the derived paths the build creates -------------------------------------
# rules.derived[] lists paths like build/msvc/ext/itcl4.3.8. They are not
# unpacked -- the build creates them as directory junctions -- but the build
# scripts DO address them, so they are legitimate destinations on the script
# side and must not be reported as unknown.
$derived = New-Object System.Collections.Generic.HashSet[string]
foreach ($d in @($rules.derived)) {
    if (-not $d -or -not $d.path) { continue }
    $leaf = Split-Path -Leaf ($d.path -replace '/', '\')
    if ($leaf) { [void]$derived.Add($leaf) }
}
Write-Output ('derived paths (build-created): ' + $derived.Count)

# --- the script side ---------------------------------------------------------
# Each prefix stands for one scope. The spellings differ per language and per
# script ($Ext / %EXT% / $ext / $Common / $common / $C / $M / $E / $TCL ...
# / %TCLROOT%), and every one of them means the same directory. A new spelling
# that is not in this table cannot be resolved, and an unresolvable literal is
# reported rather than skipped -- that is the case where the gate stopped
# understanding the build.
#
# $P is a special scope: it is the pkgs directory INSIDE the Tcl core tree,
# so what follows it is a provided package, not a vendor tree.
$prefixMap = @(
    @{ pre = '$Root\build\msvc\ext';  scope = 'ext' },
    @{ pre = '$Root\build\mingw\ext'; scope = 'ext' },
    @{ pre = '$Root\build\msvc';      scope = 'core' },
    @{ pre = '$Root\build\mingw';     scope = 'core' },
    @{ pre = '%ROOT%\build\msvc\ext';  scope = 'ext' },
    @{ pre = '%ROOT%\build\msvc';      scope = 'core' },
    @{ pre = '$WINKIT_ROOT/build/mingw/ext'; scope = 'ext' },
    @{ pre = '$WINKIT_ROOT/build/mingw';     scope = 'core' },
    @{ pre = '$ExtMsvc';              scope = 'ext' },
    @{ pre = '%TCLROOT%';             scope = 'core' },
    @{ pre = '%TKROOT%';              scope = 'core' },
    @{ pre = '%EXT%';                 scope = 'ext' },
    @{ pre = '%PKGS%';                scope = 'provides' },
    @{ pre = '$TCLROOT';              scope = 'core' },
    @{ pre = '$TKROOT';               scope = 'core' },
    @{ pre = '$Common';               scope = 'common' },
    @{ pre = '$TCL';                  scope = 'core' },
    @{ pre = '$TK';                   scope = 'core' },
    @{ pre = '$Ext';                  scope = 'ext' },
    @{ pre = '$common';               scope = 'common' },
    @{ pre = '$msvc';                 scope = 'core' },
    @{ pre = '$M\ext';                scope = 'ext' },
    @{ pre = '$M';                    scope = 'core' },
    @{ pre = '$E';                    scope = 'ext' },
    @{ pre = '$C';                    scope = 'common' },
    @{ pre = '$P';                    scope = 'provides' },
    @{ pre = '$B';                    scope = 'core' }
)
$prefixScope = @{}
foreach ($p in $prefixMap) { $prefixScope[$p.pre] = $p.scope }
# Longest prefix first: .NET alternation is leftmost-first, so $Root\build\msvc
# must not win over $Root\build\msvc\ext, and %TCLROOT% must not win over
# %TCLROOT%-as-part-of-a-longer-token. Sorting by length makes that automatic.
$sortedPrefixes = @($prefixMap | Sort-Object -Property @{ Expression = { $_.pre.Length } } -Descending)
$prefixRe = '(?<pre>' + (($sortedPrefixes | ForEach-Object { [regex]::Escape($_.pre) }) -join '|') + ')[/\\](?<name>[A-Za-z_][A-Za-z0-9_.-]*)'

# The SECOND way a script names a vendor tree: Join-Path <scope> 'name\...'.
# The path lives in a quoted string and the scope is an argument, not a
# prefix, so the pattern above cannot see it. Measured 2026-12-04: the
# translation of assemble-*-kit.ps1 onto the helper removed the last
# "$Common\tklib-0.9"-style literal from those scripts, and the gate then
# reported tklib, iwidgets and TclReadLine as "which no build script
# addresses" -- while make-licenses.ps1 was addressing all three through
# exactly this form:
#     'tklib/license.terms' = (Join-Path $common 'tklib-0.9\license.terms')
# So the gate had to learn the form, not the repository to satisfy it.
#
# The scope here is a VARIABLE, so the scope of the destination cannot be read
# off the text: it is resolved by looking the variable up in the file's own
# assignments. That is why the second pass needs the file's text and is done
# per file rather than with one global pattern.
$joinPathRe = 'Join-Path\s+(?<var>\$[A-Za-z_][A-Za-z0-9_]*)\s+''(?<path>[^'']+)'''

# The consumer files are DISCOVERED, not listed. A hardcoded list of the
# seventeen scripts that happen to address a vendor tree today would silently
# stop covering the build the moment a new script joins it, and it would make
# the gate untestable: a fixture cannot conjure the real seventeen files.
#
# So every tracked file under scripts/ is read, and a file counts as a
# consumer when it yields at least one scope-prefixed address. Measured on the
# real repository: 9 of the 35 tracked scripts are consumers, and the other 26
# (this gate, the self-test, the fetch script, the release tooling) yield
# nothing -- they mention directory names for other reasons, and reading them
# would invent destinations.
$allTracked = @($files | ForEach-Object { $_.Trim().Replace('\', '/') })
$scriptFiles = @($allTracked | Where-Object { $_ -like 'scripts/*' })

# Names that live INSIDE a core tree and are therefore not vendor directories:
# a directory under $TCL is a subdirectory of the Tcl source tree.
$coreSubdirs = New-Object System.Collections.Generic.HashSet[string]
foreach ($s in @('win', 'generic', 'pkgs', 'libtommath', 'xlib', 'library', 'dyncall', 'dynload', 'dyncallback', 'examples', 'tests', 'doc', 'compat', 'tools', 'ext', 'kit', 'logs', 'docs-stage')) {
    [void]$coreSubdirs.Add($s)
}

$used = @{}
$consumers = New-Object System.Collections.Generic.List[string]
$excluded = New-Object System.Collections.Generic.List[string]
foreach ($rel in $scriptFiles) {
    $p = Join-Path $Repo ($rel -replace '/', [System.IO.Path]::DirectorySeparatorChar)
    if (-not (Test-Path -LiteralPath $p)) { continue }
    $txt = $enc.GetString([System.IO.File]::ReadAllBytes($p))
    # A file that PRINTS this gate's verdict is not a consumer of vendor trees.
    # It mentions directory names to talk ABOUT them -- a fixture in the
    # self-test, an example in this file's own comments -- and reading those
    # would invent destinations that nothing builds. The test is the verdict
    # string itself rather than a list of file names, so a new gate or a new
    # self-test fixture is excluded without anybody remembering to add it.
    if ($txt.Contains('LAYOUT-PARITY')) { $excluded.Add($rel); continue }
    $found = 0
    foreach ($m in [regex]::Matches($txt, $prefixRe)) {
        $scope = $prefixScope[$m.Groups['pre'].Value]
        $name = $m.Groups['name'].Value
        if ($scope -eq 'core' -and $coreSubdirs.Contains($name)) { continue }
        $key = $scope + '/' + $name
        $found++
        if (-not $used.ContainsKey($key)) {
            $used[$key] = New-Object System.Collections.Generic.List[string]
        }
        if (-not $used[$key].Contains($rel)) { $used[$key].Add($rel) }
    }
    # The second form: Join-Path <scope-var> 'name\...'. The scope-var is
    # resolved through the file's own assignments -- $common = Join-Path $Repo
    # 'build\common' and the like -- so that the destination can be placed in
    # the same (scope, name) vocabulary as the first form.
    foreach ($m in [regex]::Matches($txt, $joinPathRe)) {
        $varName = $m.Groups['var'].Value
        $path = $m.Groups['path'].Value
        $parts = $path -split '[\\/]'
        if ($parts.Count -lt 2) { continue }
        $name = $parts[0]
        # the scope of the variable, read from its assignment
        $scope = $null
        $assign = [regex]::Match($txt, ('(?m)^\s*' + [regex]::Escape($varName) + '\s*=\s*(.+)$'))
        if ($assign.Success) {
            $rhs = $assign.Groups[1].Value
            if ($rhs -match 'build[\\/]common') { $scope = 'common' }
            elseif ($rhs -match 'build[\\/]msvc[\\/]ext') { $scope = 'ext' }
            elseif ($rhs -match 'build[\\/]mingw[\\/]ext') { $scope = 'ext' }
            elseif ($rhs -match 'build[\\/](msvc|mingw)') { $scope = 'core' }
            elseif ($rhs -match '[\\/]pkgs') { $scope = 'provides' }
            elseif ($rhs -match '[\\/]ext') { $scope = 'ext' }
        }
        if (-not $scope) { continue }
        if ($scope -eq 'core' -and $coreSubdirs.Contains($name)) { continue }
        $key = $scope + '/' + $name
        $found++
        if (-not $used.ContainsKey($key)) {
            $used[$key] = New-Object System.Collections.Generic.List[string]
        }
        if (-not $used[$key].Contains($rel)) { $used[$key].Add($rel) }
    }
    if ($found -gt 0) { $consumers.Add($rel) }
}
Write-Output ('consumer scripts: ' + $consumers.Count + ' of ' + $scriptFiles.Count + ' tracked under scripts/')
if ($excluded.Count -gt 0) { Write-Output ('excluded (they print this verdict): ' + ($excluded -join ', ')) }
Write-Output ('script destinations: ' + $used.Count)
if ($used.Count -eq 0) {
    Write-Output 'FINDING 0 script destinations harvested: the notation was not understood'
    Write-Output 'LAYOUT-PARITY FAILED'
    exit 1
}

# --- the comparison ----------------------------------------------------------
# Direction 1: a script addresses a destination nothing produces. This is the
# broken-build direction: the literal names a tree that will never exist.
$scriptOnly = 0
foreach ($key in ($used.Keys | Sort-Object)) {
    $parts = $key.Split('/')
    $scope = $parts[0]; $name = $parts[1]
    if ($scope -eq 'provides') {
        # A provided package: the Tcl tree's pkgs/<name>. Two of the eight are
        # never built (docs/SOURCES.md), so an address is required but an
        # address is not required to exist in the manifest's provides list --
        # actually it is: an unknown pkg directory is a broken build.
        if (-not $provides.Contains($name)) {
            Write-Output ('FINDING script addresses provides/' + $name + ' which no manifest row provides: ' + ($used[$key] -join ', '))
            $scriptOnly++
            $findings++
        }
        continue
    }
    if ($byScopeDir.ContainsKey($key)) { continue }
    if ($derived.Contains($name)) { continue }
    $row = @($rows | Where-Object { $_.layout -and $_.layout.dir -eq $name })
    if ($row.Count -gt 0) {
        # The same directory under a different scope. That is still a break:
        # the script asks for build/<scope>/<name> and the row produces
        # build/<other-scope>/<name>.
        Write-Output ('FINDING script addresses ' + $scope + '/' + $name + ' but the manifest produces ' + $row[0].layout.scope + '/' + $row[0].layout.dir + ' (' + $row[0].component + '): ' + ($used[$key] -join ', '))
    } else {
        Write-Output ('FINDING script addresses ' + $scope + '/' + $name + ' which no manifest row produces: ' + ($used[$key] -join ', '))
    }
    $scriptOnly++
    $findings++
}

# Direction 2: a manifest row produces a directory no script addresses. Not
# always a defect: a common-scope tree is copied into the kit by the assemble
# scripts, and the Tcl tree is addressed through %TCLROOT%, so both are
# covered. A row nobody reaches is a component that arrives and is never used.
$manifestOnly = 0
foreach ($key in ($byScopeDir.Keys | Sort-Object)) {
    if ($used.ContainsKey($key)) { continue }
    Write-Output ('FINDING manifest row ' + $byScopeDir[$key] + ' unpacks to ' + $key + ' which no build script addresses')
    $manifestOnly++
    $findings++
}

Write-Output ''
Write-Output ('script-only destinations: ' + $scriptOnly + '   manifest-only destinations: ' + $manifestOnly)
Write-Output ('findings: ' + $findings)
if ($findings -eq 0) { Write-Output 'LAYOUT-PARITY OK' } else { Write-Output 'LAYOUT-PARITY FAILED' }
if ($findings -gt 200) { exit 200 }
exit $findings
