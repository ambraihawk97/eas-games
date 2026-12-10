<#
.SYNOPSIS
    Builds the eas-games (solve9) iOS app and uses GitHub Actions to produce
    the unsigned .ipa, then downloads and extracts it locally.

.DESCRIPTION
    Steps performed:
      1. Local validation: pnpm install + "npx expo export --platform ios"
         (skipped with -SkipLocalBuild). If the repo is on a network/UNC path
         (e.g. a mapped NAS drive), sources are mirrored to a local workdir
         under %LOCALAPPDATA% first — pnpm postinstall scripts fail on UNC.
      2. Commit all changes and push to origin/<Branch>, which triggers the
         "Build Expo IPA" workflow.
      3. Poll the GitHub Actions run for the pushed commit until it completes.
      4. Download the Solve9.ipa artifact (double-zipped by GitHub), extract
         the inner .ipa and place it in -OutDir.

    Authentication uses the stored git credential for github.com
    (via "git credential fill"); fall back to the GH_TOKEN environment
    variable if you set one.

.PARAMETER RepoRoot
    Path to the git repository. Defaults to the directory of this script.

.PARAMETER Branch
    Branch to push and build. Defaults to "main".

.PARAMETER CommitMessage
    Commit message used when there are local changes. Defaults to
    "build: trigger iOS ipa build".

.PARAMETER SkipLocalBuild
    Skip the pnpm install + expo export validation.

.PARAMETER OutDir
    Directory for the final .ipa. Defaults to "<RepoRoot>\artifacts".

.PARAMETER PollIntervalSec
    Seconds between CI status polls. Defaults to 20.

.PARAMETER TimeoutMin
    Maximum minutes to wait for the CI run. Defaults to 90.

.PARAMETER ArtifactName
    GitHub Actions artifact name. Defaults to "Solve9.ipa".

.PARAMETER NoDeploy
    Skip the deploy step. By default the script opens Sideloadly with the
    fresh .ipa preloaded (and registers a user-level .ipa file association,
    so double-click also works). Sideloadly has no CLI, so you still click
    Start once in its window.

.EXAMPLE
    .\build-ipa.ps1

.EXAMPLE
    .\build-ipa.ps1 -SkipLocalBuild -CommitMessage "chore: try new build"
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = "",
    [string]$Branch = "main",
    [string]$CommitMessage = "build: trigger iOS ipa build",
    [switch]$SkipLocalBuild,
    [string]$OutDir = "",
    [int]$PollIntervalSec = 20,
    [int]$TimeoutMin = 90,
    [int]$MaxCiRetries = 5,
    [string]$ArtifactName = "Solve9.ipa",
    [switch]$NoDeploy
)

$ErrorActionPreference = "Stop"

$scriptDir = if ($PSScriptRoot) {
    $PSScriptRoot
} elseif ($MyInvocation.MyCommand.Path) {
    Split-Path -Parent $MyInvocation.MyCommand.Path
} else {
    (Get-Location).Path
}
if (-not $RepoRoot) { $RepoRoot = $scriptDir }
if (-not $OutDir) { $OutDir = Join-Path $RepoRoot "artifacts" }

function Write-Step([string]$message) {
    Write-Host "`n=== $message ===" -ForegroundColor Cyan
}

