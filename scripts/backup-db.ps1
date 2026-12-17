<#
.SYNOPSIS
    IMS TimescaleDB database backup (Windows PowerShell)
.DESCRIPTION
    Same output as scripts/backup-db.sh: pg_dump writes a gzipped plain-SQL
    dump inside the container (-Z) and docker cp copies the file out. The dump
    never passes through the PowerShell pipeline, which would re-encode it
    (console code page, BOM, CRLF). Role and database come from .env.

    The dump is encrypted at rest with AES-256-CBC + PBKDF2-HMAC-SHA256 (via
    scripts/backup-crypto.js) and a .sha256 checksum is written beside it. The
    plaintext .sql.gz is removed after encryption succeeds. Configure the key
    with BACKUP_ENCRYPTION_KEY, BACKUP_ENCRYPTION_KEY_FILE, or the default
    gitignored secrets/backup-encryption.key file.

    Optional off-site copy:
      BACKUP_OFFSITE_DIR         directory/UNC/mounted remote share to copy into
      BACKUP_OFFSITE_UPLOAD_CMD  shell hook run with BACKUP_FILE and
                                 BACKUP_SHA256_FILE env vars (e.g. rclone/aws)

    Purges encrypted dumps/checksums older than the retention period. Task
    Scheduler friendly: resolves docker explicitly, waits for daemon/container,
    and appends a timestamped log to backups/backup.log so failed runs are visible.
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\backup-db.ps1
#>

[CmdletBinding()]
param (
    [string]$BackupDir = ".\backups",
    [int]$RetentionDays = 30,
    [int]$MaxWaitSeconds = 600,
    [string]$LogFile = ""
)

$ErrorActionPreference = "Stop"

$rootDir = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
Set-Location $rootDir

if (-not $LogFile) {
    $LogFile = Join-Path $BackupDir "backup.log"
}

function Write-Log([string]$Message) {
    $line = "{0} {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message
    Write-Host $line
    try {
        $logDir = Split-Path -Parent $LogFile
        if ($logDir -and -not (Test-Path $logDir)) {
            New-Item -ItemType Directory -Path $logDir -Force | Out-Null
        }
        Add-Content -Path $LogFile -Value $line -Encoding UTF8
    }
    catch {
        Write-Warning "Could not write backup log ${LogFile}: $($_.Exception.Message)"
    }
}

function Get-EnvValue([string]$Key, [string]$Default) {
    if (Test-Path ".env") {
        $line = Get-Content ".env" | Where-Object { $_ -match "^$Key=" } | Select-Object -Last 1
        if ($line) {
            $v = ($line -replace "^$Key=", "").Trim().Trim('"').Trim("'")
            if ($v) { return $v }
        }
    }
    return $Default
}

function Get-Setting([string]$Key, [string]$Default = "") {
    $fromProcess = [Environment]::GetEnvironmentVariable($Key)
    if ($fromProcess) { return $fromProcess }
    return Get-EnvValue $Key $Default
}

function Resolve-Docker {
    if ($env:DOCKER_BIN -and (Test-Path $env:DOCKER_BIN)) {
        return $env:DOCKER_BIN
    }
    $cmd = Get-Command docker -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) {
        return $cmd.Source
    }
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA "Programs\DockerDesktop\resources\bin\docker.exe"),
        "C:\Program Files\Docker\Docker\resources\bin\docker.exe"
    )
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path $candidate)) {
            return $candidate
        }
    }
    throw "docker.exe was not found. Add Docker Desktop's bin directory to PATH or set DOCKER_BIN."
}

