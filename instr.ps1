<#
.SYNOPSIS
    Searches, auto-detects, and installs/builds apps from the kvxnomxyz/instastore repo layout.
.DESCRIPTION
    Handles three paradigms layout-wide:
    1. Prebuilt: Scraped/extracted folders requiring explicit file/registry setups.
    2. Installers: Standalone .exe files requiring silent installations.
    3. Build (js, c++, c#): Apps compiled locally via build.bat after processing prerequisite /libs.
#>
[CmdletBinding()]
param (
    [Parameter(Mandatory = $false, HelpMessage = "Search term for your applications")]
    [string]$SearchTerm = "",

    [Parameter(Mandatory = $false)]
    [string]$GitHubRepo = "kvxnomxyz/instastore"
)

# --- CONFIGURATION & ENV SETUP ---
$ApiUrl = "https://api.github.com/repos/$GitHubRepo/contents"
$LocalTemp = Join-Path $env:TEMP "InstaStore_Downloads"
if (-not (Test-Path $LocalTemp)) { New-Item -ItemType Directory -Path $LocalTemp -Force | Out-Null }

Write-Host "Connecting to GitHub Repository: $GitHubRepo..." -ForegroundColor Cyan

# --- HELPER: FETCH GITHUB CONTENTS ---
function Get-GitHubContents {
    param([string]$Path)
    $TargetUrl = if ([string]::IsNullOrEmpty($Path)) { $ApiUrl } else { "$ApiUrl/$Path" }
    try {
        $Response = Invoke-RestMethod -Uri $TargetUrl -Method Get -Headers @{"User-Agent"="PowerShell-InstaStore"} -ErrorAction Stop
        return $Response
    } catch {
        Write-Warning "Could not fetch path '$Path' from GitHub: $_"
        return $null
    }
}

# --- HELPER: DOWNLOAD FILE ---
function Download-RawFile {
    param([string]$DownloadUrl, [string]$DestinationPath)
    Write-Host "Downloading: $(Split-Path $DestinationPath -Leaf)..." -ForegroundColor Gray
    $ParentDir = Split-Path $DestinationPath -Parent
    if (-not (Test-Path $ParentDir)) { New-Item -ItemType Directory -Path $ParentDir -Force | Out-Null }
    Invoke-WebRequest -Uri $DownloadUrl -OutFile $DestinationPath -UseBasicParsing
}

# --- HELPER: RECURSIVE DOWNLOAD FOR DIRECTORIES ---
function Download-GitHubFolder {
    param([string]$RepoPath, [string]$LocalDestination)
    $Items = Get-GitHubContents -Path $RepoPath
    foreach ($Item in $Items) {
        $LocalItemPath = Join-Path $LocalDestination $Item.name
        if ($Item.type -eq "dir") {
            Download-GitHubFolder -RepoPath $Item.path -LocalDestination $LocalItemPath
        } else {
            Download-RawFile -DownloadUrl $Item.download_url -DestinationPath $LocalItemPath
        }
    }
}

# --- PARSING THE REPO STRUCTURE ---
$AppCatalog = @()
$TopLevelDirs = @("prebuilt", "installers", "build/js", "build/c++", "build/c#")

foreach ($Dir in $TopLevelDirs) {
    Write-Host "Scanning /$Dir..." -ForegroundColor DarkGray
    $Contents = Get-GitHubContents -Path $Dir
    if ($null -ne $Contents) {
        foreach ($Item in $Contents) {
            # Each direct child of these directories counts as an installable target app
            if ($Item.type -eq "dir" -or $Dir -eq "installers") {
                $CleanName = $Item.name -replace "\.exe$",""
                
                # Filter via user SearchTerm if provided
                if ($SearchTerm -and $CleanName -notmatch $SearchTerm) { continue }

                $AppCatalog += [PSCustomObject]@{
                    Name       = $CleanName
                    Category   = if ($Dir -like "build*") { "Build ($($Dir.Split('/')[1]))" } else { $Dir }
                    RepoPath   = $Item.path
                    Type       = $Item.type
                    Url        = $Item.download_url
                }
            }
        }
    }
}

# --- USER SELECTION INTERFACE ---
if ($AppCatalog.Count -eq 0) {
    Write-Host "No programs matched your search term '$SearchTerm'." -ForegroundColor Yellow
    Exit
}

Write-Host "`n=== AVAILABLE PROGRAMS FOUND ===" -ForegroundColor Green
for ($i = 0; $i -lt $AppCatalog.Count; $i++) {
    Write-Host ("[{0}] {1} ({2})" -f $i, $AppCatalog[$i].Name, $AppCatalog[$i].Category)
}

$Selection = Read-Host "`nEnter the number of the program you wish to install"
if (-not ($Selection -match "^\d+$") -or [int]$Selection -ge $AppCatalog.Count) {
    Write-Host "Invalid selection. Exiting." -ForegroundColor Red
    Exit
}

$SelectedApp = $AppCatalog[[int]$Selection]
Write-Host "`nProcessing installation sequence for: $($SelectedApp.Name)..." -ForegroundColor Cyan

# --- AUTOMATED DETECT & EXECUTE ENGINE ---
$AppTempDir = Join-Path $LocalTemp $SelectedApp.Name
if (Test-Path $AppTempDir) { Remove-Item $AppTempDir -Recurse -Force | Out-Null }
New-Item -ItemType Directory -Path $AppTempDir -Force | Out-Null

switch -Wildcard ($SelectedApp.Category) {

    "installers" {
        # Standalone executables setup
        $ExePath = Join-Path $AppTempDir "$($SelectedApp.Name).exe"
        Download-RawFile -DownloadUrl $SelectedApp.Url -DestinationPath $ExePath
        
        Write-Host "Launching installer silently..." -ForegroundColor Yellow
        # Try running with common generic silent flags
        Start-Process -FilePath $ExePath -ArgumentList "/S", "/silent", "/verysilent", "/qn" -Wait -NoNewWindow
        Write-Host "Installation process completed." -ForegroundColor Green
    }

    "prebuilt" {
        # Scraped program file folders needing alignment
        Write-Host "Downloading prebuilt directory tree..." -ForegroundColor Yellow
        Download-GitHubFolder -RepoPath $SelectedApp.RepoPath -LocalDestination $AppTempDir
        
        # Auto-detect primary executable
        $Executables = Get-ChildItem -Path $AppTempDir -Filter *.exe -Recurse
        if ($Executables.Count -gt 0) {
            # Guessing main file by folder name similarity, or grabbing the largest/first choice
            $PrimaryExe = $Executables | Where-Object { $_.Name -like "*$($SelectedApp.Name)*" } | Select-Object -First 1
            if ($null -eq $PrimaryExe) { $PrimaryExe = $Executables | Sort-Object Length -Descending | Select-Object -First 1 }
            
            Write-Host "Detected main application entry point: $($PrimaryExe.FullName)" -ForegroundColor Gray
            
            # Move out of temp into local system path if preferred, or run setup tasks here
            $InstallTarget = Join-Path $env:ProgramFiles $SelectedApp.Name
            if (-not (Test-Path $InstallTarget)) { New-Item -ItemType Directory -Path $InstallTarget -Force | Out-Null }
            
            Write-Host "Deploying to system workspace: $InstallTarget" -ForegroundColor Yellow
            Copy-Item -Path "$AppTempDir\*" -Destination $InstallTarget -Recurse -Force
            
            Write-Host "Prebuilt deployment complete." -ForegroundColor Green
        }
    }

    "Build*" {
        # Local compiler setup rule framework
        Write-Host "Downloading source trees and configurations..." -ForegroundColor Yellow
        Download-GitHubFolder -RepoPath $SelectedApp.RepoPath -LocalDestination $AppTempDir
        
        $LibsFolder = Join-Path $AppTempDir "libs"
        $BuildBat   = Join-Path $AppTempDir "build.bat"

        # 1. Look for and execute all prerequisite library installers first
        if (Test-Path $LibsFolder) {
            Write-Host "Scanning and executing embedded /libs dependency installers..." -ForegroundColor Yellow
            $LibExes = Get-ChildItem -Path $LibsFolder -Filter *.exe
            foreach ($Lib in $LibExes) {
                Write-Host "Executing sub-runtime installer: $($Lib.Name)" -ForegroundColor DarkYellow
                Start-Process -FilePath $Lib.FullName -ArgumentList "/S", "/silent", "/qn" -Wait -NoNewWindow
            }
        }

        # 2. Run execution script hook
        if (Test-Path $BuildBat) {
            Write-Host "Triggering automation compiler compilation hook (build.bat)..." -ForegroundColor Yellow
            Push-Location $AppTempDir
            try {
                & cmd.exe /c build.bat
                Write-Host "Build compilation sequence finished successfully." -ForegroundColor Green
            } catch {
                Write-Error "The structural script build hook failed: $_"
            } finally {
                Pop-Location
            }
        } else {
            Write-Warning "A build app configuration wrapper structural rule error occurred: build.bat not found."
        }
    }
}

# Clean dynamic download footprint cache safely
if (Test-Path $AppTempDir) { Remove-Item $AppTempDir -Recurse -Force -ErrorAction SilentlyContinue }
