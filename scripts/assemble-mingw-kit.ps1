# assemble-mingw-kit.ps1 -- stage VFS, zip it with zipfs, attach to MinGW kit exes.
# Usage: pwsh -File scripts\assemble-mingw-kit.ps1
param(
    [string]$Root = ''
)
$ErrorActionPreference = 'Stop'

# $PSScriptRoot is not populated during parameter binding on Windows
# PowerShell 5.1, so the default is resolved in the body, not in param().
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
. "$Root\scripts\msvc-common.ps1"

# The vendor trees are resolved through the shared manifest reader
# (scripts/vendor-manifest.ps1) instead of being spelled out here. Before
# that, this file carried 19 distinct vendor-tree literals -- 27 of them in
# all -- and a version bump that moved a layout.dir left every one of them
# pointing at a directory that would never exist: the kit would silently lose
# that package's Tcl side, and the failure would look like a missing package
# rather than a renamed directory.
. "$Root\scripts\vendor-manifest.ps1"

# The trees, one variable per component. This chain uses the mingw trees for
# the core and the ext scope, and the shared common-scope trees for the rest
# (the common scope is ONE tree, built once, used by both chains).
$vmTcl         = Get-VendorDir -Component 'Tcl'        -Chain 'mingw' -Root $Root
$vmTk          = Get-VendorDir -Component 'Tk'         -Chain 'mingw' -Root $Root
$vmTwapi       = Get-VendorDir -Component 'TWAPI'      -Chain 'mingw' -Root $Root
$vmCawt        = Get-VendorDir -Component 'CAWT'       -Chain 'mingw' -Root $Root
$vmTclReadLine = Get-VendorDir -Component 'TclReadLine' -Chain 'mingw' -Root $Root
$vmTcllib      = Get-VendorDir -Component 'tcllib'     -Chain 'mingw' -Root $Root
$vmTklib       = Get-VendorDir -Component 'tklib'      -Chain 'mingw' -Root $Root
$vmItk         = Get-VendorDir -Component 'itk'        -Chain 'mingw' -Root $Root
$vmIwidgets    = Get-VendorDir -Component 'iwidgets'   -Chain 'mingw' -Root $Root
$vmTkdnd       = Get-VendorDir -Component 'tkdnd'      -Chain 'mingw' -Root $Root
$vmTreetrl     = Get-VendorDir -Component 'tktreectrl' -Chain 'mingw' -Root $Root

# The PROVIDED packages: they arrive inside the Tcl tarball, under pkgs/, and
# are not manifest rows of their own -- the Tcl row's layout.provides lists
# them.
$vmItcl        = Get-ProviderDir -Provider 'Tcl' -Package 'itcl4.3.8'          -Chain 'mingw' -Root $Root
$vmThread      = Get-ProviderDir -Provider 'Tcl' -Package 'thread3.0.6'        -Chain 'mingw' -Root $Root
$vmTdbc        = Get-ProviderDir -Provider 'Tcl' -Package 'tdbc1.1.13'         -Chain 'mingw' -Root $Root
$vmTdbcSqlite3 = Get-ProviderDir -Provider 'Tcl' -Package 'tdbcsqlite3-1.1.13' -Chain 'mingw' -Root $Root
$vmTdbcOdbc    = Get-ProviderDir -Provider 'Tcl' -Package 'tdbcodbc1.1.13'     -Chain 'mingw' -Root $Root

$B      = "$Root\build\mingw"
$TclWin = "$vmTcl\win"
$TkWin  = "$vmTk\win"
$Kit    = "$B\kit"
$Stage  = "$Kit\stage"
$Dist   = "$Root\dist"
# Short, chain-agnostic exe names (tclwin.exe / tkwin.exe) are what the release
# archive ships, so the two toolchains can no longer sit side by side in dist/:
# each gets its own subdirectory. The docs archive stays at the dist/ root.
$Out    = "$Dist\mingw"
New-Item -ItemType Directory -Force $Out | Out-Null

# Runtime-only staging rules: strip test suites, manuals, benchmarks and sample
# data out of the tcllib/tklib trees (they are published in the docs artifact).
. "$Root\scripts\kit-prune.ps1"
$PruneStats = @()

