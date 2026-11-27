[CmdletBinding()]
param(
    [string]$Dockerfile = 'Dockerfile',
    [string]$BuildContext = '.'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$requiredVariables = @('APP_NAME', 'ECR_ACCOUNT_ID', 'ECR_REGION', 'ECR_REPOSITORY')
foreach ($name in $requiredVariables) {
    $value = [Environment]::GetEnvironmentVariable($name)
    if ([string]::IsNullOrWhiteSpace($value)) {
        throw "Environment variable $name is required. Set it before running this script."
    }
}

if ($env:APP_NAME -notmatch '^[a-z0-9][a-z0-9._-]*$') {
    throw 'APP_NAME must be lowercase and contain only a-z, 0-9, dot, underscore, or hyphen.'
}
if ($env:ECR_ACCOUNT_ID -notmatch '^\d{12}$') {
    throw 'ECR_ACCOUNT_ID must be a 12-digit AWS account ID.'
}

# In GitLab, use the same pipeline identifiers as the Bash implementation.
# Locally, derive a commit identifier from Git and add a UTC timestamp so an
# immutable ECR tag is unique for each local build attempt.
$commitSha = $env:CI_COMMIT_SHA
if ([string]::IsNullOrWhiteSpace($commitSha)) {
    $gitOutput = & git rev-parse HEAD 2>$null
    $gitExitCode = $LASTEXITCODE
    $commitSha = [string]($gitOutput | Select-Object -First 1)
    if ($gitExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($commitSha)) {
        throw 'CI_COMMIT_SHA is not set and the current directory is not a Git repository.'
    }
    $commitSha = $commitSha.Trim()
}

$pipelineIid = $env:CI_PIPELINE_IID
if ([string]::IsNullOrWhiteSpace($pipelineIid)) {
    $pipelineIid = (Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss')
}

$commitPart = $commitSha.Substring(0, [Math]::Min(12, $commitSha.Length))
$imageTag = "$($env:APP_NAME)-$commitPart-$pipelineIid"
if (-not [string]::IsNullOrWhiteSpace($env:CI_JOB_ID)) {
    # A retried GitLab job keeps the same commit and pipeline IID. The job ID is
    # unique per execution, so the tag cannot collide with an image an immutable
    # ECR repository has already accepted. Matches the Bash implementation.
    $imageTag = "$imageTag-$($env:CI_JOB_ID)"
}
if ($imageTag.Length -gt 128) {
    throw "Generated ECR image tag is longer than 128 characters: $imageTag"
}

$ecrRegistry = "$($env:ECR_ACCOUNT_ID).dkr.ecr.$($env:ECR_REGION).amazonaws.com"
$imageUri = "$ecrRegistry/$($env:ECR_REPOSITORY):$imageTag"

Write-Host "Authenticating to ECR registry $ecrRegistry"
$password = & aws ecr get-login-password --region $env:ECR_REGION 2>&1
$awsExitCode = $LASTEXITCODE
if ($awsExitCode -ne 0) {
    throw "Unable to obtain ECR login password: $($password -join [Environment]::NewLine)"
}

$password | & docker login --username AWS --password-stdin $ecrRegistry
$dockerExitCode = $LASTEXITCODE
if ($dockerExitCode -ne 0) {
    throw "Docker login failed with exit code $dockerExitCode."
}

$dockerfilePath = (Resolve-Path $Dockerfile).Path
$contextPath = (Resolve-Path $BuildContext).Path

Write-Host "Building image: $imageUri"
& docker build --pull --file $dockerfilePath --tag $imageUri $contextPath
if ($LASTEXITCODE -ne 0) {
    throw "Docker build failed with exit code $LASTEXITCODE."
}

Write-Host "Pushing image: $imageUri"
& docker push $imageUri
if ($LASTEXITCODE -ne 0) {
    throw "Docker push failed with exit code $LASTEXITCODE."
}

$dotenvContent = "IMAGE_TAG=$imageTag`nIMAGE_URI=$imageUri`n"
$dotenvPath = Join-Path (Get-Location) 'build.env'
[System.IO.File]::WriteAllText($dotenvPath, $dotenvContent, [System.Text.UTF8Encoding]::new($false))

$env:IMAGE_TAG = $imageTag
$env:IMAGE_URI = $imageUri
Write-Host "Pushed image: $imageUri"
Write-Host "Wrote dotenv values to: $dotenvPath"
