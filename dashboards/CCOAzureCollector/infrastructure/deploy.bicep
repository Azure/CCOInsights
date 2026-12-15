// CCO Azure collector: Function App + storage that collect, every night, the Azure data the CCO AKS
// (and later Governance and Infra) dashboards need. See docs/wiki/AKS Dashboard - Deployment Guide.md.
//
// After deploying, give the Function App's managed identity Reader on the scope to report on, for example
// the tenant root management group (needs Owner or User Access Administrator there):
//   az role assignment create --assignee-object-id <principalId output> --assignee-principal-type ServicePrincipal \
//     --role Reader --scope /providers/Microsoft.Management/managementGroups/<tenantId>

@description('Base name used for the Function App, plan and monitoring resources')
param name string = 'cco-azure-collector'

@description('Name of the storage account (3-24 lower-case letters and digits)')
param staname string = 'ccoazurecollsta'

@description('Optional: name of an existing App Service plan in this resource group to run on (for example the ADO collector plan). Empty = create a new Basic plan.')
param existingPlanName string = ''

@description('Location where resources should be deployed')
param location string = resourceGroup().location

var storageBlobDataContributor = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'

resource storageAccount 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: staname
  location: location
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
    supportsHttpsTrafficOnly: true
  }
}

resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: storageAccount
  name: 'default'
}

resource ccoContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: blobService
  name: 'cco'
  properties: {
    publicAccess: 'None'
  }
}

resource newPlan 'Microsoft.Web/serverfarms@2023-12-01' = if (empty(existingPlanName)) {
  name: '${name}-plan'
  location: location
  sku: {
    name: 'B1'
  }
}

resource existingPlan 'Microsoft.Web/serverfarms@2023-12-01' existing = if (!empty(existingPlanName)) {
  name: empty(existingPlanName) ? 'unused' : existingPlanName
}

resource logAnalyticsWorkspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: '${name}-la'
  location: location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
  }
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: '${name}-ai'
  location: location
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: logAnalyticsWorkspace.id
  }
}

var storageConnection = 'DefaultEndpointsProtocol=https;AccountName=${storageAccount.name};AccountKey=${storageAccount.listKeys().keys[0].value};EndpointSuffix=${environment().suffixes.storage}'

resource functionApp 'Microsoft.Web/sites@2023-12-01' = {
  name: '${name}-fa'
  location: location
  kind: 'functionapp'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    serverFarmId: empty(existingPlanName) ? newPlan.id : existingPlan.id
    httpsOnly: true
    siteConfig: {
      alwaysOn: true
      powerShellVersion: '7.4'
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      appSettings: [
        { name: 'FUNCTIONS_EXTENSION_VERSION', value: '~4' }
        { name: 'FUNCTIONS_WORKER_RUNTIME', value: 'powershell' }
        { name: 'AzureWebJobsStorage', value: storageConnection }
        { name: 'APPLICATIONINSIGHTS_CONNECTION_STRING', value: appInsights.properties.ConnectionString }
        { name: 'CcoStorageAccount', value: storageAccount.name }
      ]
    }
  }
}

resource blobRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(storageAccount.id, functionApp.id, storageBlobDataContributor)
  scope: storageAccount
  properties: {
    principalId: functionApp.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataContributor)
  }
}

output functionAppName string = functionApp.name
output principalId string = functionApp.identity.principalId
output storageAccountName string = storageAccount.name