function New-VfsTree {
    param([switch]$WithTk)
    if (Test-Path $Stage) { Remove-Item -Recurse -Force $Stage }
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib" | Out-Null

    # Core script libraries (staged by the MinGW make build)
    Copy-Item -Recurse "$TclWin\libtcl.vfs\tcl_library" "$Stage\kit.vfs\tcl_library"
    if ($WithTk) {
        Copy-Item -Recurse "$TkWin\libtk.vfs\tk_library" "$Stage\kit.vfs\tk_library"
    }

    # Kit Tcl bootstrap + physical package index for static/mixed packages
    Copy-Item "$Root\src\kit\vfs\lib\kit_init.tcl" "$Stage\kit.vfs\lib\"
    Copy-Item "$Root\src\kit\vfs\lib\pkgIndex.tcl" "$Stage\kit.vfs\lib\"

    # NOTE: lib/winkit (the safe-interpreter bootstrap) is deliberately NOT
    # staged here, in either pass. This chain builds no safe kit at all --
    # scripts\build-mingw-kit.sh links only kit_main.o and kit_wish_main.o, so
    # there is no tclsafe.exe and no tksafe.exe to read those files, and nothing
    # else in the image ever opens them (TclZipfs_AppHook promotes /main.tcl
    # only, and lib/winkit carries no pkgIndex.tcl). Staging ~39 KB with zero
    # consumers would be dead weight in both mingw exes. The MSVC chain stages
    # it in both passes because it does build both safe flavors; see
    # assemble-msvc-kit.ps1. Whether mingw ever gets a safe kit is the open
    # decision recorded in CONTRIBUTING.md as a deliberate exception to the
    # "two chains" rule -- revisit this note if that changes.

    # Tcl sides of mixed packages
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\tdbc" | Out-Null
    Copy-Item "$vmTdbc\library\tdbc.tcl"               "$Stage\kit.vfs\lib\tdbc\"
    Copy-Item "$vmTdbcSqlite3\library\tdbcsqlite3.tcl" "$Stage\kit.vfs\lib\tdbc\"
    Copy-Item "$vmTdbcOdbc\library\tdbcodbc.tcl"        "$Stage\kit.vfs\lib\tdbc\"

    # itcl 4 finds its itcl.tcl at [file dirname $tcl_library]/itcl<ver>/
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\itcl4.3.8" | Out-Null
    Copy-Item "$vmItcl\library\itcl.tcl" "$Stage\kit.vfs\itcl4.3.8\"

    # Thread's ttrace
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\thread_library" | Out-Null
    Copy-Item "$vmThread\lib\ttrace.tcl" "$Stage\kit.vfs\thread_library\"

    # TWAPI: library scripts + static-aware pkgIndex
    # (TEA make may not generate it; fall back to the nmake-generated one --
    #  identical content after @PACKAGE_VERSION@ substitution)
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\twapi" | Out-Null
    Copy-Item "$vmTwapi\library\*.tcl" "$Stage\kit.vfs\lib\twapi\"
    $twapiIdx = "$vmTwapi\bld\pkgIndex.tcl"
    if (-not (Test-Path $twapiIdx)) {
        # The fallback is the MSVC chain's twapi build, so the path is
        # resolved through the same helper with the other chain -- the twapi
        # tree of the msvc scope, not a literal.
        $twapiMsvc = Get-VendorDir -Component 'TWAPI' -Chain 'msvc' -Root $Root
        $twapiBd = Get-MsvcBuilddir -Path "$twapiMsvc\win" -Hint 'run scripts\build-msvc-ext.bat first'
        $twapiIdx = "$twapiMsvc\win\$twapiBd\pkgIndex.tcl"
    }
    Copy-Item $twapiIdx "$Stage\kit.vfs\lib\twapi\"

    # CAWT 3.1.1 (pure Tcl)
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\cawt" | Out-Null
    Copy-Item "$vmCawt\pkgIndex.tcl" "$Stage\kit.vfs\lib\cawt\"
    Copy-Item "$vmCawt\cawtapp.tcl"  "$Stage\kit.vfs\lib\cawt\"
    Get-ChildItem "$vmCawt" -Directory -Filter 'Cawt*' | ForEach-Object {
        Copy-Item -Recurse $_.FullName "$Stage\kit.vfs\lib\cawt\"
    }

    # TclReadLine (pure-Tcl REPL)
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\TclReadLine" | Out-Null
    Copy-Item "$vmTclReadLine\tclreadline.tcl" "$Stage\kit.vfs\lib\TclReadLine\"
    Copy-Item "$vmTclReadLine\pkgIndex.tcl"    "$Stage\kit.vfs\lib\TclReadLine\"
    Copy-Item "$Root\src\kit\vfs\lib\TclReadLine\tclreadline-win.tcl" "$Stage\kit.vfs\lib\TclReadLine\"

    # tcllib 2.0
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\tcllib2.0" | Out-Null
    Copy-Item -Recurse "$vmTcllib\modules\*" "$Stage\kit.vfs\lib\tcllib2.0\"
    $script:PruneStats += Remove-KitBloat "$Stage\kit.vfs\lib\tcllib2.0"

    if ($WithTk) {
        # tklib 0.9 (GUI only)
        New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\tklib0.9" | Out-Null
        Copy-Item -Recurse "$vmTklib\modules\*" "$Stage\kit.vfs\lib\tklib0.9\"
        $script:PruneStats += Remove-KitBloat "$Stage\kit.vfs\lib\tklib0.9"

        # Itk 4.2.7: Itk_Init finds itk.tcl at [file dirname $tcl_library]/itk4.2.7/
        New-Item -ItemType Directory -Force "$Stage\kit.vfs\itk4.2.7" | Out-Null
        Copy-Item "$vmItk\library\*" "$Stage\kit.vfs\itk4.2.7\"

        # Iwidgets 4.1.1 (pure Tcl): iwidgets.tcl generated from the template,
        # widget classes autoload from generic/tclIndex
        New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\iwidgets4.1.1\generic" | Out-Null
        $iw = [System.IO.File]::ReadAllText("$vmIwidgets\iwidgets.tcl.in")
        $iw = $iw.Replace('@itcl_VERSION@', '4.3.8').Replace('@PACKAGE_VERSION@', '4.1.1')
        # Tcl 9 rejects `package require Tcl/Tk 8.0` (version conflict);
        # 8.6- means ">= 8.6, including 9.x" and works on both.
        $iw = $iw.Replace('package require Tcl 8.0', 'package require Tcl 8.6-')
        $iw = $iw.Replace('package require Tk 8.0', 'package require Tk 8.6-')
        # Tcl 9 resolves qualified variable names strictly relative to the
        # current namespace (no implicit global fallback): inside
        # `namespace eval ::iwidgets`, $iwidgets::library would look for
        # ::iwidgets::iwidgets::library. Use the `variable`-linked simple name.
        $iw = $iw.Replace('lappend auto_path $iwidgets::library', 'lappend auto_path $library')
        $iw = $iw.Replace('[file join $iwidgets::library $subdir]', '[file join $library $subdir]')
        # Same Tcl 9 strictness: inside the namespace eval, `lappend auto_path`
        # would modify ::iwidgets::auto_path instead of the global one.
        $iw = $iw.Replace('lappend auto_path', 'lappend ::auto_path')
        [System.IO.File]::WriteAllText("$Stage\kit.vfs\lib\iwidgets4.1.1\iwidgets.tcl", $iw)
        Get-ChildItem "$vmIwidgets\generic" -File | Copy-Item -Destination "$Stage\kit.vfs\lib\iwidgets4.1.1\generic\"
        # Its license.terms must travel with the code: the file says the
        # copyright holder is listed per source file and requires the notice in
        # all copies, and 58 .itk/.itcl files ship without any text otherwise.
        Copy-Item "$vmIwidgets\license.terms" "$Stage\kit.vfs\lib\iwidgets4.1.1\license.terms"

        # tkdnd 2.9.5: Tcl side (kit_init.tcl wires the static C part)
        New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\tkdnd2.9.5" | Out-Null
        Copy-Item "$vmTkdnd\library\*.tcl" "$Stage\kit.vfs\lib\tkdnd2.9.5\"

        # Treectrl 2.5.2: treectrl.tcl + filelist-bindings.tcl (::treectrl_library)
        # The directory is named after the version the tree DECLARES (2.5.2),
        # while the tree itself is build\mingw\ext\tktreectrl-2.5.1 -- the
        # archive and the directory say 2.5.1 and the tree says 2.5.2
        # (docs/SOURCES.md). The package name is not derived from the manifest:
        # it is what the tree's own configure.ac declares.
        New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\treectrl2.5.2" | Out-Null
        Copy-Item "$vmTreetrl\library\*.tcl" "$Stage\kit.vfs\lib\treectrl2.5.2\"
    } else {
        # Console startup script: tclsh semantics + TclReadLine REPL.
        # The GUI kit intentionally has NO main.tcl (stock wish behaviour).
        Copy-Item "$Root\src\kit\vfs\main.tcl" "$Stage\kit.vfs\"
    }
}

