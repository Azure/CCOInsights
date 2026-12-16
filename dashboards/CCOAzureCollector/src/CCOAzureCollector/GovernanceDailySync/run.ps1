param($Timer)

# Collects every Azure answer the CCO Governance dashboard needs and saves it to the cco blob container.
# The list mirrors the URLs in the dashboard's queries: change both together.

Import-Module "$PSScriptRoot/../Modules/CcoCommon/CcoCommon.psm1" -Force
$ErrorActionPreference = 'Stop'
$started = Get-Date

$tenants = (Save-CcoArm '/tenants?api-version=2020-01-01').value
$subscriptions = (Save-CcoArm '/subscriptions?api-version=2020-01-01').value
Save-CcoArm '/providers/Microsoft.Authorization/policyDefinitions?api-version=2021-06-01' | Out-Null
Save-CcoArm '/providers/Microsoft.Security/assessmentMetadata?api-version=2020-01-01' | Out-Null

# Calls the dashboard makes once per subscription. The versions are the ones in its jsonSource table.
$perSubscription = @(
    '/providers/Microsoft.Security/SecureScoreControls?api-version=2020-01-01'
    '/providers/Microsoft.Security/SecureScoreControlDefinitions?api-version=2020-01-01'
    '/providers/Microsoft.Authorization/policyDefinitions?api-version=2021-06-01'
    '/providers/Microsoft.Authorization/policySetDefinitions?api-version=2021-06-01'
    '/resourcegroups?api-version=2021-04-01'
    '/resources?api-version=2021-04-01'
    '/locations?api-version=2020-01-01'
    '/providers/Microsoft.Blueprint/blueprintAssignments?api-version=2018-11-01-preview'
)
foreach ($s in $subscriptions) {
    foreach ($p in $perSubscription) { Save-CcoArm ('/subscriptions/' + $s.subscriptionId + $p) | Out-Null }
}

# Management group tree of each tenant (Hierarchy page), then the blueprints stored in each of its scopes.
function Get-ScopeId($Node) {
    $Node.id
    $children = if ($Node.properties.children) { $Node.properties.children } else { $Node.children }
    foreach ($child in @($children)) { if ($child) { Get-ScopeId $child } }
}
$scopes = foreach ($t in $tenants) {
    $root = Save-CcoArm ('/providers/Microsoft.Management/managementGroups/' + $t.tenantId + '?api-version=2020-05-01&$expand=children&$recurse=true')
    if ($root) { Get-ScopeId $root }
}
foreach ($scope in @($scopes | Select-Object -Unique)) {
    $blueprints = Save-CcoArm ($scope + '/providers/Microsoft.Blueprint/blueprints?api-version=2018-11-01-preview')
    foreach ($b in @($blueprints.value)) {
        if (-not $b) { continue }
        foreach ($part in 'artifacts', 'versions') {
            Save-CcoArm ($scope + '/providers/Microsoft.Blueprint/blueprints/' + $b.name + '/' + $part + '?api-version=2018-11-01-preview') | Out-Null
        }
    }
}

# Security assessments. Read from Resource Graph and not from Microsoft.Security/assessments: a subscription can
# have 100,000+ of them, which that API returns slowly and with a lot of text the dashboard does not use.
$assessments = Save-CcoGraphQuery -Name 'assessments' -Query @'
securityresources
| where type =~ 'microsoft.security/assessments'
| extend p = properties
| project id, name, subscriptionId,
    source = tostring(p.resourceDetails.Source),
    resourceId = tostring(p.resourceDetails.Id),
    displayName = tostring(p.displayName),
    statusCode = tostring(p.status.code),
    statusCause = tostring(p.status.cause),
    statusDescription = tostring(p.status.description)
| order by id asc
'@

# Policy compliance (Applied Policies page).
$policyStates = Save-CcoGraphQuery -Name 'policystates' -Query @'
policyresources
| where type =~ 'microsoft.policyinsights/policystates'
| extend p = properties
| project id, subscriptionId = tostring(subscriptionId),
    timestamp = tostring(p.timestamp),
    resourceId = tostring(p.resourceId),
    policyAssignmentId = tostring(p.policyAssignmentId),
    policyDefinitionId = tostring(p.policyDefinitionId),
    resourceType = tostring(p.resourceType),
    resourceLocation = tostring(p.resourceLocation),
    resourceGroup = tostring(p.resourceGroup),
    policyAssignmentName = tostring(p.policyAssignmentName),
    policyAssignmentScope = tostring(p.policyAssignmentScope),
    policyDefinitionName = tostring(p.policyDefinitionName),
    policyDefinitionAction = tostring(p.policyDefinitionAction),
    policyDefinitionCategory = tostring(p.policyDefinitionCategory),
    policySetDefinitionId = tostring(p.policySetDefinitionId),
    policySetDefinitionName = tostring(p.policySetDefinitionName),
    policySetDefinitionCategory = tostring(p.policySetDefinitionCategory),
    managementGroupIds = tostring(p.managementGroupIds),
    policyDefinitionReferenceId = tostring(p.policyDefinitionReferenceId),
    complianceState = tostring(p.complianceState)
| order by id asc
'@

$seconds = [int]((Get-Date) - $started).TotalSeconds
Save-CcoBlob -Key 'meta/governance-lastrun.json' -Json (@{ finished = (Get-Date).ToUniversalTime().ToString('o');
    seconds = $seconds; subscriptions = @($subscriptions).Count; assessments = $assessments; policyStates = $policyStates } | ConvertTo-Json -Compress)
Write-Host "Governance sync done: $(@($subscriptions).Count) subscriptions, $assessments assessments, $policyStates policy states, ${seconds}s"
