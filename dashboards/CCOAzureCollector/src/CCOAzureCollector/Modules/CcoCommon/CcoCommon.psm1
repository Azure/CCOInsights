# CCO Azure collector: shared helpers.
#
# The collector makes the same Azure Resource Manager GET calls the CCO dashboards make, and saves each
# answer as a JSON blob. The dashboards then read those blobs instead of calling Azure, which is what lets
# them refresh in the Power BI service (the service cannot sign in to management.azure.com by itself).
#
# Blob name ("cache key") for an ARM call = lower-case path without the leading "/", "@", the api-version,
# ".json". Example:
#   https://management.azure.com/subscriptions/X/resources?api-version=2019-05-01
#   -> subscriptions/x/resources@2019-05-01.json
# The dashboard's WebAz function builds the same name from the URL it would have called, so the
# dashboard queries themselves do not change. Keep Get-CcoKey and WebAz in step.

$script:Container = 'cco'
$script:Arm = 'https://management.azure.com'

function Get-CcoKey {
    param([Parameter(Mandatory)][string]$Url)
    $u = [Uri]$Url
    $apiVersion = ''
    foreach ($pair in $u.Query.TrimStart('?').Split('&', [StringSplitOptions]::RemoveEmptyEntries)) {
        $kv = $pair.Split('=', 2)
        if ($kv[0] -eq 'api-version') { $apiVersion = [Uri]::UnescapeDataString($kv[1]) }
    }
    return ($u.AbsolutePath.TrimStart('/').ToLowerInvariant() + '@' + $apiVersion + '.json')
}

function Get-CcoStorageContext {
    if (-not $script:Context) {
        $script:Context = New-AzStorageContext -StorageAccountName $env:CcoStorageAccount -UseConnectedAccount
    }
    return $script:Context
}

function Save-CcoBlob {
    # Writes $Json to blob $Key in the cco container.
    param([Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)][string]$Json)
    if ($env:CcoLocalFolder) {
        # Local test run: write to a folder instead of the storage account.
        $path = Join-Path $env:CcoLocalFolder $Key
        New-Item -ItemType Directory -Force -Path (Split-Path $path) | Out-Null
        [IO.File]::WriteAllText($path, $Json, [Text.UTF8Encoding]::new($false))
        return
    }
    $tmp = [IO.Path]::GetTempFileName()
    try {
        [IO.File]::WriteAllText($tmp, $Json, [Text.UTF8Encoding]::new($false))
        Set-AzStorageBlobContent -File $tmp -Container $script:Container -Blob $Key -Context (Get-CcoStorageContext) `
            -Properties @{ ContentType = 'application/json' } -Force | Out-Null
    }
    finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}

function Invoke-CcoGet {
    # GET with retries on throttling. Returns the parsed body, or $null on 4xx (no access, not found,
    # retired API): the dashboards already drop failed calls, so a missing blob means the same thing.
    param([Parameter(Mandatory)][string]$Url)
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        $r = Invoke-AzRestMethod -Method GET -Uri $Url
        if ($r.StatusCode -eq 200) { return ($r.Content | ConvertFrom-Json -Depth 100) }
        if ($r.StatusCode -eq 429 -or $r.StatusCode -ge 500) {
            $wait = [int]($r.Headers.RetryAfter.Delta.TotalSeconds)
            if ($wait -le 0) { $wait = 5 * $attempt }
            Start-Sleep -Seconds $wait
            continue
        }
        Write-Warning "GET $Url -> $($r.StatusCode)"
        return $null
    }
    Write-Warning "GET $Url -> gave up after retries"
    return $null
}

function Save-CcoArm {
    # Calls an ARM URL (path starting with /, or a full URL), follows nextLink pages, saves the answer under
    # its cache key and returns it. List answers are saved as {"value":[...all pages...]} with no nextLink,
    # so the dashboard's paging helper stops after the first read.
    param([Parameter(Mandatory)][string]$Url)
    if ($Url.StartsWith('/')) { $Url = $script:Arm + $Url }
    $first = Invoke-CcoGet -Url $Url
    if ($null -eq $first) { return $null }
    if ($first.PSObject.Properties.Name -contains 'value') {
        $items = [Collections.Generic.List[object]]::new()
        foreach ($i in @($first.value)) { $items.Add($i) }
        $next = $first.nextLink
        while ($next) {
            $page = Invoke-CcoGet -Url $next
            if ($null -eq $page) { break }
            foreach ($i in @($page.value)) { $items.Add($i) }
            $next = $page.nextLink
        }
        $result = [pscustomobject]@{ value = $items.ToArray() }
    }
    else { $result = $first }
    Save-CcoBlob -Key (Get-CcoKey -Url $Url) -Json ($result | ConvertTo-Json -Depth 100 -Compress)
    return $result
}

function Save-CcoLogQuery {
    # Runs a Log Analytics query through ARM (workspaces/{id}/api/query) and saves the raw answer under
    # loganalytics/<Name>.json. Names are chosen by the dashboard function that reads them.
    param([Parameter(Mandatory)][string]$WorkspaceResourceId, [Parameter(Mandatory)][string]$Query,
          [Parameter(Mandatory)][string]$Name, [string]$Timespan = 'PT2H')
    $url = $script:Arm + $WorkspaceResourceId + '/api/query?api-version=2020-08-01&timespan=' + $Timespan +
        '&query=' + [Uri]::EscapeDataString($Query)
    $r = Invoke-CcoGet -Url $url
    if ($null -eq $r) { return $null }
    Save-CcoBlob -Key ('loganalytics/' + $Name.ToLowerInvariant() + '.json') -Json ($r | ConvertTo-Json -Depth 100 -Compress)
    return $r
}

Export-ModuleMember -Function Get-CcoKey, Save-CcoBlob, Invoke-CcoGet, Save-CcoArm, Save-CcoLogQuery
