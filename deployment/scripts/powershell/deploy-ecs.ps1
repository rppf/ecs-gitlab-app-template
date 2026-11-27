[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('dev', 'prod')]
    [string]$Environment,

    [Parameter(Mandatory = $true)]
    [string]$ServiceKey,

    [Parameter(Mandatory = $true)]
    [string]$ImageUri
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

$requiredValues = [ordered]@{
    account_id                  = $config.account_id
    aws_region                  = $config.aws_region
    cluster                     = $config.cluster
    service                     = $serviceConfig.service
    task_definition             = $serviceConfig.task_definition
    task_family                 = $serviceConfig.task_family
    container_name              = $serviceConfig.container_name
    task_execution_role_arn     = $serviceConfig.task_execution_role_arn
    task_role_arn               = $serviceConfig.task_role_arn
}
foreach ($entry in $requiredValues.GetEnumerator()) {
    if ([string]::IsNullOrWhiteSpace([string]$entry.Value) -or [string]$entry.Value -match '<[^>]+>') {
        throw "Config value '$($entry.Key)' is empty or still contains a placeholder. Update $configPath."
    }
}
if ($ImageUri -notmatch '^\d{12}\.dkr\.ecr\.[a-z0-9-]+\.amazonaws\.com/.+:.+$') {
    throw "Image URI does not look like an ECR image URI: $ImageUri"
}

$taskFile = Join-Path $repoRoot $serviceConfig.task_definition
if (-not (Test-Path -LiteralPath $taskFile -PathType Leaf)) {
    throw "Task definition template not found: $taskFile"
}

$env:AWS_DEFAULT_REGION = $config.aws_region
$env:AWS_REGION = $config.aws_region

$caller = (Invoke-AwsCli -AwsArguments @('sts', 'get-caller-identity', '--output', 'json')) | ConvertFrom-Json
if ($caller.Account -ne [string]$config.account_id) {
    throw "AWS credentials are for account $($caller.Account), but $Environment config expects $($config.account_id)."
}

Write-Host "Environment: $Environment"
Write-Host "Cluster: $($config.cluster)"
Write-Host "Service: $($serviceConfig.service)"
Write-Host "Image: $ImageUri"

$serviceInfo = (Invoke-AwsCli -AwsArguments @(
    'ecs', 'describe-services',
    '--cluster', [string]$config.cluster,
    '--services', [string]$serviceConfig.service,
    '--output', 'json'
)) | ConvertFrom-Json

if (@($serviceInfo.failures).Count -gt 0 -or @($serviceInfo.services).Count -ne 1) {
    throw "ECS service lookup failed: $($serviceInfo.failures | ConvertTo-Json -Compress)"
}
$service = $serviceInfo.services[0]
$controller = $service.deploymentController.type
$strategyProperty = $service.deploymentConfiguration.PSObject.Properties['strategy']
$strategy = if ($null -ne $strategyProperty -and $strategyProperty.Value) { [string]$strategyProperty.Value } else { 'ROLLING' }
if ($controller -ne 'ECS' -or $strategy -ne 'ROLLING') {
    throw "Unsupported deployment model: controller=$controller, strategy=$strategy. Expected ECS/ROLLING."
}

$previousTaskDefinition = [string]$service.taskDefinition
if ([string]::IsNullOrWhiteSpace($previousTaskDefinition)) {
    throw 'Could not determine the current task-definition revision.'
}
Write-Host "Previous task definition: $previousTaskDefinition"

# Load the checked-in template, inject only the selected application image,
# and set the environment-specific task/execution role ARNs.
# Check the raw template text: ConvertTo-Json escapes angle brackets as unicode
# escape sequences, so a placeholder would be invisible in the rendered JSON.
$taskTemplateJson = Get-Content -LiteralPath $taskFile -Raw
$unresolved = [regex]::Matches($taskTemplateJson, '<[A-Z_]+>') |
    ForEach-Object { $_.Value } | Select-Object -Unique
if ($unresolved) {
    throw "Task definition template $taskFile still contains unresolved placeholders: $($unresolved -join ', ')"
}
$taskDefinition = $taskTemplateJson | ConvertFrom-Json
$taskDefinition.family = [string]$serviceConfig.task_family
$taskDefinition.executionRoleArn = [string]$serviceConfig.task_execution_role_arn
$taskDefinition.taskRoleArn = [string]$serviceConfig.task_role_arn

$containerMatches = @($taskDefinition.containerDefinitions | Where-Object { $_.name -eq $serviceConfig.container_name })
if ($containerMatches.Count -ne 1) {
    throw "Expected exactly one container named '$($serviceConfig.container_name)' in $taskFile; found $($containerMatches.Count)."
}
$appContainer = $containerMatches[0]
$appContainer.image = $ImageUri

