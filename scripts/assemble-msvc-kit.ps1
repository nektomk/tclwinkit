# assemble-msvc-kit.ps1 -- stage VFS, zip it with zipfs, attach to kit exes.
# Usage: pwsh -File scripts\assemble-msvc-kit.ps1
param(
    [string]$Root = ''
)
$ErrorActionPreference = 'Stop'

# $PSScriptRoot is not populated during parameter binding on Windows
# PowerShell 5.1, so the default is resolved in the body, not in param().
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }

# The nmake output dir name embeds the toolset version, so it is discovered
# rather than hardcoded (see scripts\msvc-common.ps1).
. "$Root\scripts\msvc-common.ps1"

# The vendor trees are resolved through the shared manifest reader
# (scripts/vendor-manifest.ps1) instead of being spelled out here. Before
# that, this file carried 14 distinct vendor-tree literals -- 20 of them in
# all, like "$Ext\twapi-5.2.0" and "$Common\cawt-3.1.1" -- and a version bump
# that moved a layout.dir left every one of them pointing at a directory that
# would never exist: the kit would silently lose that package's Tcl side, and
# the failure would look like a missing package rather than a renamed
# directory.
. "$Root\scripts\vendor-manifest.ps1"

# The trees, one variable per component. The names are the manifest's own
# component names, which are case-sensitive: Tcl, Tk, TWAPI, CAWT, Img,
# TclReadLine.
$vmTcl         = Get-VendorDir -Component 'Tcl'        -Chain 'msvc' -Root $Root
$vmTk          = Get-VendorDir -Component 'Tk'         -Chain 'msvc' -Root $Root
$vmTwapi       = Get-VendorDir -Component 'TWAPI'      -Chain 'msvc' -Root $Root
$vmCawt        = Get-VendorDir -Component 'CAWT'       -Chain 'msvc' -Root $Root
$vmTclReadLine = Get-VendorDir -Component 'TclReadLine' -Chain 'msvc' -Root $Root
$vmTcllib      = Get-VendorDir -Component 'tcllib'     -Chain 'msvc' -Root $Root
$vmTklib       = Get-VendorDir -Component 'tklib'      -Chain 'msvc' -Root $Root
$vmItk         = Get-VendorDir -Component 'itk'        -Chain 'msvc' -Root $Root
$vmIwidgets    = Get-VendorDir -Component 'iwidgets'   -Chain 'msvc' -Root $Root
$vmTkdnd       = Get-VendorDir -Component 'tkdnd'      -Chain 'msvc' -Root $Root
$vmTreetrl     = Get-VendorDir -Component 'tktreectrl' -Chain 'msvc' -Root $Root

# The PROVIDED packages: they arrive inside the Tcl tarball, under pkgs/, and
# are not manifest rows of their own -- the Tcl row's layout.provides lists
# them.
$vmItcl        = Get-ProviderDir -Provider 'Tcl' -Package 'itcl4.3.8'          -Chain 'msvc' -Root $Root
$vmThread      = Get-ProviderDir -Provider 'Tcl' -Package 'thread3.0.6'        -Chain 'msvc' -Root $Root
$vmTdbc        = Get-ProviderDir -Provider 'Tcl' -Package 'tdbc1.1.13'         -Chain 'msvc' -Root $Root
$vmTdbcSqlite3 = Get-ProviderDir -Provider 'Tcl' -Package 'tdbcsqlite3-1.1.13' -Chain 'msvc' -Root $Root
$vmTdbcOdbc    = Get-ProviderDir -Provider 'Tcl' -Package 'tdbcodbc1.1.13'     -Chain 'msvc' -Root $Root

$Builddir = Get-MsvcBuilddir -Path "$vmTcl\win"

$TclOut = "$vmTcl\win\$Builddir"
$TkOut  = "$vmTk\win\$Builddir"
$Kit    = "$Root\build\msvc\kit"
$Stage  = "$Kit\stage"
$Dist   = "$Root\dist"
# Short, chain-agnostic exe names (tclwin.exe / tkwin.exe) are what the release
# archive ships, so the two toolchains can no longer sit side by side in dist/:
# each gets its own subdirectory. The docs archive stays at the dist/ root.
$Out    = "$Dist\msvc"
New-Item -ItemType Directory -Force $Out | Out-Null

# Runtime-only staging rules: strip test suites, manuals, benchmarks and sample
# data out of the tcllib/tklib trees (they are published in the docs artifact).
. "$Root\scripts\kit-prune.ps1"
$PruneStats = @()