function Get-GitHubToken {
    if ($env:GH_TOKEN) { return $env:GH_TOKEN }

    if (Get-Command gh -ErrorAction SilentlyContinue) {
        $prev = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            $ghToken = (& gh auth token 2>$null | Out-String).Trim()
            if ($LASTEXITCODE -eq 0 -and $ghToken) { return $ghToken }
        } finally {
            $ErrorActionPreference = $prev
        }
    }

    $credInput = "protocol=https`r`nhost=github.com`r`n`r`n"
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $tmpIn = Join-Path ([IO.Path]::GetTempPath()) ("git-cred-" + [Guid]::NewGuid().ToString("N") + ".txt")
        try {
            [IO.File]::WriteAllText($tmpIn, $credInput)
            $lines = & cmd.exe /c "git credential fill < `"$tmpIn`"" 2>$null
        } finally {
            Remove-Item -LiteralPath $tmpIn -Force -ErrorAction SilentlyContinue
        }
    } finally {
        $ErrorActionPreference = $prev
    }

    $pwdLine = @($lines) | Where-Object { $_ -like "password=*" } | Select-Object -First 1
    if (-not $pwdLine) {
        throw "No GitHub credential available. Set GH_TOKEN, run 'gh auth login', or store a git credential for github.com."
    }
    return $pwdLine.Substring("password=".Length).Trim()
}

function Test-NetworkOrUncPath([string]$Path) {
    $full = [System.IO.Path]::GetFullPath($Path)
    if ($full.StartsWith("\\")) { return $true }
    $root = [System.IO.Path]::GetPathRoot($full)
    if (-not $root -or $root.Length -lt 2) { return $false }
    $driveLetter = $root.Substring(0, 1)
    if ($driveLetter -notmatch "^[A-Za-z]$") { return $false }
    if (-not ("BuildIpaNative.Kernel32" -as [type])) {
        Add-Type -Namespace BuildIpaNative -Name Kernel32 -MemberDefinition @"
            [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet=System.Runtime.InteropServices.CharSet.Auto, SetLastError=true)]
            public static extern uint GetDriveType(string lpRootPathName);
"@
    }
    # DRIVE_REMOTE = 4
    return ([BuildIpaNative.Kernel32]::GetDriveType("$($driveLetter):\") -eq 4)
}

function Sync-LocalBuildTree([string]$SourceRoot, [string]$DestRoot) {
    New-Item -ItemType Directory -Path $DestRoot -Force | Out-Null
    # /MIR keeps the local tree in sync; excluded dirs avoid huge/useless copies.
    $xd = @("node_modules", ".git", "dist", ".expo", "artifacts", "website", ".turbo", "android", "ios")
    $robocopyArgs = @($SourceRoot, $DestRoot, "/MIR", "/NFL", "/NDL", "/NJH", "/NJS", "/NP", "/R:2", "/W:2")
    foreach ($dir in $xd) { $robocopyArgs += @("/XD", $dir) }
    & robocopy.exe @robocopyArgs | Out-Null
    $code = $LASTEXITCODE
    # robocopy: 0-7 = success / extra files; >=8 = failure
    if ($code -ge 8) {
        throw "robocopy failed with exit code $code while mirroring to $DestRoot"
    }
    return $DestRoot
}

function Resolve-PnpmExe {
    if (Get-Command pnpm -ErrorAction SilentlyContinue) {
        pnpm --version *> $null
        if ($LASTEXITCODE -eq 0) { return "pnpm" }
    }
    $npmPrefix = Join-Path $HOME ".pnpm-global"
    $pnpmExe = Join-Path $npmPrefix "pnpm.cmd"
    $pnpmValid = $false
    if (Test-Path -LiteralPath $pnpmExe) {
        $null = & $pnpmExe --version 2>$null
        if ($LASTEXITCODE -eq 0) { $pnpmValid = $true }
    }
    if (-not $pnpmValid) {
        Write-Host "pnpm not working - reinstalling to $npmPrefix (no admin required)"
        Remove-Item -Recurse -Force $npmPrefix -ErrorAction SilentlyContinue
        npm install -g --allow-scripts=pnpm --prefix $npmPrefix pnpm
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $pnpmExe)) {
            throw "Installing pnpm via npm -g failed."
        }
    }
    $env:Path = "$npmPrefix;$env:Path"
    return $pnpmExe
}

if (-not (Test-Path -LiteralPath $RepoRoot)) { throw "RepoRoot does not exist: $RepoRoot" }
Push-Location $RepoRoot
try {
    git rev-parse --is-inside-work-tree | Out-Null
    $origin = git remote get-url origin
    if ($LASTEXITCODE -ne 0) { throw "No origin remote configured." }
} finally {
    Pop-Location
}

if ($origin -notmatch "github\.com[:/]([^/]+)/([^/\.]+?)(\.git)?$") {
    throw "Cannot parse GitHub owner/repo from origin: $origin"
}
$owner = $Matches[1]
$repo = $Matches[2]

Write-Step "Building, pushing and polling for $owner/$repo ($Branch)"
$apiBase = "https://api.github.com/repos/$owner/$repo"

if (-not $SkipLocalBuild) {
    Write-Step "Local build (pnpm install + expo export)"
    if (-not (Get-Command node -ErrorAction SilentlyContinue)) { throw "Node.js not found. Install Node 20+ and retry." }
    $pnpmExe = Resolve-PnpmExe

    $buildRoot = $RepoRoot
    if (Test-NetworkOrUncPath $RepoRoot) {
        $buildRoot = Join-Path $env:LOCALAPPDATA "eas-games-ipa-build\worktree"
        Write-Host "Repo is on a network/UNC path; mirroring sources to local disk:"
        Write-Host "  $buildRoot"
        Sync-LocalBuildTree -SourceRoot $RepoRoot -DestRoot $buildRoot | Out-Null
    }

    Push-Location $buildRoot
    try {
        & $pnpmExe install --node-linker=hoisted
        if ($LASTEXITCODE -ne 0) { throw "pnpm install failed." }
        $env:CI = "1"
        npx expo export --platform ios
        if ($LASTEXITCODE -ne 0) { throw "expo export failed." }
    } finally {
        Pop-Location
    }
}

if (-not (Test-Path -LiteralPath (Join-Path $RepoRoot ".github\workflows\build-expo-ipa.yml"))) {
    throw "Missing .github/workflows/build-expo-ipa.yml - commit it in the repo so CI runs on push."
}

Write-Step "Resolving GitHub credentials"
$token = Get-GitHubToken
$headers = @{
    Authorization = "Bearer $token"
    "User-Agent"  = "$repo-build-script"
}

Write-Step "Commit and push"
$triggeredAt = [DateTime]::UtcNow
$expectNewRun = $false
Push-Location $RepoRoot
try {
    git add -A
    $staged = git diff --cached --name-only
    if ($staged) {
        git commit -m $CommitMessage
        if ($LASTEXITCODE -ne 0) { throw "git commit failed." }
        $expectNewRun = $true
    } else {
        Write-Host "Working tree clean - nothing to commit."
    }

    $beforeSha = (git rev-parse "origin/$Branch" 2>$null)
    git push origin $Branch
    if ($LASTEXITCODE -ne 0) { throw "git push failed. Check credentials for github.com." }
    $sha = (git rev-parse HEAD).Trim()
    $afterSha = (git rev-parse "origin/$Branch").Trim()
    if ($beforeSha -and ($beforeSha.Trim() -ne $afterSha)) {
        $expectNewRun = $true
        $triggeredAt = [DateTime]::UtcNow
    }
} finally {
    Pop-Location
}

# If HEAD did not change, reuse a successful artifact when present; otherwise
# re-dispatch so we do not keep attaching to a prior cancelled/failed run.
if (-not $expectNewRun) {
    $existing = Invoke-RestMethod -Headers $headers -Uri "$apiBase/actions/runs?head_sha=$sha&per_page=10"
    $successful = @($existing.workflow_runs | Where-Object {
        $_.head_sha -eq $sha -and $_.status -eq "completed" -and $_.conclusion -eq "success"
    } | Select-Object -First 1)
    $active = @($existing.workflow_runs | Where-Object {
        $_.head_sha -eq $sha -and ($_.status -eq "queued" -or $_.status -eq "in_progress")
    } | Select-Object -First 1)

    if ($successful) {
        Write-Host "Found successful CI run for $sha - reusing artifact."
        $run = $successful[0]
    } elseif ($active) {
        Write-Host "CI already running for $sha - waiting on that run."
        $run = $active[0]
        $expectNewRun = $true
        $triggeredAt = [DateTime]::Parse($run.created_at).ToUniversalTime().AddSeconds(-5)
    } else {
        Write-Step "No usable CI run for $sha - dispatching Build Expo IPA"
        $dispatchBody = @{ ref = $Branch } | ConvertTo-Json
        Invoke-RestMethod -Method Post -Headers ($headers + @{ Accept = "application/vnd.github+json" }) `
            -Uri "$apiBase/actions/workflows/build-expo-ipa.yml/dispatches" `
            -ContentType "application/json" `
            -Body $dispatchBody | Out-Null
        $expectNewRun = $true
        $triggeredAt = [DateTime]::UtcNow.AddSeconds(-5)
        $run = $null
    }
} else {
    $run = $null
}

