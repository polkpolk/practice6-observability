[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$OutFile
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$database = 'radkov-docker-practice-db-1'
$mattermost = 'pr4-mattermost-mattermost-1'
$api = 'http://127.0.0.1:9090/api/v1/query'
if (!$env:GRAFANA_PASSWORD) { throw 'Set GRAFANA_PASSWORD for the Grafana API.' }
$token = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("admin:$env:GRAFANA_PASSWORD"))
$headers = @{ Authorization = "Basic $token" }
$results = [ordered]@{}

function Get-Sample([string]$Query) {
    $response = Invoke-RestMethod "$($api)?query=$([Uri]::EscapeDataString($Query))" -NoProxy -TimeoutSec 4
    $sample = $response.data.result
    if ($sample.Count -ne 1) { return $null }
    return [int]$sample[0].value[1]
}

function Get-Notification([string]$State, [DateTimeOffset]$After) {
    $posts = docker exec $mattermost mmctl --local --json post list devops-practice4:ops-alerts | ConvertFrom-Json
    foreach ($post in $posts) {
        $created = [DateTimeOffset]::FromUnixTimeMilliseconds($post.create_at)
        if ($created -lt $After) { continue }
        foreach ($attachment in $post.props.attachments) {
            if ($attachment.title -match "^\[$State(?::[0-9]+)?\].*\bPostgresDown\b") {
                return [ordered]@{ id = $post.id; created = $created.ToString('o'); title = $attachment.title.Trim() }
            }
        }
    }
}

function Save-Result {
    $results | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $OutFile -Encoding utf8
}

$id = docker inspect --format '{{.Id}}' $database
$service = docker inspect --format '{{index .Config.Labels "com.docker.compose.project"}}/{{index .Config.Labels "com.docker.compose.service"}}' $database
$health = docker inspect --format '{{.State.Health.Status}}' $database
if ($service -ne 'radkov-docker-practice/db' -or $health -ne 'healthy' -or (Get-Sample 'pg_up{job="postgres"}') -ne 1) {
    throw 'Expected healthy Practice 2 PostgreSQL and pg_up=1.'
}
$itemsPath = 'http://127.0.0.1:8080/api/items'
$before = Invoke-RestMethod $itemsPath -NoProxy -TimeoutSec 10
$rules = Invoke-RestMethod 'http://127.0.0.1:3000/api/v1/provisioning/alert-rules' -Headers $headers -NoProxy -TimeoutSec 5
if (!($rules | Where-Object uid -eq 'practice6-postgres-down')) { throw 'Grafana rule is missing.' }
$results.started = [DateTimeOffset]::UtcNow.ToString('o')
$results.databaseId = $id
$results.itemsBefore = $before
$results.pgUpBefore = 1
Save-Result
try {
    docker stop --time 15 $database | Out-Null
    $stopped = [DateTimeOffset]::Parse((docker inspect --format '{{.State.FinishedAt}}' $database))
    $results.stopped = $stopped.ToString('o')
    Write-Output "PostgreSQL stopped at $($results.stopped)"
    Save-Result
    $deadline = $stopped.AddSeconds(120)
    do {
        if (!$results.Contains('pgUpDownObserved') -and (Get-Sample 'pg_up{job="postgres"}') -eq 0) {
            $results.pgUpDownObserved = [DateTimeOffset]::UtcNow.ToString('o')
            $results.pgUpDown = 0
            $results.exporterUpDuringOutage = Get-Sample 'up{job="postgres"}'
            Write-Output "Prometheus: pg_up=0, exporter up=$($results.exporterUpDuringOutage)"
            Save-Result
        }
        if (!$results.Contains('grafanaFiringObserved')) {
            $groups = (Invoke-RestMethod 'http://127.0.0.1:3000/api/prometheus/grafana/api/v1/rules' -Headers $headers -NoProxy -TimeoutSec 5).data.groups
            $alert = $groups.rules | Where-Object { $_.name -eq 'PostgresDown' -and $_.state -eq 'firing' }
            if ($alert) {
                $results.grafanaFiringObserved = [DateTimeOffset]::UtcNow.ToString('o')
                $results.grafanaStateDuringOutage = $alert.state
                Write-Output 'Grafana: PostgresDown firing'
                Save-Result
            }
        }
        $firing = Get-Notification 'FIRING' $stopped
        if ($firing) {
            $results.firing = $firing
            $results.deliverySeconds = [Math]::Round(([DateTimeOffset]::Parse($firing.created) - $stopped).TotalSeconds, 3)
            Save-Result
            Write-Output "Mattermost: $($firing.title), delivered after $($results.deliverySeconds) s"
            break
        }
        Start-Sleep -Seconds 2
    } while ([DateTimeOffset]::UtcNow -lt $deadline)
} finally {
    $results.restartStarted = [DateTimeOffset]::UtcNow.ToString('o')
    docker start $database | Out-Null
    Save-Result
}
$deadline = [DateTimeOffset]::UtcNow.AddSeconds(150)
do {
    if (!$results.Contains('healthyObserved') -and (docker inspect --format '{{.State.Health.Status}}' $database) -eq 'healthy') {
        $results.healthyObserved = [DateTimeOffset]::UtcNow.ToString('o')
    }
    if (!$results.Contains('pgUpRecoveredObserved') -and (Get-Sample 'pg_up{job="postgres"}') -eq 1) {
        $results.pgUpRecovered = 1
        $results.pgUpRecoveredObserved = [DateTimeOffset]::UtcNow.ToString('o')
    }
    if (!$results.Contains('resolved')) {
        $resolved = Get-Notification 'RESOLVED' ([DateTimeOffset]::Parse($results.restartStarted))
        if ($resolved) { $results.resolved = $resolved }
    }
    Save-Result
    if ($results.healthyObserved -and $results.pgUpRecoveredObserved -and $results.resolved) { break }
    Start-Sleep -Seconds 2
} while ([DateTimeOffset]::UtcNow -lt $deadline)
$results.itemsAfter = Invoke-RestMethod $itemsPath -NoProxy -TimeoutSec 10
$results.sameContainer = (docker inspect --format '{{.Id}}' $database) -eq $id
$results.sameItems = (ConvertTo-Json -InputObject $before -Compress) -eq (ConvertTo-Json -InputObject $results.itemsAfter -Compress)
Save-Result
if (!$results.firing -or !$results.resolved -or !$results.healthyObserved -or
    $results.deliverySeconds -gt 120 -or $results.pgUpDown -ne 0 -or
    $results.pgUpRecovered -ne 1 -or !$results.sameContainer -or !$results.sameItems) {
    throw 'Incident test incomplete. See the evidence saved in OutFile.'
}
Write-Output "PostgreSQL recovered. $($results.resolved.title). Original application rows match."