function New-VfsTree {
    param([switch]$WithTk)
    if (Test-Path $Stage) { Remove-Item -Recurse -Force $Stage }
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib" | Out-Null

    # Core script library (prepared by the nmake build: manifest->pkgIndex, no registry/dde pkgIndex)
    Copy-Item -Recurse "$TclOut\libtcl.vfs\tcl_library" "$Stage\kit.vfs\tcl_library"
    if ($WithTk) {
        # Tk script library (demos already removed by the tk build)
        Copy-Item -Recurse "$TkOut\libtk.vfs\tk_library" "$Stage\kit.vfs\tk_library"
    }

    # Kit Tcl bootstrap + the physical package index for static/mixed
    # packages (child interps discover it via //zipfs:/app on auto_path)
    Copy-Item "$Root\src\kit\vfs\lib\kit_init.tcl" "$Stage\kit.vfs\lib\"
    Copy-Item "$Root\src\kit\vfs\lib\pkgIndex.tcl" "$Stage\kit.vfs\lib\"

    # Safe-interpreter bootstrap, staged for BOTH passes (B5.4).
    #
    # Console: main.tcl sources safe_master.tcl only when the C entry point
    # published ::winkit::safe_mode, so tclwin.exe carries the file and never
    # reads it -- one shared image for both console exes is what keeps their
    # main.tcl from drifting apart.
    #
    # GUI: kit_safe_wish_main.c points Tcl_SetStartupScript at
    # lib/winkit/safe_main_gui.tcl (its SAFE-STARTUP block), and that script in
    # turn sources safe_master.tcl. tkwin.exe never reads either file, and two
    # independent mechanisms guarantee it: nothing promotes a file under
    # lib/winkit/ to a startup script (TclZipfs_AppHook promotes /main.tcl only,
    # tclZipfs.c:6637-6641), and lib/winkit carries no pkgIndex.tcl, so the
    # default tclPkgUnknown scan of auto_path children does not pick it up as a
    # package either.
    #
    # So this is dead weight in tkwin.exe, exactly as safe_master.tcl already is
    # in tclwin.exe -- the accepted price of one image per flavor pair. Plan
    # section 3.1 costs the alternative: a third GUI-safe image would add ~18 MB
    # per chain to dist for ~39 KB of real difference (the two files here).
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\winkit" | Out-Null
    Copy-Item "$Root\src\kit\vfs\lib\winkit\*.tcl" "$Stage\kit.vfs\lib\winkit\"

    # Tcl sides of mixed packages (C parts are linked into the exe)
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\tdbc" | Out-Null
    Copy-Item "$vmTdbc\library\tdbc.tcl"               "$Stage\kit.vfs\lib\tdbc\"
    Copy-Item "$vmTdbcSqlite3\library\tdbcsqlite3.tcl" "$Stage\kit.vfs\lib\tdbc\"
    Copy-Item "$vmTdbcOdbc\library\tdbcodbc.tcl"        "$Stage\kit.vfs\lib\tdbc\"

    # itcl 4 finds its itcl.tcl at [file dirname $tcl_library]/itcl<ver>/
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\itcl4.3.8" | Out-Null
    Copy-Item "$vmItcl\library\itcl.tcl" "$Stage\kit.vfs\itcl4.3.8\"

    # Thread's ttrace at the path its pkgIndex supports for zipfs kits
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\thread_library" | Out-Null
    Copy-Item "$vmThread\lib\ttrace.tcl" "$Stage\kit.vfs\thread_library\"

    # TWAPI: vendor library scripts + static-aware generated pkgIndex.tcl
    # (falls back to `load {} Twapi` -- matches the static registration)
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\twapi" | Out-Null
    Copy-Item "$vmTwapi\library\*.tcl" "$Stage\kit.vfs\lib\twapi\"
    # The build directory of the twapi tree is DISCOVERED, not spelled out:
    # Tcl's win/rules.vc names the output directory after the toolset that did
    # the build (Release_<arch>_VC<VCVER>), so a hardcoded name breaks on any
    # other toolset -- and this script already computes $Builddir for the core
    # trees. twapi has its own win/ tree, so its own name is discovered too.
    $twapiBd = Get-MsvcBuilddir -Path "$vmTwapi\win" -Hint 'run scripts\build-msvc-ext.bat first'
    Copy-Item "$vmTwapi\win\$twapiBd\pkgIndex.tcl" "$Stage\kit.vfs\lib\twapi\"

    # CAWT 3.1.1 (pure Tcl on top of twapi::comobj)
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\cawt" | Out-Null
    Copy-Item "$vmCawt\pkgIndex.tcl" "$Stage\kit.vfs\lib\cawt\"
    Copy-Item "$vmCawt\cawtapp.tcl"  "$Stage\kit.vfs\lib\cawt\"
    Get-ChildItem "$vmCawt" -Directory -Filter 'Cawt*' | ForEach-Object {
        Copy-Item -Recurse $_.FullName "$Stage\kit.vfs\lib\cawt\"
    }

    # TclReadLine (pure-Tcl REPL, package TclReadLine 1.1)
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\TclReadLine" | Out-Null
    Copy-Item "$vmTclReadLine\tclreadline.tcl" "$Stage\kit.vfs\lib\TclReadLine\"
    Copy-Item "$vmTclReadLine\pkgIndex.tcl"    "$Stage\kit.vfs\lib\TclReadLine\"
    Copy-Item "$Root\src\kit\vfs\lib\TclReadLine\tclreadline-win.tcl" "$Stage\kit.vfs\lib\TclReadLine\"

    # rl_json 0.17.8 - statically linked into the exe (kit_register.c),
    # so pkgIndex.tcl just needs 'load {} Rl_json' (no .lib file in VFS).
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\rl_json0.17.8" | Out-Null
    @'
if {[package vsatisfies [package provide Tcl] 9.0-]} {
    package ifneeded rl_json 0.17.8 [list load {} Rl_json]
} else {
    package ifneeded rl_json 0.17.8 [list load {} Rl_json]
}
'@ | Set-Content "$Stage\kit.vfs\lib\rl_json0.17.8\pkgIndex.tcl" -Encoding UTF8

    # mpexpr 1.2 - statically linked into the exe (kit_register.c),
    # so pkgIndex.tcl just needs 'load {} Mpexpr' (no .lib file in VFS).
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\mpexpr1.2" | Out-Null
    @'
if {[package vsatisfies [package provide Tcl] 9.0]} {
    package ifneeded Mpexpr 1.2 [list load {} Mpexpr]
} else {
    package ifneeded Mpexpr 1.2 [list load {} Mpexpr]
}
'@ | Set-Content "$Stage\kit.vfs\lib\mpexpr1.2\pkgIndex.tcl" -Encoding UTF8

    # tcllib 2.0 module tree (every module dir carries its pkgIndex.tcl)
    New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\tcllib2.0" | Out-Null
    Copy-Item -Recurse "$vmTcllib\modules\*" "$Stage\kit.vfs\lib\tcllib2.0\"
    $script:PruneStats += Remove-KitBloat "$Stage\kit.vfs\lib\tcllib2.0"

    if ($WithTk) {
        # tklib 0.9 (GUI variant only)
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
        # while the tree itself is build\msvc\ext\tktreectrl-2.5.1 -- the
        # archive and the directory say 2.5.1 and the tree says 2.5.2
        # (docs/SOURCES.md). The package name is not derived from the manifest:
        # it is what the tree's own configure.ac declares.
        New-Item -ItemType Directory -Force "$Stage\kit.vfs\lib\treectrl2.5.2" | Out-Null
        Copy-Item "$vmTreetrl\library\*.tcl" "$Stage\kit.vfs\lib\treectrl2.5.2\"
    } else {
        # Console startup script: tclsh semantics + TclReadLine REPL.
        # The GUI kit intentionally has NO main.tcl, so that tkwin.exe keeps
        # stock wish behaviour (TclZipfs_AppHook would otherwise promote it and
        # Tk_MainEx would stop treating argv[1] as the user's script). Its safe
        # flavor is routed by kit_safe_wish_main.c straight to
        # lib/winkit/safe_main_gui.tcl instead -- plan section 3.1, decision 20.
        # lib/winkit itself is staged above, for both passes.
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

# ---- safe console kit ---------------------------------------------------
# Attaches the SAME image to the safe stub: safe mode lives in the exe
# (kit_safe_main.c publishes ::winkit::safe_mode), not in the zip, so the two
# console kits are byte-identical apart from their stubs. Must run before the
# GUI pass below, which wipes $Stage.
Join-Binaries @("$Kit\tclsafe-raw.exe", "$Stage\kit-console.zip") "$Out\tclsafe.exe"
if (-not (Test-Path "$Out\tclsafe.exe")) { throw 'attach failed (safe console)' }

# ---- GUI kit ------------------------------------------------------------
New-VfsTree -WithTk
New-KitZip 'kit-gui.zip'
Join-Binaries @("$Kit\winkitwish-raw.exe", "$Stage\kit-gui.zip") "$Out\tkwin.exe"
if (-not (Test-Path "$Out\tkwin.exe")) { throw 'attach failed (gui)' }

# ---- safe GUI kit --------------------------------------------------------
# Attaches the SAME image to the safe GUI stub: safe mode lives in the exe
# (kit_safe_wish_main.c publishes ::winkit::safe_mode and points the startup
# script at lib/winkit/safe_main_gui.tcl), not in the zip, so tkwin.exe and
# tksafe.exe are byte-identical apart from their stubs. Must run after the
# GUI pass above, which leaves kit-gui.zip in $Stage.
Join-Binaries @("$Kit\tksafe-raw.exe", "$Stage\kit-gui.zip") "$Out\tksafe.exe"
if (-not (Test-Path "$Out\tksafe.exe")) { throw 'attach failed (safe gui)' }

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
Write-Host '=== MSVC KIT ASSEMBLED ==='

