[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('dev', 'prod')]
    [string]$Environment,

    [Parameter(Mandatory = $true)]
    [string]$ServiceKey,

    [Parameter(Mandatory = $true)]
    [string]$TaskDefinitionArn
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-AwsCli {
    param([Parameter(Mandatory = $true)][string[]]$AwsArguments)
    # Keep stderr out of the returned payload: JSON responses are parsed by the
    # caller, and a single AWS CLI warning line would break ConvertFrom-Json.
    $stderrFile = [System.IO.Path]::GetTempFileName()
    try {
        $output = & aws @AwsArguments 2>$stderrFile
        $exitCode = $LASTEXITCODE
        if ($exitCode -ne 0) {
            $stderr = Get-Content -LiteralPath $stderrFile -Raw -ErrorAction SilentlyContinue
            throw "AWS CLI command failed (exit code $exitCode): aws $($AwsArguments -join ' ')`n$stderr"
        }
        return ($output -join [Environment]::NewLine)
    }
    finally {
        Remove-Item -LiteralPath $stderrFile -ErrorAction SilentlyContinue
    }
}

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$configPath = Join-Path $repoRoot "deployment\config\$Environment.json"
if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
    throw "Environment config not found: $configPath"
}
$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
$serviceProperty = $config.services.PSObject.Properties[$ServiceKey]
if ($null -eq $serviceProperty) {
    throw "Unknown service key '$ServiceKey' in $configPath"
}
$serviceConfig = $serviceProperty.Value

if ([string]$config.account_id -match '<[^>]+>' -or
    [string]$serviceConfig.service -match '<[^>]+>' -or
    [string]$config.cluster -match '<[^>]+>') {
    throw "Replace placeholder values in $configPath before running rollback."
}

$taskDefinitionPattern = '^arn:aws(?:-[a-z0-9-]+)?:ecs:[^:]+:\d{12}:task-definition/.+:\d+$'
if ($TaskDefinitionArn -notmatch $taskDefinitionPattern) {
    throw "TaskDefinitionArn does not look like a full ECS task-definition ARN: $TaskDefinitionArn"
}

$env:AWS_DEFAULT_REGION = $config.aws_region
$env:AWS_REGION = $config.aws_region
$caller = (Invoke-AwsCli -AwsArguments @('sts', 'get-caller-identity', '--output', 'json')) | ConvertFrom-Json
if ($caller.Account -ne [string]$config.account_id) {
    throw "AWS credentials are for account $($caller.Account), but $Environment config expects $($config.account_id)."
}

$targetTaskDefinition = (Invoke-AwsCli -AwsArguments @(
    'ecs', 'describe-task-definition',
    '--task-definition', $TaskDefinitionArn,
    '--output', 'json'
)) | ConvertFrom-Json
if ($targetTaskDefinition.taskDefinition.family -ne $serviceConfig.task_family) {
    throw "Task-definition family '$($targetTaskDefinition.taskDefinition.family)' does not match configured family '$($serviceConfig.task_family)'."
}

Write-Warning "You are about to roll back $Environment/$ServiceKey to $TaskDefinitionArn"
$confirmation = Read-Host 'Type ROLLBACK to continue'
if ($confirmation -cne 'ROLLBACK') {
    Write-Host 'Rollback cancelled.'
    return
}

$null = Invoke-AwsCli -AwsArguments @(
    'ecs', 'update-service',
    '--cluster', [string]$config.cluster,
    '--service', [string]$serviceConfig.service,
    '--task-definition', $TaskDefinitionArn,
    '--output', 'json'
)
$null = Invoke-AwsCli -AwsArguments @(
    'ecs', 'wait', 'services-stable',
    '--cluster', [string]$config.cluster,
    '--services', [string]$serviceConfig.service
)

$activeService = (Invoke-AwsCli -AwsArguments @(
    'ecs', 'describe-services',
    '--cluster', [string]$config.cluster,
    '--services', [string]$serviceConfig.service,
    '--output', 'json'
)) | ConvertFrom-Json
$activeTaskDefinition = [string]$activeService.services[0].taskDefinition
if ($activeTaskDefinition -ne $TaskDefinitionArn) {
    throw "Rollback verification failed. Active task definition: $activeTaskDefinition"
}

Write-Host "Rollback successful: $activeTaskDefinition"