# CloudWatch Logs must follow the environment region, not a hardcoded template value.
$logConfiguration = $appContainer.PSObject.Properties['logConfiguration']
if ($null -ne $logConfiguration) {
    $logDriver = $logConfiguration.Value.PSObject.Properties['logDriver']
    if ($null -ne $logDriver -and $logDriver.Value -eq 'awslogs') {
        $logConfiguration.Value.options |
            Add-Member -MemberType NoteProperty -Name 'awslogs-region' -Value ([string]$config.aws_region) -Force
    }
}

# Remove any response-only fields if an exported describe-task-definition
# response was used as the template.
foreach ($propertyName in @(
    'taskDefinitionArn', 'revision', 'status', 'requiresAttributes',
    'compatibilities', 'registeredAt', 'registeredBy', 'deregisteredAt'
)) {
    [void]$taskDefinition.PSObject.Properties.Remove($propertyName)
}

$renderedJson = $taskDefinition | ConvertTo-Json -Depth 100 -Compress

# Pass the document as a file: inline JSON is limited by the Windows command-line
# length and breaks on large task definitions with many secrets or sidecars.
$renderedPath = [System.IO.Path]::GetTempFileName()
try {
    [System.IO.File]::WriteAllText($renderedPath, $renderedJson, [System.Text.UTF8Encoding]::new($false))
    $renderedUri = 'file://' + ($renderedPath -replace '\\', '/')
    $newTaskDefinition = (Invoke-AwsCli -AwsArguments @(
        'ecs', 'register-task-definition',
        '--cli-input-json', $renderedUri,
        '--output', 'json'
    )) | ConvertFrom-Json
}
finally {
    Remove-Item -LiteralPath $renderedPath -ErrorAction SilentlyContinue
}
$newTaskDefinitionArn = [string]$newTaskDefinition.taskDefinition.taskDefinitionArn
if ([string]::IsNullOrWhiteSpace($newTaskDefinitionArn)) {
    throw 'ECS did not return a registered task-definition ARN.'
}
Write-Host "Registered task definition: $newTaskDefinitionArn"

$null = Invoke-AwsCli -AwsArguments @(
    'ecs', 'update-service',
    '--cluster', [string]$config.cluster,
    '--service', [string]$serviceConfig.service,
    '--task-definition', $newTaskDefinitionArn,
    '--output', 'json'
)

$deploymentSucceeded = $false
try {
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
    $deploymentSucceeded = ($activeTaskDefinition -eq $newTaskDefinitionArn)
}
catch {
    Write-Warning "ECS did not reach the expected stable state: $($_.Exception.Message)"
}

if ($deploymentSucceeded) {
    $result = @(
        "ENVIRONMENT=$Environment",
        "SERVICE_KEY=$ServiceKey",
        "PREVIOUS_TASK_DEFINITION=$previousTaskDefinition",
        "DEPLOYED_TASK_DEFINITION=$newTaskDefinitionArn",
        "IMAGE_URI=$ImageUri"
    ) -join "`n"
    $resultPath = Join-Path $repoRoot 'deployment-result.env'
    [System.IO.File]::WriteAllText($resultPath, "$result`n", [System.Text.UTF8Encoding]::new($false))
    Write-Host "Deployment succeeded: $newTaskDefinitionArn"
    return
}

Write-Warning "Deployment failed or rolled back unexpectedly. Attempting explicit rollback to $previousTaskDefinition."
try {
    $null = Invoke-AwsCli -AwsArguments @(
        'ecs', 'update-service',
        '--cluster', [string]$config.cluster,
        '--service', [string]$serviceConfig.service,
        '--task-definition', $previousTaskDefinition,
        '--output', 'json'
    )
    $null = Invoke-AwsCli -AwsArguments @(
        'ecs', 'wait', 'services-stable',
        '--cluster', [string]$config.cluster,
        '--services', [string]$serviceConfig.service
    )
    $rollbackService = (Invoke-AwsCli -AwsArguments @(
        'ecs', 'describe-services',
        '--cluster', [string]$config.cluster,
        '--services', [string]$serviceConfig.service,
        '--output', 'json'
    )) | ConvertFrom-Json

    $rollbackTaskDefinition = [string]$rollbackService.services[0].taskDefinition
    if ($rollbackTaskDefinition -ne $previousTaskDefinition) {
        throw "Service stabilized on unexpected task definition $rollbackTaskDefinition."
    }
    Write-Host 'Previous task definition restored.'
}
catch {
    Write-Error "CRITICAL: Explicit rollback could not be verified: $($_.Exception.Message)"
}

throw 'Deployment failed. Review ECS service events and deployment status.'
