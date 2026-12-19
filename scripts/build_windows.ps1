# Builds the Windows version of PlasmaCutCam into build\PlasmaCutCam-win and zips it.
# Needs the Swift toolchain for Windows (swift.org) and the Visual Studio C++ tools it uses.
# -Installer also makes build\PlasmaCutCam-Setup-<version>.exe, which needs Inno Setup 6
# (winget install JRSoftware.InnoSetup).
# Usage: powershell -ExecutionPolicy Bypass -File scripts\build_windows.ps1 [-Version 1.0] [-NoZip] [-Installer]
param(
    [string]$Version = "1.0",
    [switch]$NoZip,
    [switch]$Installer
)
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root
$Out = Join-Path $Root 'build\PlasmaCutCam-win'
$Work = Join-Path $Root 'build\work-win'

function Step($text) { Write-Host "==> $text" -ForegroundColor Cyan }
function Find-Tool($name) {
    $c = Get-Command $name -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    $toolchainBin = Split-Path -Parent (Get-Command swift).Source
    $p = Join-Path $toolchainBin $name
    if (Test-Path $p) { return $p }
    return $null
}

function Find-Iscc {
    $c = Get-Command 'ISCC.exe' -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    foreach ($dir in "$env:LOCALAPPDATA\Programs", ${env:ProgramFiles(x86)}, $env:ProgramFiles) {
        if (-not $dir) { continue }
        $p = Join-Path $dir 'Inno Setup 6\ISCC.exe'
        if (Test-Path $p) { return $p }
    }
    return $null
}

if (-not (Get-Command swift -ErrorAction SilentlyContinue)) { throw "swift isn't on PATH. Install the Swift toolchain for Windows first." }
# Check before the long build, not after it.
if ($Installer) {
    $iscc = Find-Iscc
    if (-not $iscc) { throw "-Installer needs Inno Setup 6 (ISCC.exe). Install it with: winget install JRSoftware.InnoSetup" }
}
Remove-Item -Recurse -Force $Out, $Work -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $Out, $Work | Out-Null

# ---------------------------------------------------------------- icon and version resource
Step "Icon and version resource"
& (Join-Path $PSScriptRoot 'make_icon.ps1') -Out (Join-Path $Work 'PlasmaCutCam.ico')
$parts = @($Version.Split('.') | ForEach-Object { [int]$_ })
while ($parts.Count -lt 4) { $parts += 0 }
$commaVersion = ($parts[0..3] -join ',')
# Plain ASCII so it needs no code page; numbers instead of winver.h names so it needs no include path.
$rc = @"
1 ICON "PlasmaCutCam.ico"

1 VERSIONINFO
FILEVERSION $commaVersion
PRODUCTVERSION $commaVersion
FILEFLAGSMASK 0x3F
FILEFLAGS 0x0
FILEOS 0x40004
FILETYPE 0x1
FILESUBTYPE 0x0
BEGIN
    BLOCK "StringFileInfo"
    BEGIN
        BLOCK "040904B0"
        BEGIN
            VALUE "FileDescription", "PlasmaCutCam - CAM for CNC plasma tables"
            VALUE "FileVersion", "$Version"
            VALUE "ProductName", "PlasmaCutCam"
            VALUE "ProductVersion", "$Version"
        END
    END
    BLOCK "VarFileInfo"
    BEGIN
        VALUE "Translation", 0x409, 1200
    END
END
"@
Set-Content -Path (Join-Path $Work 'PlasmaCutCam.rc') -Value $rc -Encoding Ascii
$res = Join-Path $Work 'PlasmaCutCam.res'
$llvmRc = Find-Tool 'llvm-rc.exe'
if ($llvmRc) {
    & $llvmRc /nologo /fo $res (Join-Path $Work 'PlasmaCutCam.rc')
} else {
    $rcExe = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\rc.exe" -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | Select-Object -First 1
    if (-not $rcExe) { throw "Neither llvm-rc.exe (Swift toolchain) nor rc.exe (Windows SDK) was found." }
    & $rcExe.FullName /nologo /fo $res (Join-Path $Work 'PlasmaCutCam.rc')
}
if ($LASTEXITCODE -ne 0) { throw "The resource compiler failed." }

