@description('Base name used for the Function App, plan and monitoring resources')
param name string = 'cco-github-contributions'

@description('Name of the storage account (3-24 lower-case letters and digits)')
param staname string = 'ccoghcontsta'

@description('Optional: name of an existing App Service plan in this resource group to run on (for example the plan of another CCO collector). Empty = create a new Basic plan.')
param existingPlanName string = ''

@description('GitHub user or organization to report on')
param owner string

@description('Name of one repository, or * for all the repositories of the owner that the token can read')
param repository string = '*'

@description('GitHub token with read access to the repositories')
@secure()
param pat string

@description('Location where resources should be deployed')
param location string = resourceGroup().location

var storageTableDataContributor = '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3'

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
      powerShellVersion: '7.6'
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      appSettings: [
        { name: 'FUNCTIONS_EXTENSION_VERSION', value: '~4' }
        { name: 'FUNCTIONS_WORKER_RUNTIME', value: 'powershell' }
        { name: 'AzureWebJobsStorage', value: storageConnection }
        { name: 'APPLICATIONINSIGHTS_CONNECTION_STRING', value: appInsights.properties.ConnectionString }
        { name: 'storageAccount', value: storageAccount.name }
        { name: 'owner', value: owner }
        { name: 'repository', value: repository }
        { name: 'pat', value: pat }
      ]
    }
  }
}

resource tableRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(storageAccount.id, functionApp.id, storageTableDataContributor)
  scope: storageAccount
  properties: {
    principalId: functionApp.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageTableDataContributor)
  }
}

output functionAppName string = functionApp.name
output principalId string = functionApp.identity.principalId
output storageAccountName string = storageAccount.name
