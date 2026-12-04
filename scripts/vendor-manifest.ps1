# vendor-manifest.ps1 -- the shared reader for vendor/manifest.json.
#
# What this is for. Since manifest schema 2 the vendor manifest carries the
# vendor versions AND the unpack layout, and four scripts read it: fetch-vendor
# (the rows to download), unpack-vendor (the rows to unpack),
# apply-patches/make-patches (the tree of a component) and source-parity (the
# rows the document must publish). Each of them grew its own parse and its own
# error handling, and they disagree in the details: fetch-vendor wants the
# short field names it has always used, unpack-vendor wants the layout, the
# patch scripts want the tree directory.
#
# This file is the ONE reader for the questions the build asks:
#
#   Get-VendorManifest   read the manifest once, with the error handling every
#                        reader needs (missing file, unreadable JSON, no rows)
#   Get-VendorRow        the row of one component, or nothing
#   Get-VendorDirName    the DIRECTORY NAME a tree is unpacked into
#   Get-VendorDir        the full PATH a tree is unpacked into
#   Get-VendorChainDirs  the chains a tree is unpacked into
#   Get-ProviderDir      where a package that arrives INSIDE another tree is
#   Get-VendorVersion    the version the tree declares about itself
#
# On the three version-like values: layout.version is what the unpacked tree
# declares about itself (AC_INIT / configure.ac / pkgIndex.tcl), file is the
# archive name and layout.dir is the unpack directory. They are three
# INDEPENDENT values and none may be derived from another (docs/NOTES.md
# section 12.1). tktreectrl is the proof: the tree declares 2.5.2 while its
# archive and directory say 2.5.1. So Get-VendorVersion returns
# layout.version and nothing else, and a caller that wants a path name asks
# for the directory.
#
# On the kit.vfs package names: the directory inside kit.vfs
# (lib/tcllib2.0, lib/treectrl2.5.2, lib/cawt, lib/twapi) is the name the
# PACKAGE declares, and it is NOT derivable from the manifest. treectrl's
# package is named "treectrl" while the vendor row is "tktreectrl", so the
# rule "component + version" gives treectrl2.5.2 only by accident of the
# spelling; CAWT lands in lib/cawt and TWAPI in lib/twapi, with no version at
# all. So this helper does NOT provide a kit-name function: it would be a
# FOURTH derivation, and docs/NOTES.md section 12.1 exists because the
# repository already has three values that must not be merged. The kit names
# stay literals in the assemble scripts, and the layout-parity gate is what
# watches the tree directories.
#
# Dot-sourced, not executed: the callers use
#   . "$Root\scripts\vendor-manifest.ps1"
# and then call the functions. A dot-sourced file must not have side effects
# beyond defining functions, so every parameter is optional and the reading is
# lazy.
#
# PowerShell 5.1 compatible: it is dot-sourced by scripts that run under both
# pwsh 7 and Windows PowerShell 5.1.

# The parsed manifest and the layout rules are cached per root, because a
# caller that resolves fifteen components would otherwise read and parse the
# same two files fifteen times. The cache lives in this script's scope, which
# is the caller's scope when the file is dot-sourced -- so it dies with the
# calling script and cannot go stale across a long-lived session.
$script:VendorManifestCache = @{}
$script:VendorRulesCache = @{}

function Get-VendorManifest {
    <#
    .SYNOPSIS
    Reads vendor/manifest.json and returns the parsed document.
    .DESCRIPTION
    Throws a NAMED error for each way the manifest can be unusable, because a
    caller that silently gets $null then fails somewhere else with a message
    about a directory that does not exist -- which is the failure mode this
    repository has already paid for once.
    #>
    param(
        [string]$Root = '',
        [string]$ManifestRel = 'vendor/manifest.json'
    )
    if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
    $key = $Root + '|' + $ManifestRel
    if ($script:VendorManifestCache.ContainsKey($key)) { return $script:VendorManifestCache[$key] }

    $path = Join-Path $Root ($ManifestRel -replace '/', [System.IO.Path]::DirectorySeparatorChar)
    if (-not (Test-Path -LiteralPath $path)) { throw ('vendor manifest missing: ' + $path) }
    # Explicit UTF-8: the manifest carries no BOM, and PS 5.1 falls back to
    # the machine ANSI code page for a BOM-less file.
    $text = $null
    try { $text = Get-Content -LiteralPath $path -Raw -Encoding UTF8 } catch {
        throw ('vendor manifest is not readable: ' + $path + ' -- ' + $_.Exception.Message)
    }
    $m = $null
    try { $m = $text | ConvertFrom-Json } catch {
        throw ('vendor manifest is not readable JSON: ' + $path + ' -- ' + $_.Exception.Message)
    }
    if (-not $m -or -not $m.archives -or @($m.archives).Count -eq 0) {
        throw ('vendor manifest yielded no archives array: ' + $path)
    }
    $script:VendorManifestCache[$key] = $m
    return $m
}