function Get-NewestRunForSha([string]$HeadSha, [datetime]$NotBeforeUtc, [bool]$RequireNotBefore) {
    $runs = Invoke-RestMethod -Headers $headers -Uri "$apiBase/actions/runs?head_sha=$HeadSha&per_page=10"
    $candidates = @($runs.workflow_runs | Where-Object { $_.head_sha -eq $HeadSha })
    if ($RequireNotBefore) {
        $candidates = @($candidates | Where-Object {
            ([DateTime]::Parse($_.created_at).ToUniversalTime()) -ge $NotBeforeUtc
        })
    }
    return $candidates |
        Sort-Object @{ Expression = {
            if ($_.status -eq "in_progress") { 0 }
            elseif ($_.status -eq "queued") { 1 }
            else { 2 }
        } }, @{ Expression = { [DateTime]::Parse($_.created_at) }; Descending = $true } |
        Select-Object -First 1
}

function Test-MacosCapacityCancel($WorkflowRun) {
    if ($WorkflowRun.conclusion -ne "cancelled" -and $WorkflowRun.conclusion -ne "failure") {
        return $false
    }
    try {
        $jobs = Invoke-RestMethod -Headers $headers -Uri "$apiBase/actions/runs/$($WorkflowRun.id)/jobs"
        $jobList = @($jobs.jobs)
        if ($jobList.Count -eq 0) { return $true }
        # Hosted macOS capacity cancels: no runner assigned, zero steps executed.
        return ($jobList | Where-Object {
            (-not $_.runner_name) -and (@($_.steps).Count -eq 0)
        }).Count -gt 0
    } catch {
        return ($WorkflowRun.conclusion -eq "cancelled")
    }
}

