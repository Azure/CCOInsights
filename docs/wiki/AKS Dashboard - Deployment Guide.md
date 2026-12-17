### _Navigation_

- [How it works](#how-it-works)
- [Pre-requisites](#pre-requisites)
- [Deploy the collector](#deploy-the-collector)
- [Connect the dashboard](#connect-the-dashboard)
- [Good to know](#good-to-know)

---

# How it works

The Power BI service cannot sign in to Azure Resource Manager (`https://management.azure.com`) by itself, so a dashboard that calls it directly only refreshes in Power BI Desktop.

The CCO Azure collector solves this. It is a PowerShell Function App that runs every night, makes the same Azure calls the dashboard used to make, and saves each answer as a JSON file in a storage account. The dashboard reads those files, so it refreshes in the Power BI service without a gateway.

The template deploys a Function App with a managed identity, a storage account with a private `cco` container, Application Insights and a Log Analytics workspace.

# Pre-requisites

- An Azure subscription and a resource group. Use a resource group that does not contain the ADO or GitHub back-ends: their deployment workflows publish to the first Function App they find in the group.
- Owner on that resource group, because the template creates a role assignment.
- Owner or User Access Administrator on the scope to report on, to give the collector Reader there.
- Azure CLI and PowerShell 7.
- For the pod and container pages: AKS clusters that send Container Insights data (`KubePodInventory`) to a Log Analytics workspace.

# Deploy the collector

Run these commands from the root of the repository, in PowerShell.

1. Deploy the infrastructure. `staname` must be globally unique:

    ```powershell
    az deployment group create --resource-group <resource-group> --template-file dashboards/CCOAzureCollector/infrastructure/deploy.bicep --parameters name=<base-name> staname=<storage-account> --query properties.outputs
    ```

2. Give the collector Reader on the scope to report on, **before** its first run. Use the `principalId` from the previous output. For the whole tenant:

    ```powershell
    az role assignment create --assignee-object-id <principalId> --assignee-principal-type ServicePrincipal --role Reader --scope /providers/Microsoft.Management/managementGroups/<tenantId>
    ```

3. Publish the code:

    ```powershell
    Compress-Archive -Path dashboards/CCOAzureCollector/src/CCOAzureCollector/* -DestinationPath collector.zip -Force
    az functionapp deployment source config-zip --resource-group <resource-group> --name <base-name>-fa --src collector.zip
    ```

4. In the Azure portal, open the Function App, select `AKSDailySync` and run it once. After that it runs every day at 01:30 UTC; change the schedule in `AKSDailySync/function.json`.

5. Open `meta/aks-lastrun.json` in the `cco` container and check that the number of subscriptions and clusters is what you expect.

# Connect the dashboard

1. Open `CCO AKS Dashboard 5.2.pbit` in Power BI Desktop and fill in the parameters. `CcoStorageAccount` is the storage account name.
2. When asked for credentials, choose **Account key** and paste a key of that storage account.
3. Publish the report. In the semantic model settings, enter the same key under **Data source credentials**. No gateway is needed.
4. Schedule the refresh after the collector has finished, for example one hour after it starts.

# Good to know

- The collector only sees what its identity can read. If it loses Reader, its next run saves a shorter list of subscriptions and the dashboard shows less data.
- Moving the resources to another resource group can drop their role assignments. Check them after a move.
- The collected files describe your Azure resources and role assignments. Keep the container private and limit who can read the storage account key.
- Only the global Azure cloud is supported.
- Service principal, user and group names stay empty: they came from Azure AD Graph, which is retired.