function Get-VendorRules {
    <#
    .SYNOPSIS
    Reads scripts/vendor-layout.json and returns the parsed document.
    .DESCRIPTION
    The rules file owns what is not a per-archive fact: the scope path
    templates, the chain list, the marker name and the derived[] list of
    paths the build itself creates.
    #>
    param([string]$Root = '')
    if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
    if ($script:VendorRulesCache.ContainsKey($Root)) { return $script:VendorRulesCache[$Root] }
    $path = Join-Path $Root 'scripts\vendor-layout.json'
    if (-not (Test-Path -LiteralPath $path)) { throw ('vendor layout rules missing: ' + $path) }
    $r = $null
    try { $r = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json } catch {
        throw ('vendor layout rules are not readable JSON: ' + $path + ' -- ' + $_.Exception.Message)
    }
    if (-not $r.rules -or -not $r.rules.scopePaths) {
        throw ('vendor layout rules declare no scopePaths: ' + $path)
    }
    $script:VendorRulesCache[$Root] = $r
    return $r
}

function Get-VendorRow {
    <#
    .SYNOPSIS
    Returns the manifest row of one component, or $null.
    .DESCRIPTION
    The component name is the manifest's own `component` field and is
    case-SENSITIVE: it is `Tcl`, `Tk`, `TWAPI`, `CAWT`, `TclReadLine`,
    `Img`. A caller that does not know the spelling asks for the directory
    instead, through Get-VendorDir.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Component,
        $Manifest = $null,
        [string]$Root = ''
    )
    if (-not $Manifest) { $Manifest = Get-VendorManifest -Root $Root }
    $hit = @($Manifest.archives | Where-Object { $_.component -ceq $Component })
    if ($hit.Count -eq 0) { return $null }
    if ($hit.Count -gt 1) { throw ('vendor manifest names the component twice: ' + $Component) }
    return $hit[0]
}

# --- the layout ------------------------------------------------------------

function Get-VendorScopePath {
    <#
    .SYNOPSIS
    Returns the path template of a scope, expanded for one chain.
    .DESCRIPTION
    The template is what turns a scope into a directory: "build/{chain}",
    "build/{chain}/ext" or "build/common". The chain is only used where the
    template has one, so passing 'msvc' for a common scope is harmless and
    correct -- that is what makes the common scope ONE tree shared by both
    chains.

    -RulesRoot defaults to -Root, but the two are not always the same place.
    apply-patches.ps1 and make-patches.ps1 read the manifest from the tree
    root (-Root, which may be a throwaway copy) while the rules live next to
    the script that uses them, in the repository. Getting this wrong would
    resolve the scope template from the wrong copy of vendor-layout.json.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Scope,
        [string]$Chain = 'msvc',
        [string]$Root = '',
        [string]$RulesRoot = ''
    )
    if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
    if (-not $RulesRoot) { $RulesRoot = $Root }
    $rules = Get-VendorRules -Root $RulesRoot
    $tpl = $rules.rules.scopePaths.($Scope)
    if (-not $tpl) { throw ('no path template for scope "' + $Scope + '" in scripts/vendor-layout.json') }
    return $tpl.Replace('{chain}', $Chain)
}

function Get-VendorDirName {
    <#
    .SYNOPSIS
    Returns the DIRECTORY NAME a component's tree is unpacked into.
    .DESCRIPTION
    That is layout.dir -- the name under build/, not a full path and not the
    archive name. It is the third of the three independent version-like
    values (docs/NOTES.md section 12.1), so it is returned as it stands and
    never recomputed from the version.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Component,
        $Manifest = $null,
        [string]$Root = ''
    )
    $row = Get-VendorRow -Component $Component -Manifest $Manifest -Root $Root
    if (-not $row) { return $null }
    if (-not $row.layout) { throw ('vendor manifest row ' + $Component + ' has no layout object') }
    if (-not $row.layout.dir) { throw ('vendor manifest row ' + $Component + ' has no layout.dir') }
    return $row.layout.dir
}

