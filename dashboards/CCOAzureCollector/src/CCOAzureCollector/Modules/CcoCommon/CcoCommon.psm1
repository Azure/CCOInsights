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
    # GET (or POST when $Body is given) with retries on throttling. Returns the parsed body, or $null on 4xx
    # (no access, not found, retired API): the dashboards already drop failed calls, so a missing blob means
    # the same thing. No answer at all (network down) stops the run, so it is reported as failed.
    param([Parameter(Mandatory)][string]$Url, [string]$Body)
    $request = if ($Body) { @{ Method = 'POST'; Uri = $Url; Payload = $Body } } else { @{ Method = 'GET'; Uri = $Url } }
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        $r = Invoke-AzRestMethod @request -ErrorAction SilentlyContinue -ErrorVariable requestError
        if (-not $r.StatusCode) {
            if ($attempt -eq 5) { throw "$($request.Method) $Url -> no answer: $($requestError[0])" }
            Start-Sleep -Seconds (10 * $attempt)
            continue
        }
        if ($r.StatusCode -eq 200) { return ($r.Content | ConvertFrom-Json -Depth 100) }
        if ($r.StatusCode -eq 429 -or $r.StatusCode -ge 500) {
            $wait = [int]($r.Headers.RetryAfter.Delta.TotalSeconds)
            if ($wait -le 0) { $wait = 5 * $attempt }
            Start-Sleep -Seconds $wait
            continue
        }
        Write-Warning "$($request.Method) $Url -> $($r.StatusCode)"
        return $null
    }
    Write-Warning "$($request.Method) $Url -> gave up after retries"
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

function Save-CcoGraphQuery {
    # Runs an Azure Resource Graph query over everything the identity can read and saves each page of rows as
    # resourcegraph/<Name>/0001.json.gz, 0002.json.gz, ... The query must return an "id" column: without it
    # Resource Graph cannot page. Pages are uploaded only when the whole query succeeded, and pages left over
    # from a longer previous run are removed, so the dashboard never mixes two runs. Returns the row count.
    param([Parameter(Mandatory)][string]$Query, [Parameter(Mandatory)][string]$Name)
    $url = $script:Arm + '/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01'
    $prefix = 'resourcegraph/' + $Name.ToLowerInvariant() + '/'
    $folder = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid())
    New-Item -ItemType Directory -Path $folder | Out-Null
    try {
        $rows = 0; $page = 0; $token = $null
        do {
            $options = @{ resultFormat = 'table'; '$top' = 1000 }
            if ($token) { $options['$skipToken'] = $token }
            $r = Invoke-CcoGet -Url $url -Body (@{ query = $Query; options = $options } | ConvertTo-Json -Depth 5)
            if ($null -eq $r) { Write-Warning "Resource Graph query '$Name' failed: previous data kept"; return $null }
            $page++; $rows += @($r.data.rows).Count
            $stream = [IO.Compression.GZipStream]::new([IO.File]::Create((Join-Path $folder ('{0:d4}.json.gz' -f $page))), [IO.Compression.CompressionLevel]::Optimal)
            $bytes = [Text.Encoding]::UTF8.GetBytes(($r.data | ConvertTo-Json -Depth 100 -Compress))
            try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
            $token = $r.'$skipToken'
        } while ($token)
        if ($rows -lt $r.totalRecords) { Write-Warning "Resource Graph query '$Name': $rows of $($r.totalRecords) rows" }

        $files = Get-ChildItem $folder
        if ($env:CcoLocalFolder) {
            $target = Join-Path $env:CcoLocalFolder $prefix
            if (Test-Path $target) { Remove-Item $target -Recurse }
            New-Item -ItemType Directory -Force -Path $target | Out-Null
            $files | Copy-Item -Destination $target
            return $rows
        }
        $context = Get-CcoStorageContext
        foreach ($f in $files) {
            Set-AzStorageBlobContent -File $f.FullName -Container $script:Container -Blob ($prefix + $f.Name) -Context $context `
                -Properties @{ ContentType = 'application/gzip' } -Force | Out-Null
        }
        Get-AzStorageBlob -Container $script:Container -Prefix $prefix -Context $context |
            Where-Object { $_.Name.Substring($prefix.Length) -notin $files.Name } | Remove-AzStorageBlob
        return $rows
    }
    finally { Remove-Item $folder -Recurse -ErrorAction SilentlyContinue }
}

function Save-CcoDirectory {
    # Saves the names behind the role assignments as graph/users.json, graph/groups.json and
    # graph/serviceprincipals.json. Nothing is uploaded unless all three lists were read completely, so a missing
    # permission keeps the previous files. Returns the row counts, or the reason nothing was saved.
    $graph = 'https://graph.microsoft.com/v1.0/'
    $lists = [ordered]@{
        users             = 'users?$top=999&$select=id,displayName,mailNickname,mail,userPrincipalName,userType,accountEnabled,jobTitle,department,companyName'
        groups            = 'groups?$top=999&$select=id,displayName,mailNickname,mail,description'
        serviceprincipals = 'servicePrincipals?$top=999&$select=id,displayName,appDisplayName,appId,servicePrincipalType,accountEnabled,signInAudience,keyCredentials'
    }
    $result = [ordered]@{}
    foreach ($name in $lists.Keys) {
        $rows = [Collections.Generic.List[object]]::new()
        $next = $graph + $lists[$name]
        while ($next) {
            $page = Invoke-CcoGet -Url $next
            if ($null -eq $page) { return "not updated: $name cannot be read from Microsoft Graph" }
            foreach ($row in @($page.value)) {
                if ($name -eq 'serviceprincipals') {
                    # Only the latest certificate date is kept, never the key data.
                    $latest = $row.keyCredentials.endDateTime | Where-Object { $_ } | Sort-Object | Select-Object -Last 1
                    $date = if ($latest) { ([datetime]$latest).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') } else { $null }
                    $row = $row | Select-Object id, displayName, appDisplayName, appId, servicePrincipalType, accountEnabled, signInAudience,
                        @{ Name = 'expirationDate'; Expression = { $date } }
                }
                $rows.Add($row)
            }
            $next = $page.'@odata.nextLink'
        }
        $result[$name] = $rows.ToArray()
    }
    foreach ($name in $result.Keys) {
        Save-CcoBlob -Key "graph/$name.json" -Json (@{ value = $result[$name] } | ConvertTo-Json -Depth 5 -Compress)
    }
    return (($result.Keys | ForEach-Object { "$($result[$_].Count) $_" }) -join ', ')
}

Export-ModuleMember -Function Get-CcoKey, Save-CcoBlob, Invoke-CcoGet, Save-CcoArm, Save-CcoLogQuery, Save-CcoGraphQuery, Save-CcoDirectory