function Wait-ForWorkflowRun($InitialRun, [datetime]$NotBeforeUtc, [bool]$RequireNotBefore) {
    $deadline = (Get-Date).AddMinutes($TimeoutMin)
    $trackedId = if ($InitialRun) { [int64]$InitialRun.id } else { 0 }
    $current = $InitialRun
    $capacityRetries = 0

    while ((Get-Date) -lt $deadline) {
        if ($trackedId -gt 0) {
            $current = Invoke-RestMethod -Headers $headers -Uri "$apiBase/actions/runs/$trackedId"
        } else {
            $current = Get-NewestRunForSha -HeadSha $sha -NotBeforeUtc $NotBeforeUtc -RequireNotBefore $RequireNotBefore
            if ($current) { $trackedId = [int64]$current.id }
        }

        if ($current) {
            Write-Host ("CI status: {0}/{1} run={2} attempt={3} ({4})" -f `
                $current.status, $current.conclusion, $current.id, $current.run_attempt, $current.created_at)

            if ($current.status -eq "completed") {
                if ($current.conclusion -eq "success") { return $current }

                if ((Test-MacosCapacityCancel $current) -and ($capacityRetries -lt $MaxCiRetries)) {
                    $capacityRetries++
                    Write-Host ("macOS runner was never assigned (GitHub capacity). Re-running CI ({0}/{1})..." -f `
                        $capacityRetries, $MaxCiRetries) -ForegroundColor Yellow
                    Invoke-RestMethod -Method Post -Headers ($headers + @{ Accept = "application/vnd.github+json" }) `
                        -Uri "$apiBase/actions/runs/$trackedId/rerun" | Out-Null
                    Start-Sleep -Seconds ([Math]::Max($PollIntervalSec, 15))
                    continue
                }

                return $current
            }
        } else {
            Write-Host "Run not found yet..."
        }

        Start-Sleep -Seconds $PollIntervalSec
    }

    return $current
}

if (-not $run -or $run.status -ne "completed") {
    Write-Step "Waiting for CI run for commit $sha"
    $run = Wait-ForWorkflowRun -InitialRun $run -NotBeforeUtc $triggeredAt -RequireNotBefore $expectNewRun
}

if (-not $run) { throw "Timed out waiting for a workflow run for commit $sha. See $apiBase/actions" }

if ($run.status -ne "completed") {
    throw "Timed out after $TimeoutMin min; run is still $($run.status). See $($run.html_url)"
}

Write-Host ("CI completed: conclusion = {0} ({1})" -f $run.conclusion, $run.html_url)
if ($run.conclusion -ne "success") {
    $hint = ""
    if (Test-MacosCapacityCancel $run) {
        $hint = " GitHub cancelled before a macOS runner was assigned (ongoing capacity shortage). Re-run later with .\build-ipa.ps1 -SkipLocalBuild"
    }
    throw "CI run failed with conclusion '$($run.conclusion)'. See $($run.html_url).$hint"
}

Write-Step "Downloading artifact '$ArtifactName'"
$artResult = Invoke-RestMethod -Headers $headers -Uri "$apiBase/actions/runs/$($run.id)/artifacts"
$artifact = $artResult.artifacts | Where-Object { $_.name -eq $ArtifactName } | Select-Object -First 1
if (-not $artifact) { throw "Artifact '$ArtifactName' not found on run $($run.id)." }
if ($artifact.archived) { throw "Artifact '$ArtifactName' is archived; downloads limited." }

$tmpDir = Join-Path ([IO.Path]::GetTempPath()) ("sgd-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $tmpDir | Out-Null
try {
    $zipPath = Join-Path $tmpDir "artifact.zip"
    $innerDir = Join-Path $tmpDir "inner"
    New-Item -ItemType Directory -Path $innerDir | Out-Null

    & curl.exe -sS -L -H "Authorization: Bearer $token" -H "User-Agent: $repo-build-script" `
        -o $zipPath "$apiBase/actions/artifacts/$($artifact.id)/zip"
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $zipPath)) {
        throw "Failed to download artifact zip."
    }

    Expand-Archive -Path $zipPath -DestinationPath $innerDir
    $innerIpa = Get-ChildItem -Path $innerDir -Recurse -Filter *.ipa | Select-Object -First 1
    if (-not $innerIpa) { throw "No .ipa found inside the artifact zip." }

    if (-not (Test-Path -LiteralPath $OutDir)) {
        New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
    }
    $finalPath = Join-Path $OutDir $innerIpa.Name
    Copy-Item -Force -LiteralPath $innerIpa.FullName -Destination $finalPath
    $sizeMB = "{0:N1}" -f ((Get-Item -LiteralPath $finalPath).Length / 1MB)

    Write-Host ""
    Write-Host "SUCCESS: $finalPath ($sizeMB MB)" -ForegroundColor Green
    Write-Host "Sideload with Sideloadly using this .ipa" -ForegroundColor Green
} finally {
    Remove-Item -Recurse -Force $tmpDir -ErrorAction SilentlyContinue
}