function Get-VendorDir {
    <#
    .SYNOPSIS
    Returns the full path a component's tree is unpacked into.
    .DESCRIPTION
    The path is scopePaths[scope] with {chain} replaced, plus layout.dir:
      build/<chain>/<dir>            for the core scope
      build/<chain>/ext/<dir>        for the ext scope
      build/common/<dir>             for the common scope (one tree, both chains)

    -Root is the tree root and -RulesRoot is where the rules live; they differ
    in the patch scripts, which patch a throwaway copy of the trees with the
    committed patch set (see Get-VendorScopePath).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Component,
        [string]$Chain = 'msvc',
        $Manifest = $null,
        [string]$Root = '',
        [string]$RulesRoot = ''
    )
    if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
    $row = Get-VendorRow -Component $Component -Manifest $Manifest -Root $Root
    if (-not $row) { return $null }
    if (-not $row.layout) { throw ('vendor manifest row ' + $Component + ' has no layout object') }
    if (-not $row.layout.scope) { throw ('vendor manifest row ' + $Component + ' has no layout.scope') }
    $dir = Get-VendorDirName -Component $Component -Manifest $Manifest -Root $Root
    $base = Get-VendorScopePath -Scope $row.layout.scope -Chain $Chain -Root $Root -RulesRoot $RulesRoot
    return (Join-Path $Root (($base + '\' + $dir) -replace '/', '\'))
}

function Get-VendorChainDirs {
    <#
    .SYNOPSIS
    Returns the chains a component's tree is unpacked into.
    .DESCRIPTION
    layout.chains is absent for the common scope, because that scope is ONE
    tree shared by both chains -- so the answer for a common component is
    the chain list of the rules, and the answer for a core/ext component is
    the row's own list.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Component,
        $Manifest = $null,
        [string]$Root = ''
    )
    if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
    $row = Get-VendorRow -Component $Component -Manifest $Manifest -Root $Root
    if (-not $row) { return $null }
    if (-not $row.layout) { throw ('vendor manifest row ' + $Component + ' has no layout object') }
    if ($row.layout.chains) { return @($row.layout.chains) }
    return @((Get-VendorRules -Root $Root).rules.chains)
}

function Get-ProviderDir {
    <#
    .SYNOPSIS
    Returns the full path a PROVIDED package is unpacked into.
    .DESCRIPTION
    A provided package arrives INSIDE another tree: the eight directories
    under pkgs/ inside the Tcl tarball (itcl4.3.8, thread3.0.6,
    tdbcmysql1.1.13, ...). The manifest says which ones in the providing
    row's layout.provides, and the tree they live in is the providing row's
    own tree -- so the answer is <provider tree>\pkgs\<package>.
    Two of the eight are never built (tdbcmysql, tdbcpostgres), which is
    why provides says what ARRIVES and not what the build uses.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Provider,
        [Parameter(Mandatory = $true)][string]$Package,
        [string]$Chain = 'msvc',
        $Manifest = $null,
        [string]$Root = ''
    )
    if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
    $row = Get-VendorRow -Component $Provider -Manifest $Manifest -Root $Root
    if (-not $row) { throw ('vendor manifest has no component "' + $Provider + '"') }
    if (-not $row.layout) { throw ('vendor manifest row ' + $Provider + ' has no layout object') }
    $provides = @($row.layout.provides)
    if ($provides -notcontains $Package) {
        throw ('vendor manifest row ' + $Provider + ' does not provide ' + $Package)
    }
    $tree = Get-VendorDir -Component $Provider -Chain $Chain -Manifest $Manifest -Root $Root
    return (Join-Path $tree ('pkgs\' + $Package))
}

# --- the versions ----------------------------------------------------------

function Get-VendorVersion {
    <#
    .SYNOPSIS
    Returns the version the unpacked tree DECLARES about itself.
    .DESCRIPTION
    That is layout.version, read from AC_INIT / configure.ac / pkgIndex.tcl.
    It is not the archive file name and not the unpack directory, and it may
    not be derived from either of them: tktreectrl's tree says 2.5.2 while
    its archive and its directory say 2.5.1.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Component,
        $Manifest = $null,
        [string]$Root = ''
    )
    $row = Get-VendorRow -Component $Component -Manifest $Manifest -Root $Root
    if (-not $row) { return $null }
    if (-not $row.layout) { throw ('vendor manifest row ' + $Component + ' has no layout object') }
    return $row.layout.version
}
