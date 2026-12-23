param(
    [string]$ArchivePath,
    [string]$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path,
    [string]$ReadelfPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.IO.Compression.FileSystem

function Get-InstalledReadelfPath {
    param([string]$ExplicitPath)

    if ($ExplicitPath -and (Test-Path $ExplicitPath)) {
        return (Resolve-Path $ExplicitPath).Path
    }

    $candidates = @()

    if ($env:ANDROID_NDK_HOME) {
        $candidates += (Join-Path $env:ANDROID_NDK_HOME "toolchains/llvm/prebuilt/windows-x86_64/bin/llvm-readelf.exe")
    }
    if ($env:ANDROID_NDK_ROOT) {
        $candidates += (Join-Path $env:ANDROID_NDK_ROOT "toolchains/llvm/prebuilt/windows-x86_64/bin/llvm-readelf.exe")
    }
    if ($env:ANDROID_HOME) {
        $candidates += Get-ChildItem -Path (Join-Path $env:ANDROID_HOME "ndk/*/toolchains/llvm/prebuilt/windows-x86_64/bin/llvm-readelf.exe") -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }
    }

    $localSdkRoot = Join-Path $env:LOCALAPPDATA "Android/Sdk"
    if (Test-Path $localSdkRoot) {
        $candidates += Get-ChildItem -Path (Join-Path $localSdkRoot "ndk/*/toolchains/llvm/prebuilt/windows-x86_64/bin/llvm-readelf.exe") -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }
    }

    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path $candidate)) {
            return (Resolve-Path $candidate).Path
        }
    }

    return $null
}

function Get-AlignmentFromReadelf {
    param(
        [string]$Readelf,
        [string]$SoPath
    )

    $output = & $Readelf -l $SoPath 2>$null
    if (-not $output) {
        return $null
    }

    $alignments = @()
    foreach ($line in $output) {
        if ($line -match "^\s*LOAD\s+.*\s(0x[0-9a-fA-F]+)\s*$") {
            $hex = $Matches[1] -replace "^0x", ""
            $alignments += [Convert]::ToInt32($hex, 16)
        }
    }

    if ($alignments.Count -eq 0) {
        return $null
    }

    return ($alignments | Measure-Object -Maximum).Maximum
}

function Get-SoEntriesFromZip {
    param(
        [string]$ZipPath,
        [string]$SourceLabel
    )

    $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName -notmatch "\.so$") {
                continue
            }
            if ($entry.FullName -notmatch "(^|/)(jni|lib|base/lib)/[^/]+/[^/]+\.so$") {
                continue
            }

            $parts = $entry.FullName -split "/"
            $abi = "unknown"
            for ($i = 0; $i -lt $parts.Length; $i++) {
                if ($parts[$i] -match "^(arm64-v8a|armeabi-v7a|x86_64|x86|armeabi)$") {
                    $abi = $parts[$i]
                    break
                }
            }

            [pscustomobject]@{
                Source = $SourceLabel
                EntryPath = $entry.FullName
                Abi = $abi
                SoName = [System.IO.Path]::GetFileName($entry.FullName)
            }
        }
    } finally {
        $zip.Dispose()
    }
}

function Test-Alignment {
    param(
        [string]$ZipPath,
        [string]$EntryPath,
        [string]$ResolvedReadelf
    )

    if (-not $ResolvedReadelf) {
        return [pscustomobject]@{
            AlignHex = "n/a"
            Status = "NOT_CHECKED"
        }
    }

    $tmpDir = Join-Path $env:TEMP ("scan16kb-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tmpDir | Out-Null
    $tmpSo = Join-Path $tmpDir ([System.IO.Path]::GetFileName($EntryPath))

    $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        $entry = $zip.Entries | Where-Object { $_.FullName -eq $EntryPath } | Select-Object -First 1
        if (-not $entry) {
            return [pscustomobject]@{
                AlignHex = "n/a"
                Status = "NOT_FOUND"
            }
        }
        $entryStream = $entry.Open()
        try {
            $fileStream = [System.IO.File]::Create($tmpSo)
            try {
                $entryStream.CopyTo($fileStream)
            } finally {
                $fileStream.Dispose()
            }
        } finally {
            $entryStream.Dispose()
        }
    } finally {
        $zip.Dispose()
    }

    try {
        $maxAlign = Get-AlignmentFromReadelf -Readelf $ResolvedReadelf -SoPath $tmpSo
        if ($null -eq $maxAlign) {
            return [pscustomobject]@{
                AlignHex = "n/a"
                Status = "UNKNOWN"
            }
        }

        $alignHex = ("0x{0:X}" -f ([int64]$maxAlign))
        $status = if ($maxAlign -ge 16384) { "OK_16KB" } else { "FAIL_LT_16KB" }

        return [pscustomobject]@{
            AlignHex = $alignHex
            Status = $status
        }
    } finally {
        if (Test-Path $tmpDir) {
            Remove-Item -Recurse -Force $tmpDir
        }
    }
}

$resolvedReadelf = Get-InstalledReadelfPath -ExplicitPath $ReadelfPath

if ($resolvedReadelf) {
    Write-Host "Using readelf: $resolvedReadelf"
} else {
    Write-Host "readelf not found: alignment checks will be skipped."
}

$results = @()

$aarDir = Join-Path $RepoRoot "src/android/libs"
if (Test-Path $aarDir) {
    $aars = Get-ChildItem -Path $aarDir -Filter *.aar
    foreach ($aar in $aars) {
        $entries = Get-SoEntriesFromZip -ZipPath $aar.FullName -SourceLabel $aar.Name
        foreach ($item in $entries) {
            $alignment = Test-Alignment -ZipPath $aar.FullName -EntryPath $item.EntryPath -ResolvedReadelf $resolvedReadelf
            $results += [pscustomobject]@{
                Source = $item.Source
                Abi = $item.Abi
                SoName = $item.SoName
                Entry = $item.EntryPath
                Align = $alignment.AlignHex
                Status = $alignment.Status
            }
        }
    }
}

if ($ArchivePath) {
    if (-not (Test-Path $ArchivePath)) {
        throw "Archive not found: $ArchivePath"
    }
    $archiveFull = (Resolve-Path $ArchivePath).Path
    $entries = Get-SoEntriesFromZip -ZipPath $archiveFull -SourceLabel ([System.IO.Path]::GetFileName($archiveFull))
    foreach ($item in $entries) {
        $alignment = Test-Alignment -ZipPath $archiveFull -EntryPath $item.EntryPath -ResolvedReadelf $resolvedReadelf
        $results += [pscustomobject]@{
            Source = $item.Source
            Abi = $item.Abi
            SoName = $item.SoName
            Entry = $item.EntryPath
            Align = $alignment.AlignHex
            Status = $alignment.Status
        }
    }
}

if ($results.Count -eq 0) {
    Write-Host "No native .so entries found."
    exit 0
}

$results |
    Sort-Object Source, Abi, SoName |
    Format-Table Source, Abi, SoName, Align, Status -AutoSize

$failing = @($results | Where-Object { $_.Status -eq "FAIL_LT_16KB" })
if ($failing.Count -gt 0) {
    Write-Host ""
    Write-Host "Failing libraries (< 16 KB):"
    $failing | Sort-Object Source, Abi, SoName | Format-Table Source, Abi, SoName, Align -AutoSize
    exit 2
}
