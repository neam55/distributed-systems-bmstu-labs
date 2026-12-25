param(
    [Parameter(Mandatory)]
    [string] $Context
)

$ErrorActionPreference = 'Stop'
$kubectlTarget = @('--context', $Context, '--namespace', 'lab04')
$rbacPath = Join-Path $PSScriptRoot '../deploy/ci-rbac.yaml'

function Get-LabSecret([string] $Name) {
    $result = & kubectl @kubectlTarget get secret $Name --ignore-not-found -o json
    if ($LASTEXITCODE -ne 0) { throw "Could not read Secret $Name" }
    if ($result) { $result | ConvertFrom-Json }
}

function New-LabSecret([string] $Name, [hashtable] $Values) {
    @{
        apiVersion = 'v1'
        kind = 'Secret'
        metadata = @{ name = $Name; namespace = 'lab04' }
        type = 'Opaque'
        stringData = $Values
    } | ConvertTo-Json -Depth 4 -Compress | & kubectl @kubectlTarget create -f -
    if ($LASTEXITCODE -ne 0) { throw "Could not create Secret $Name" }
}

function Read-LabSecretValue($Secret, [string] $Key) {
    $encoded = $Secret.data.$Key
    if (-not $encoded) { throw "Secret $($Secret.metadata.name) is missing $Key" }
    [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($encoded))
}

& kubectl @kubectlTarget get namespace lab04 -o name
if ($LASTEXITCODE -ne 0) { throw 'Create the lab04 namespace before bootstrapping' }

$bootstrap = Get-LabSecret postgres-bootstrap
if (-not $bootstrap) {
    New-LabSecret postgres-bootstrap @{
        POSTGRES_PASSWORD = [guid]::NewGuid().ToString('N')
        RESERVATION_DB_PASSWORD = [guid]::NewGuid().ToString('N')
        PAYMENT_DB_PASSWORD = [guid]::NewGuid().ToString('N')
        LOYALTY_DB_PASSWORD = [guid]::NewGuid().ToString('N')
    }
    $bootstrap = Get-LabSecret postgres-bootstrap
}
[void] (Read-LabSecretValue $bootstrap POSTGRES_PASSWORD)

$databases = @{ reservation = 'reservations'; payment = 'payments'; loyalty = 'loyalties' }
foreach ($service in $databases.Keys) {
    $secretName = "$service-db"
    $key = "$($service.ToUpperInvariant())_DB_PASSWORD"
    $password = [Uri]::EscapeDataString((Read-LabSecretValue $bootstrap $key))
    $url = 'postgresql+asyncpg://{0}_app:{1}@postgres:5432/{2}' -f $service, $password, $databases[$service]
    $secret = Get-LabSecret $secretName
    if (-not $secret) {
        New-LabSecret $secretName @{ DATABASE_URL = $url }
    } elseif ((Read-LabSecretValue $secret DATABASE_URL) -cne $url) {
        throw "Secret $secretName does not match postgres-bootstrap"
    }
}

& kubectl @kubectlTarget apply -f $rbacPath
if ($LASTEXITCODE -ne 0) { throw 'Could not configure the lab04-deployer service account' }