# ---------------------------------------------------------------- compile
Step "Compiling (release)"
# The .res goes to the linker, so PlasmaCutCam.exe (and pcc.exe) get the icon and version details.
# SwiftPM doesn't count the .res as an input, so remove the old exes to make it link them again;
# otherwise a new -Version (or icon) never reaches exes whose sources haven't changed.
$Bin = (swift build -c release --show-bin-path).Trim()
Remove-Item (Join-Path $Bin 'PlasmaCutCam.exe'), (Join-Path $Bin 'pcc.exe') -ErrorAction SilentlyContinue
swift build -c release -Xlinker $res
if ($LASTEXITCODE -ne 0) { throw "swift build failed." }
Copy-Item (Join-Path $Bin 'PlasmaCutCam.exe'), (Join-Path $Bin 'pcc.exe') $Out

# ---------------------------------------------------------------- Swift runtime
Step "Swift runtime DLLs"
# Copy every DLL the programs load from the Swift runtime folder (Swift, Foundation, Dispatch, ICU and
# the Visual C++ runtime that ships with Swift), following imports until nothing new turns up.
$runtime = (where.exe swiftCore.dll 2>$null | Select-Object -First 1)
if (-not $runtime) { throw "swiftCore.dll isn't on PATH; is the Swift runtime installed?" }
$runtime = Split-Path -Parent $runtime
$readobj = Find-Tool 'llvm-readobj.exe'
if (-not $readobj) { throw "llvm-readobj.exe wasn't found next to swift.exe." }
$queue = New-Object System.Collections.Queue
$queue.Enqueue((Join-Path $Out 'PlasmaCutCam.exe')); $queue.Enqueue((Join-Path $Out 'pcc.exe'))
$copied = @{}
while ($queue.Count -gt 0) {
    $file = $queue.Dequeue()
    $imports = & $readobj --coff-imports $file | Select-String '^\s*Name: (\S+\.dll)\s*$' | ForEach-Object { $_.Matches[0].Groups[1].Value }
    foreach ($dll in $imports) {
        $key = $dll.ToLowerInvariant()
        if ($copied.ContainsKey($key)) { continue }
        $src = Join-Path $runtime $dll
        if (Test-Path $src) {
            $copied[$key] = $true
            Copy-Item $src $Out
            $queue.Enqueue((Join-Path $Out (Split-Path -Leaf $src)))
        }
    }
}
Write-Host ("    " + (($copied.Keys | Sort-Object) -join ', '))

# ---------------------------------------------------------------- help
Step "Help pages"
Copy-Item -Recurse (Join-Path $Root 'Help') (Join-Path $Out 'Help')
# The pages are written for the Mac. Swap Mac keys and places for Windows ones in this copy.
# Symbols are built from code points so this file stays plain ASCII (Windows PowerShell 5.1 reads
# scripts without a BOM as ANSI).
$cmd = [string][char]0x2318; $opt = [string][char]0x2325; $shift = [string][char]0x21E7; $del = [string][char]0x232B
$swaps = [ordered]@{
    # shortcuts that differ on Windows
    "$shift${cmd}Z" = 'Ctrl+Y'
    "$opt${cmd}G" = 'Ctrl+G'
    "$opt${cmd}P" = 'Ctrl+Alt+P'
    "$opt${cmd}D" = 'Ctrl+Alt+D'
    "${cmd}?" = 'F1'
    # the rest map one to one
    "$shift$cmd" = 'Ctrl+Shift+'
    $cmd = 'Ctrl+'
    $del = 'Delete'
    '<kbd>Return</kbd>' = '<kbd>Enter</kbd>'
    # mouse and touchpad
    'Drag empty space, right-drag, or scroll with two fingers on a trackpad.' = 'Drag empty space, or drag with the right or middle mouse button.'
    'Scroll wheel, pinch on a trackpad, or <kbd>Ctrl+</kbd>-scroll.' = 'Mouse wheel, or pinch on a touchpad.'
    '<td>Scroll, pinch</td>' = '<td>Mouse wheel, pinch</td>'
    '<td>Drag empty space, right-drag, two-finger scroll</td>' = '<td>Drag empty space, right-drag or middle-drag</td>'
    # places
    'the Finder' = 'File Explorer'
    '~/Library/Application Support/PlasmaCutCam/Posts/' = '%LOCALAPPDATA%\PlasmaCutCam\Posts\'
}
$utf8 = New-Object System.Text.UTF8Encoding($false)
foreach ($page in Get-ChildItem (Join-Path $Out 'Help') -Filter *.html) {
    $text = [System.IO.File]::ReadAllText($page.FullName, $utf8)
    foreach ($k in $swaps.Keys) { $text = $text.Replace($k, $swaps[$k]) }
    $text = [regex]::Replace($text, "$shift(?=[A-Z0-9])", 'Shift+')
    $text = [regex]::Replace($text, "$opt(?=[A-Z0-9])", 'Alt+')
    $text = $text.Replace($shift, 'Shift').Replace($opt, 'Alt')
    $text = [regex]::Replace($text, '\s*Recent files are also listed when you\s+right-click PlasmaCutCam in the Dock\.', '')
    [System.IO.File]::WriteAllText($page.FullName, $text, $utf8)
    foreach ($left in 'Finder', 'Dock', "$cmd", 'trackpad', 'Library/') {
        if ($text.Contains($left)) { Write-Warning "$($page.Name) still mentions '$left'" }
    }
}

