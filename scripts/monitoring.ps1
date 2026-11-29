[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('PromConfig','PromRules','ComposeConfig','Deploy','PromVerify','GrafanaVerify','Stop')]
    [string]$Action
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = Split-Path -Parent $PSScriptRoot
$config = Join-Path $root 'monitoring/docker-compose.monitoring.yml'
$prometheus = Join-Path $root 'monitoring/prometheus'
$compose = @('compose', '-p', 'practice6-monitoring', '-f', $config)
$promtool = @('run', '--rm', '--entrypoint', '/bin/promtool', '--mount',
    "type=bind,source=$prometheus,target=/etc/prometheus,readonly", 'prom/prometheus:v2.53.0')
$prom = 'http://127.0.0.1:9090'
$grafana = 'http://127.0.0.1:3000'

switch ($Action) {
    'PromConfig' { docker @promtool check config /etc/prometheus/prometheus.yml }
    'PromRules' {
        $files = @(Get-ChildItem -LiteralPath "$prometheus/alerts" -Filter '*.yml' -File)
        if (!$files.Count) { throw 'No Prometheus rule files found.' }
        $paths = @($files | ForEach-Object { "/etc/prometheus/alerts/$($_.Name)" })
        docker @promtool check rules @paths
    }
    'ComposeConfig' {
        docker @compose config -q
        Write-Output 'Docker Compose config: valid'
    }
    'Deploy' { docker @compose up -d --remove-orphans }
    'Stop' { docker @compose stop }
    'PromVerify' {
        $jobs = @('cadvisor', 'node', 'postgres', 'prometheus')
        $deadline = [DateTime]::UtcNow.AddSeconds(150)
        do {
            try {
                $targets = @((Invoke-RestMethod "$prom/api/v1/targets" -NoProxy -TimeoutSec 5).data.activeTargets)
                $actual = @($targets | ForEach-Object { $_.labels.job } | Sort-Object)
                $pg = @((Invoke-RestMethod "$prom/api/v1/query?query=pg_up" -NoProxy -TimeoutSec 5).data.result)
                if ($actual.Count -eq $jobs.Count -and !(Compare-Object $jobs $actual) -and
                    !($targets | Where-Object health -ne 'up') -and
                    $pg.Count -eq 1 -and $pg[0].metric.job -eq 'postgres' -and $pg[0].value[1] -eq '1') {
                    $targets | ForEach-Object { '{0} {1} {2}' -f $_.labels.job, $_.health, $_.scrapeUrl }
                    Write-Output 'pg_up{job="postgres"} = 1'
                    return
                }
            } catch { Write-Verbose 'Waiting for Prometheus HTTP API.' }
            Start-Sleep -Seconds 5
        } while ([DateTime]::UtcNow -lt $deadline)
        throw "Expected exactly the jobs $($jobs -join ', ') with health=up and pg_up=1."
    }
    'GrafanaVerify' {
        if (!$env:GRAFANA_PASSWORD) { throw 'Set GRAFANA_PASSWORD.' }
        $token = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("admin:$env:GRAFANA_PASSWORD"))
        $headers = @{ Authorization = "Basic $token" }
        $deadline = [DateTime]::UtcNow.AddSeconds(120)
        $expected = @('practice6-containers', 'practice6-node', 'practice6-postgres')
        do {
            try {
                $health = Invoke-RestMethod "$grafana/api/health" -NoProxy -TimeoutSec 5
                $sources = Invoke-RestMethod "$grafana/api/datasources" -Headers $headers -NoProxy -TimeoutSec 5
                $boards = Invoke-RestMethod "$grafana/api/search?type=dash-db" -Headers $headers -NoProxy -TimeoutSec 5
                $rules = Invoke-RestMethod "$grafana/api/v1/provisioning/alert-rules" -Headers $headers -NoProxy -TimeoutSec 5
                $uids = @($boards.uid | Sort-Object)
                if ($health.database -eq 'ok' -and $sources.Count -eq 1 -and
                    $sources[0].uid -eq 'practice6-prometheus' -and $sources[0].isDefault -and
                    $sources[0].url -eq 'http://prometheus:9090' -and $boards.Count -eq $expected.Count -and
                    !(Compare-Object $expected $uids) -and $rules.Count -eq 2 -and
                    !(Compare-Object @('practice6-target-down','practice6-postgres-down') $rules.uid)) {
                    Write-Output "Grafana $($health.version), database=$($health.database)"
                    Write-Output "Data source: $($sources[0].uid)"
                    $boards | ForEach-Object { "Dashboard: $($_.uid) / $($_.title)" }
                    $rules | ForEach-Object { "Alert rule: $($_.uid)" }
                    return
                }
            } catch { Write-Verbose 'Waiting for Grafana provisioning and HTTP API.' }
            Start-Sleep -Seconds 5
        } while ([DateTime]::UtcNow -lt $deadline)
        throw 'Grafana health, data source, dashboard or alert-rule verification failed.'
    }
}