function New-KitZip {
    param([string]$ZipName)
    # Fast pure-.NET zip with forward-slash entry names and directory
    # entries (zipfs-compatible; ~100x faster than zipfs mkzip). Entries go
    # through scripts\zip-entry.ps1 so every timestamp is pinned and the
    # image is byte-identical between runs; Get-SortedFile walks the tree in
    # ordinal path order for the same reason (bare Get-ChildItem order is
    # NTFS-index order, and Sort-Object compares with the current culture).
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    . "$Root\scripts\zip-entry.ps1"
    $zipPath = "$Stage\$ZipName"
    Remove-Item $zipPath -Force -ErrorAction SilentlyContinue
    $zip = [System.IO.Compression.ZipFile]::Open($zipPath, 'Create')
    try {
        # $vfsRoot, not $root: PowerShell names are case-INsensitive, so assigning
        # $root here silently overwrote the $Root parameter holding the repo path.
        # Latent only today (nothing reads $Root after this line), but the shape is
        # the one that silently reported "0 opened" twice in this repository's history.
        $vfsRoot = (Resolve-Path "$Stage\kit.vfs").Path.TrimEnd('\') + '\'
        $dirs = [System.Collections.Generic.HashSet[string]]::new()
        $files = Get-SortedFile -Path "$Stage\kit.vfs"
        foreach ($f in $files) {
            $rel = $f.FullName.Substring($vfsRoot.Length) -replace '\\','/'
            $d = [System.IO.Path]::GetDirectoryName($rel) -replace '\\','/'
            while ($d -and $dirs.Add($d)) {
                Add-ZipDir -Zip $zip -Name ($d + '/')
                $d = [System.IO.Path]::GetDirectoryName($d) -replace '\\','/'
            }
            Add-ZipFile -Zip $zip -Source $f.FullName -Name $rel -Level ([System.IO.Compression.CompressionLevel]::Fastest)
        }
    } finally { $zip.Dispose() }
}

function Join-Binaries {
    param([string[]]$Parts, [string]$Destination)
    $out = [System.IO.File]::Create($Destination)
    try {
        foreach ($p in $Parts) {
            $in = [System.IO.File]::OpenRead($p)
            try { $in.CopyTo($out) } finally { $in.Dispose() }
        }
    } finally { $out.Dispose() }
}

# ---- console kit -------------------------------------------------------
New-VfsTree
New-KitZip 'kit-console.zip'
Join-Binaries @("$Kit\tclwinkit-raw.exe", "$Stage\kit-console.zip") "$Out\tclwin.exe"
if (-not (Test-Path "$Out\tclwin.exe")) { throw 'attach failed (console)' }

# ---- GUI kit ------------------------------------------------------------
New-VfsTree -WithTk
New-KitZip 'kit-gui.zip'
Join-Binaries @("$Kit\winkitwish-raw.exe", "$Stage\kit-gui.zip") "$Out\tkwin.exe"
if (-not (Test-Path "$Out\tkwin.exe")) { throw 'attach failed (gui)' }

Get-ChildItem $Out\*.exe | Select-Object Name, @{n='MB';e={[math]::Round($_.Length/1MB,2)}}
if ($PruneStats) {
    '--- kit.vfs prune (runtime-only staging) ---'
    $seen = @{}
    foreach ($s in $PruneStats) {
        $k = Split-Path $s.path -Leaf
        if ($seen.ContainsKey($k)) { continue }   # console pass repeats tcllib
        $seen[$k] = 1
        "{0,-22} {1,5} -> {2,5} files  removed {3,5}  freed {4,6} MB" -f `
            $k, $s.files, $s.kept, $s.removed, $s.freedMB
    }
}
Write-Host '=== MINGW KIT ASSEMBLED ==='