# ---------------------------------------------------------------- splash and build details
Step "Splash picture and build details"
Copy-Item (Join-Path $Root 'Resources\splash.jpg') $Out   # splash / About window
$commit = ''
if (Get-Command git -ErrorAction SilentlyContinue) {
    $commit = (git rev-parse --short HEAD 2>$null)
    if ($LASTEXITCODE -ne 0 -or -not $commit) { $commit = '' }
    elseif (git status --porcelain --untracked-files=no 2>$null) { $commit = "$commit+" }
}
$buildInfo = [ordered]@{ version = $Version; commit = "$commit".Trim(); date = (Get-Date -Format 'yyyy-MM-dd') }
Set-Content -Path (Join-Path $Out 'build-info.json') -Value ($buildInfo | ConvertTo-Json) -Encoding Ascii

# ---------------------------------------------------------------- samples and read-me
Step "Samples and read-me"
New-Item -ItemType Directory -Force (Join-Path $Out 'Samples') | Out-Null
Copy-Item (Join-Path $Root 'Samples\*') (Join-Path $Out 'Samples') -Include *.dxf, *.svg, *.nc, *.pcc
$readme = @"
PlasmaCutCam $Version for Windows
================================

CAM for CNC plasma tables: import DXF and SVG drawings, nest parts, set lead-ins and pierce points,
simulate the cut and post G-code (MASSO DTHC, Mach3/4, LinuxCNC QtPlasmaC, GRBL, generic RS-274).

Run PlasmaCutCam.exe. Keep the files in this folder together: the DLLs are the Swift runtime the
program needs. Help > PlasmaCutCam Help (F1) opens the user guide in your browser.

pcc.exe is the command-line version, for scripts:
    pcc.exe Samples\bracket.dxf -o bracket.nc
Run pcc.exe --help for the options.

Your settings, recent files and custom post processors are kept in %LOCALAPPDATA%\PlasmaCutCam.

Needs Windows 10 or 11 (64-bit).
"@
Set-Content -Path (Join-Path $Out 'README.txt') -Value $readme -Encoding Ascii

# ---------------------------------------------------------------- zip
if (-not $NoZip) {
    Step "Zip"
    $zip = Join-Path $Root "build\PlasmaCutCam-win-$Version.zip"
    Remove-Item $zip -ErrorAction SilentlyContinue
    Compress-Archive -Path $Out -DestinationPath $zip
    Write-Host "Built $zip"
}

# ---------------------------------------------------------------- installer
if ($Installer) {
    Step "Installer (Inno Setup)"
    $setup = Join-Path $Root "build\PlasmaCutCam-Setup-$Version.exe"
    Remove-Item $setup -ErrorAction SilentlyContinue
    & $iscc /Q "/DAppVersion=$Version" "/DSourceDir=$Out" "/DOutputDir=$(Join-Path $Root 'build')" `
        "/DIconFile=$(Join-Path $Work 'PlasmaCutCam.ico')" (Join-Path $PSScriptRoot 'PlasmaCutCam.iss')
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $setup)) { throw "Inno Setup failed." }
    Write-Host "Built $setup"
}
Remove-Item -Recurse -Force $Work
Write-Host "Built $Out"
