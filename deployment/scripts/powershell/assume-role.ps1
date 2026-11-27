[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$RoleArn,

    [string]$SessionName
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($SessionName)) {
    if ($env:CI_PIPELINE_ID) {
        $projectId = if ($env:CI_PROJECT_ID) { $env:CI_PROJECT_ID } else { 'project' }
        $SessionName = "gitlab-$projectId-$($env:CI_PIPELINE_ID)"
    }
    else {
        $safeUser = ($env:USERNAME -replace '[^A-Za-z0-9+=,.@_-]', '-')
        $SessionName = "windows-$safeUser"
    }
}

if ($SessionName.Length -gt 64) {
    $SessionName = $SessionName.Substring(0, 64)
}

Write-Host "Assuming role: $RoleArn"

if (-not [string]::IsNullOrWhiteSpace($env:AWS_ID_TOKEN)) {
    # GitLab job: use the OIDC token issued to this job.
    $rawCredentials = & aws sts assume-role-with-web-identity `
        --role-arn $RoleArn `
        --role-session-name $SessionName `
        --web-identity-token $env:AWS_ID_TOKEN `
        --duration-seconds 3600 `
        --output json 2>&1
}
else {
    # Windows workstation: use the current AWS CLI profile/SSO session as
    # the source identity. The target role must explicitly trust that identity.
    $rawCredentials = & aws sts assume-role `
        --role-arn $RoleArn `
        --role-session-name $SessionName `
        --duration-seconds 3600 `
        --output json 2>&1
}

$awsExitCode = $LASTEXITCODE
if ($awsExitCode -ne 0) {
    throw "AWS role assumption failed (exit code $awsExitCode): $($rawCredentials -join [Environment]::NewLine)"
}

$assumeResult = ($rawCredentials -join [Environment]::NewLine) | ConvertFrom-Json
$credentials = $assumeResult.Credentials
if (-not $credentials.AccessKeyId -or -not $credentials.SecretAccessKey -or -not $credentials.SessionToken) {
    throw 'AWS STS did not return a complete set of temporary credentials.'
}

# Dot-source this script so these process-scoped variables remain in the
# caller's PowerShell session for subsequent AWS CLI commands.
$env:AWS_ACCESS_KEY_ID = $credentials.AccessKeyId
$env:AWS_SECRET_ACCESS_KEY = $credentials.SecretAccessKey
$env:AWS_SESSION_TOKEN = $credentials.SessionToken
Remove-Item Env:AWS_PROFILE -ErrorAction SilentlyContinue

$identity = & aws sts get-caller-identity --output json 2>&1
$identityExitCode = $LASTEXITCODE
if ($identityExitCode -ne 0) {
    throw "Could not verify assumed AWS identity: $($identity -join [Environment]::NewLine)"
}

$identity | ConvertFrom-Json | Select-Object Account, Arn, UserId | Format-List
