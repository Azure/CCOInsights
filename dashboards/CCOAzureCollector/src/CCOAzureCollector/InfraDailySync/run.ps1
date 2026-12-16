param($Timer)

# Collects every Azure answer the CCO Infrastructure dashboard needs and saves it to the cco blob container.
# The list mirrors the URLs in the dashboard's queries: change both together.

Import-Module "$PSScriptRoot/../Modules/CcoCommon/CcoCommon.psm1" -Force
$ErrorActionPreference = 'Stop'
$started = Get-Date

$tenants = (Save-CcoArm '/tenants?api-version=2020-01-01').value
$subscriptions = (Save-CcoArm '/subscriptions?api-version=2020-01-01').value

# Management group tree (MG & Subscription slicer), only for the tenants that own a subscription.
foreach ($t in $tenants | Where-Object tenantId -in $subscriptions.tenantId) {
    Save-CcoArm ('/providers/Microsoft.Management/managementGroups/' + $t.tenantId + '?api-version=2020-05-01&$expand=children&$recurse=true') | Out-Null
}

# Calls the dashboard makes once per subscription. The versions are the ones in its jsonSource table.
$perSubscription = @(
    '/providers/Microsoft.Network/networkInterfaces?api-version=2021-08-01'
    '/resourcegroups?api-version=2021-04-01'
    '/providers/Microsoft.Network/publicIPAddresses?api-version=2021-08-01'
    '/providers/Microsoft.Compute/virtualMachines?api-version=2022-03-01'
    '/providers/Microsoft.Advisor/recommendations?api-version=2020-01-01'
    '/providers/Microsoft.Advisor/AdvisorScore?api-version=2020-07-01-preview'
    '/providers/microsoft.Security/alerts?api-version=2021-01-01'
    '/locations?api-version=2020-01-01'
    '/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01'
    '/providers/Microsoft.Authorization/roleDefinitions?api-version=2018-07-01'
    '/providers/Microsoft.Network/networkSecurityGroups?api-version=2021-08-01'
    '/providers/Microsoft.Network/virtualNetworks?api-version=2021-08-01'
    '/providers/Microsoft.Compute/disks?api-version=2021-12-01'
    '/providers/Microsoft.Web/serverfarms?api-version=2022-03-01'
    '/providers/Microsoft.Web/sites?api-version=2021-02-01'
)
# Quotas, once per subscription and region that holds a resource (IaaS Usage and Limits page).
$usages = @(
    'Microsoft.Compute|2022-03-01'
    'Microsoft.Network|2021-08-01'
    'Microsoft.Storage|2021-09-01'
)
$resourceCount = 0
foreach ($s in $subscriptions) {
    $base = '/subscriptions/' + $s.subscriptionId
    foreach ($p in $perSubscription) { Save-CcoArm ($base + $p) | Out-Null }
    $resources = @((Save-CcoArm ($base + '/resources?api-version=2021-04-01')).value)
    $resourceCount += $resources.Count
    $regions = $resources.location | Where-Object { $_ -and $_ -ne 'global' } | Sort-Object -Unique
    foreach ($region in $regions) {
        foreach ($u in $usages) {
            $provider, $version = $u.Split('|')
            Save-CcoArm ($base + '/providers/' + $provider + '/locations/' + $region + '/usages?api-version=' + $version) | Out-Null
        }
    }
}

# Names of users, groups and service principals (RBAC pages). Needs directory read permission in Microsoft Graph:
# without it the previous files are kept.
$directory = Save-CcoDirectory

$seconds = [int]((Get-Date) - $started).TotalSeconds
Save-CcoBlob -Key 'meta/infra-lastrun.json' -Json (@{ finished = (Get-Date).ToUniversalTime().ToString('o'); seconds = $seconds;
    subscriptions = @($subscriptions).Count; resources = $resourceCount; directory = $directory } | ConvertTo-Json -Compress)
Write-Host "Infra sync done: $(@($subscriptions).Count) subscriptions, $resourceCount resources, directory: $directory, ${seconds}s"