if (-not $NoDeploy) {
    Write-Step "Deploy: opening Sideloadly with $finalPath"

    $sideloadly = Join-Path $env:LOCALAPPDATA "Sideloadly\sideloadly.exe"
    if (-not (Test-Path -LiteralPath $sideloadly)) {
        throw "Sideloadly not found at $sideloadly - install it first or pass -NoDeploy."
    }

    $existing = @(Get-Process -Name "sideloadly" -ErrorAction SilentlyContinue)
    if ($existing.Count -gt 0) {
        Write-Host "Closing running Sideloadly ($($existing.Count) window process) so the new ipa loads (daemon left running)..."
        $existing | ForEach-Object { $null = $_.CloseMainWindow() }
        Start-Sleep -Seconds 2
        Get-Process -Name "sideloadly" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
    }

    $progId = "Sideloadly.IPA"
    try {
        $extKey = "HKCU:\Software\Classes\.ipa"
        $progKey = "HKCU:\Software\Classes\$progId"
        $cmdKey = "HKCU:\Software\Classes\$progId\shell\open\command"
        New-Item -Path $extKey -Force | Out-Null
        Set-ItemProperty -Path $extKey -Name "(default)" -Value $progId
        New-Item -Path $progKey -Force | Out-Null
        Set-ItemProperty -Path $progKey -Name "(default)" -Value "Sideloadly IPA Package"
        New-Item -Path $cmdKey -Force | Out-Null
        Set-ItemProperty -Path $cmdKey -Name "(default)" -Value ('"{0}" "%1"' -f $sideloadly)
        Write-Host "Registered user-level .ipa -> Sideloadly association (double-click works too)."
    } catch {
        Write-Host "Could not register .ipa association: $($_.Exception.Message)"
    }

    Start-Process -FilePath $sideloadly -ArgumentList ('"{0}"' -f $finalPath)
    Write-Host ""
    Write-Host "Sideloadly launched with the ipa path passed in." -ForegroundColor Yellow
    Write-Host "  1. Confirm the IPA field shows Solve9.ipa (if empty, drag it from: $OutDir)" -ForegroundColor Yellow
    Write-Host "  2. Device + Apple ID are remembered - click Start." -ForegroundColor Yellow
    Write-Host "Note: Sideloadly has no CLI, so this final click is unavoidable with it." -ForegroundColor Yellow
}