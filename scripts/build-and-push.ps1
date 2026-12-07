param(
    [string]$Namespace = "",
    [string]$Tag = "v1.0.0",
    [string]$Registry = "ccr.ccs.tencentyun.com",
    [string]$ImageName = "imyai-sandbox",
    [switch]$Overseas,
    [switch]$SkipVerify,
    [switch]$SkipPush
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir

if (-not $SkipPush -and [string]::IsNullOrWhiteSpace($Namespace)) {
    throw "Parameter -Namespace is required unless -SkipPush is specified."
}

if (-not [string]::IsNullOrWhiteSpace($Namespace)) {
    $FullImage = "$Registry/$Namespace/${ImageName}:$Tag"
} else {
    $FullImage = "${ImageName}:$Tag"
}

$BuildArgs = @("build", "--platform", "linux/amd64")
if ($Overseas) {
    $BuildArgs += @(
        "--build-arg", "APT_MIRROR=",
        "--build-arg", "PIP_INDEX_URL=",
        "--build-arg", "NODE_DIST_MIRROR=https://nodejs.org/dist"
    )
}
$BuildArgs += @("-t", $FullImage, $RootDir)

$env:DOCKER_BUILDKIT = "1"
Write-Host "==> Building image ($FullImage) for linux/amd64..."
& docker @BuildArgs
if ($LASTEXITCODE -ne 0) {
    throw "docker build failed with exit code $LASTEXITCODE."
}

if (-not $SkipVerify) {
    Write-Host "==> Running offline smoke test (--network=none)..."
    & docker run --rm --network=none --entrypoint python3 $FullImage /usr/local/bin/verify-sandbox.py
    if ($LASTEXITCODE -ne 0) {
        throw "Offline smoke test failed with exit code $LASTEXITCODE."
    }

    Write-Host "==> Verifying envd /health on port 49983..."
    $ContainerId = ""
    try {
        $ContainerId = (& docker run -d -p 127.0.0.1::49983 $FullImage).Trim()
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($ContainerId)) {
            throw "Failed to start container for envd health check."
        }

        $PortLine = (& docker port $ContainerId 49983/tcp | Select-Object -First 1).Trim()
        if ($LASTEXITCODE -ne 0 -or -not ($PortLine -match ":(\d+)$")) {
            throw "Failed to resolve mapped host port for 49983/tcp: $PortLine"
        }
        $HostPort = $Matches[1]

        $HealthOk = $false
        for ($i = 1; $i -le 15; $i++) {
            try {
                $Resp = Invoke-WebRequest -Uri "http://127.0.0.1:$HostPort/health" -UseBasicParsing -TimeoutSec 2
                if ($Resp.StatusCode -ge 200 -and $Resp.StatusCode -lt 300) {
                    $HealthOk = $true
                    break
                }
            } catch {
                Start-Sleep -Seconds 1
            }
        }

        if (-not $HealthOk) {
            & docker logs $ContainerId
            throw "envd health check failed at http://127.0.0.1:$HostPort/health"
        }
        Write-Host "[PASS] envd /health responded OK on 127.0.0.1:$HostPort."
    } finally {
        if (-not [string]::IsNullOrWhiteSpace($ContainerId)) {
            & docker rm -f $ContainerId *> $null
        }
    }
}

if (-not $SkipPush) {
    Write-Host "==> Pushing $FullImage..."
    & docker push $FullImage
    if ($LASTEXITCODE -ne 0) {
        throw "docker push failed. Ensure you have logged in first: docker login $Registry --username=<UIN or TCR user>"
    }
    Write-Host "==> Done! Pushed $FullImage"
} else {
    Write-Host "==> Build complete (-SkipPush): $FullImage"
}