$docker = $null
$tmp = $null
$dest = $null
try {
    $docker = Resolve-Docker
    $dbUser = Get-EnvValue "POSTGRES_USER" "ims_admin"
    $dbName = Get-EnvValue "POSTGRES_DB" "ims"
    $container = "ims-timescaledb"

    $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
    if (-not $nodeCmd -or -not $nodeCmd.Source) {
        throw "node was not found on PATH; required for backup encryption/checksums."
    }
    $node = $nodeCmd.Source
    $cryptoScript = Join-Path $rootDir "scripts\backup-crypto.js"

    $allowUnencrypted = ((Get-Setting "BACKUP_ALLOW_UNENCRYPTED" "0") -eq "1")
    if (-not $allowUnencrypted) {
        if (-not $env:BACKUP_ENCRYPTION_KEY) {
            $keyFile = Get-Setting "BACKUP_ENCRYPTION_KEY_FILE" ""
            if (-not $keyFile) {
                $keyFile = Join-Path $rootDir "secrets\backup-encryption.key"
            }
            if (-not (Test-Path $keyFile)) {
                throw "Backup encryption key not configured. Create $keyFile (chmod/ACL owner-only), set BACKUP_ENCRYPTION_KEY_FILE, or set BACKUP_ENCRYPTION_KEY. Set BACKUP_ALLOW_UNENCRYPTED=1 only for an explicit unencrypted emergency backup."
            }
            $env:BACKUP_ENCRYPTION_KEY_FILE = (Resolve-Path $keyFile).Path
        }
    }

    if (-not (Test-Path $BackupDir)) {
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    }

    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $fileName = "ims_backup_${timestamp}.sql.gz"
    $tmp = "/tmp/$fileName"
    $dest = Join-Path $BackupDir $fileName

    Write-Log "Starting backup of database '$dbName' using docker at $docker"
    $deadline = (Get-Date).AddSeconds($MaxWaitSeconds)
    $containerReady = $false

    while ((Get-Date) -lt $deadline) {
        $running = & $docker ps -q --filter "name=^${container}$" --filter "status=running" 2>$null
        if ($LASTEXITCODE -eq 0 -and $running) {
            & $docker exec $container pg_isready -U $dbUser -d $dbName 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $containerReady = $true
                break
            }
        }
        $remaining = [math]::Max(0, [int](($deadline - (Get-Date)).TotalSeconds))
        Write-Log "Waiting for $container to become ready ($remaining seconds remaining)"
        Start-Sleep -Seconds 10
    }

    if (-not $containerReady) {
        throw "$container did not become ready within $MaxWaitSeconds seconds. Aborting backup."
    }

    Write-Log "Backing up $dbName to $dest"
    & $docker exec $container pg_dump -U $dbUser -d $dbName -Z 6 -f $tmp
    if ($LASTEXITCODE -ne 0) { throw "pg_dump failed (exit $LASTEXITCODE)" }

    & $docker cp "${container}:${tmp}" $dest
    if ($LASTEXITCODE -ne 0) { throw "docker cp failed (exit $LASTEXITCODE)" }

    & $docker exec $container rm -f $tmp 2>$null | Out-Null
    $tmp = $null

    if (-not (Test-Path $dest)) { throw "Backup file $dest was not created." }
    $length = (Get-Item $dest).Length
    if ($length -le 0) { throw "Backup file $dest is empty." }

    # gzip magic bytes 1F 8B
    $fs = [System.IO.File]::OpenRead((Resolve-Path $dest))
    try { $b0 = $fs.ReadByte(); $b1 = $fs.ReadByte() } finally { $fs.Dispose() }
    if ($b0 -ne 0x1F -or $b1 -ne 0x8B) {
        Remove-Item $dest -Force -ErrorAction SilentlyContinue
        throw "$dest is not a gzip file. Backup failed."
    }

    $finalDest = $dest
    if (-not $allowUnencrypted) {
        $encDest = "$dest.enc"
        & $node $cryptoScript encrypt $dest $encDest
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $encDest)) {
            Remove-Item $encDest -Force -ErrorAction SilentlyContinue
            throw "Backup encryption failed (exit $LASTEXITCODE)"
        }
        $encLength = (Get-Item $encDest).Length
        if ($encLength -le 0) {
            Remove-Item $encDest -Force -ErrorAction SilentlyContinue
            throw "Encrypted backup $encDest is empty."
        }
        Remove-Item $dest -Force
        $finalDest = $encDest
        Write-Log "Encrypted backup: $finalDest ($('{0:N2} MB' -f ($encLength / 1MB)))"
    }
    else {
        Write-Log "WARNING: BACKUP_ALLOW_UNENCRYPTED=1 -- backup left unencrypted at $finalDest"
    }

    $hash = (& $node $cryptoScript sha256 $finalDest | Select-Object -Last 1)
    if (-not $hash) { throw "Could not compute SHA-256 for $finalDest" }
    $hash = $hash.Trim()
    $shaDest = "$finalDest.sha256"
    Set-Content -Path $shaDest -Value ("{0}  {1}" -f $hash, (Split-Path -Leaf $finalDest)) -Encoding ASCII
    Write-Log "Checksum $shaDest ($hash)"

    $finalLength = (Get-Item $finalDest).Length
    Write-Log "Backup complete: $finalDest ($('{0:N2} MB' -f ($finalLength / 1MB)))"

    $offsiteDone = $false
    $offsiteDir = Get-Setting "BACKUP_OFFSITE_DIR" ""
    if ($offsiteDir) {
        if (-not (Test-Path $offsiteDir)) {
            New-Item -ItemType Directory -Path $offsiteDir -Force | Out-Null
        }
        $offsiteFile = Join-Path $offsiteDir (Split-Path -Leaf $finalDest)
        $offsiteSha = "$offsiteFile.sha256"
        Copy-Item -Path $finalDest -Destination $offsiteFile -Force
        Copy-Item -Path $shaDest -Destination $offsiteSha -Force
        $offsiteHash = (& $node $cryptoScript sha256 $offsiteFile | Select-Object -Last 1).Trim()
        if ($offsiteHash -ne $hash) {
            Remove-Item $offsiteFile -Force -ErrorAction SilentlyContinue
            Remove-Item $offsiteSha -Force -ErrorAction SilentlyContinue
            throw "Off-site copy checksum mismatch for $offsiteFile"
        }
        Write-Log "Off-site copy verified: $offsiteFile"
        $offsiteDone = $true
    }

    $uploadCmd = Get-Setting "BACKUP_OFFSITE_UPLOAD_CMD" ""
    if ($uploadCmd) {
        $env:BACKUP_FILE = $finalDest
        $env:BACKUP_SHA256_FILE = $shaDest
        & $env:ComSpec /d /s /c $uploadCmd
        if ($LASTEXITCODE -ne 0) {
            throw "Off-site upload command failed (exit $LASTEXITCODE)"
        }
        Write-Log "Off-site upload command completed"
        $offsiteDone = $true
    }

    if (-not $offsiteDone) {
        Write-Log "WARN: no off-site target configured (BACKUP_OFFSITE_DIR or BACKUP_OFFSITE_UPLOAD_CMD); encrypted backup is local only"
    }

    $cutoff = (Get-Date).AddDays(-$RetentionDays)
    Get-ChildItem -Path $BackupDir -Filter "ims_backup_*" |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        ForEach-Object {
            Write-Log "Removing expired backup: $($_.Name)"
            Remove-Item $_.FullName -Force
        }

    exit 0
}
catch {
    Write-Log "ERROR: $($_.Exception.Message)"
    exit 1
}
finally {
    if ($docker -and $tmp) {
        & $docker exec ims-timescaledb rm -f $tmp 2>$null | Out-Null
    }
    Remove-Item Env:BACKUP_FILE -ErrorAction SilentlyContinue
    Remove-Item Env:BACKUP_SHA256_FILE -ErrorAction SilentlyContinue
}
