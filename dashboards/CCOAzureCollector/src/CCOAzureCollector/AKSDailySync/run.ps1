param($Timer)

# Collects every Azure answer the CCO AKS dashboard needs and saves it to the cco blob container.
# The list mirrors the URLs in the dashboard's queries: change both together.

Import-Module "$PSScriptRoot/../Modules/CcoCommon/CcoCommon.psm1" -Force
$ErrorActionPreference = 'Stop'
$started = Get-Date

Save-CcoArm '/tenants?api-version=2019-11-01' | Out-Null
$subscriptions = (Save-CcoArm '/subscriptions?api-version=2020-01-01').value

# Calls the dashboard makes once per subscription.
$perSubscription = @(
    '/providers/Microsoft.Network/networkInterfaces?api-version=2018-11-01'
    '/resourcegroups?api-version=2019-05-01'
    '/providers/Microsoft.Network/publicIPAddresses?api-version=2017-10-01'
    '/providers/Microsoft.Compute/virtualMachines?api-version=2017-12-01'
    '/providers/Microsoft.Advisor/recommendations?api-version=2020-01-01'
    '/providers/microsoft.Security/alerts?api-version=2015-06-01-preview'
    '/providers/microsoft.Security/tasks?api-version=2015-06-01-preview'
    '/locations?api-version=2016-06-01'
    '/providers/Microsoft.Authorization/roleAssignments?api-version=2015-07-01'
    '/providers/Microsoft.Authorization/roleDefinitions?api-version=2015-07-01'
    '/resources?api-version=2019-05-01'
    '/providers/Microsoft.Network/virtualNetworks?api-version=2018-11-01'
    '/providers/Microsoft.Advisor/AdvisorScore?api-version=2020-07-01-preview'
    '/providers/Microsoft.ContainerInstance/containerGroups?api-version=2018-10-01'
    '/providers/Microsoft.ContainerRegistry/registries?api-version=2017-10-01'
)

$clusters = [Collections.Generic.List[object]]::new()
foreach ($s in $subscriptions) {
    $base = '/subscriptions/' + $s.subscriptionId
    foreach ($p in $perSubscription) { Save-CcoArm ($base + $p) | Out-Null }
    $vms = (Save-CcoArm ($base + '/providers/Microsoft.Compute/virtualMachines?api-version=2017-12-01')).value
    foreach ($vm in @($vms)) { Save-CcoArm ($vm.id + '/extensions?api-version=2019-07-01') | Out-Null }
    $aks = Save-CcoArm ($base + '/providers/Microsoft.ContainerService/managedClusters?api-version=2019-08-01')
    foreach ($c in @($aks.value)) { $clusters.Add([pscustomobject]@{ Subscription = $s.subscriptionId; Cluster = $c }) }
}

# Calls the dashboard makes once per AKS cluster: its Log Analytics workspace, its node scale sets and their
# NICs (Cluster Nodes visual), and the pod inventory (Pods / Containers / status visuals).
$podQuery = @'
KubePodInventory
| where ClusterName == "{0}"
| summarize arg_max(TimeGenerated, *) by PodUid, ContainerName
| project TimeGenerated, Computer, ContainerCreationTimeStamp, PodUid, PodCreationTimeStamp, InstanceName, ContainerRestartCount, PodRestartCount, PodStartTime, ContainerStartTime, ServiceName, ControllerKind, ControllerName, ContainerStatus, ContainerID, ContainerName, Name, Namespace, PodStatus, ClusterName, PodIp
'@
foreach ($item in $clusters) {
    $c = $item.Cluster
    $nodeRg = $c.properties.nodeResourceGroup
    if ($nodeRg) {
        $vmss = Save-CcoArm ('/subscriptions/' + $item.Subscription + '/resourceGroups/' + $nodeRg +
            '/providers/Microsoft.Compute/virtualMachineScaleSets?api-version=2024-07-01')
        foreach ($set in @($vmss.value)) { Save-CcoArm ($set.id + '/networkInterfaces?api-version=2018-10-01') | Out-Null }
    }
    $ws = $c.properties.addonProfiles.omsagent.config.logAnalyticsWorkspaceResourceID
    if ($ws) {
        Save-CcoArm ($ws + '?api-version=2015-11-01-preview') | Out-Null
        Save-CcoLogQuery -WorkspaceResourceId $ws -Name ('kubepods/' + $c.name) -Query ($podQuery -f $c.name) | Out-Null
    }
}

Save-CcoBlob -Key 'meta/aks-lastrun.json' -Json (@{ finished = (Get-Date).ToUniversalTime().ToString('o');
    seconds = [int]((Get-Date) - $started).TotalSeconds; subscriptions = @($subscriptions).Count; clusters = $clusters.Count } | ConvertTo-Json -Compress)
Write-Host "AKS sync done: $(@($subscriptions).Count) subscriptions, $($clusters.Count) clusters, $([int]((Get-Date) - $started).TotalSeconds)s"
