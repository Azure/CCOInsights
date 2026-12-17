### _Navigation_

- [How it works](#how-it-works)
- [Pre-requisites](#pre-requisites)
- [Deploy the collector](#deploy-the-collector)
- [Connect the dashboard](#connect-the-dashboard)
- [Good to know](#good-to-know)

---

# How it works

The Infrastructure dashboard reads its data from the CCO Azure collector, the same Function App the [AKS dashboard][AksGuide] uses. Every night the collector saves the answers of the Azure Management APIs in a storage account, and the dashboard reads those files. It refreshes in the Power BI service without a gateway, and the custom connector is no longer needed.

# Pre-requisites

- The pre-requisites of the collector, listed in the [AKS deployment guide][AksGuide]. An AKS cluster is not needed.
- The **Microsoft.Advisor** and **Microsoft.Security** resource providers registered on every subscription to report on: **Subscriptions** > your subscription > **Resource providers** > select the provider > **Register**. Registering them is free.
- Azure Advisor recommendations: open **Advisor** in the Azure portal once for each subscription, so that Azure generates them.
- For the Defender for Cloud alerts page: a paid Microsoft Defender for Cloud plan on the subscriptions.
- For the names on the RBAC pages: a Privileged Role Administrator, to let the collector read the directory.
- To report on subscriptions in other tenants, onboard them with [Azure Lighthouse][OnboardToLighthouse].

# Deploy the collector

1. Follow steps 1 to 3 of **Deploy the collector** in the [AKS deployment guide][AksGuide]. If the collector is already deployed, only repeat step 3 to publish the new code.
2. Let the collector read the names of users, groups and service principals, in PowerShell. `<principalId>` is the one from the deployment output:

    ```powershell
    Connect-MgGraph -Scopes AppRoleAssignment.ReadWrite.All,Application.Read.All
    $graph = Get-MgServicePrincipal -Filter "appId eq '00000003-0000-0000-c000-000000000000'"
    $role = $graph.AppRoles | Where-Object { $_.Value -eq 'Directory.Read.All' -and $_.AllowedMemberTypes -contains 'Application' }
    New-MgServicePrincipalAppRoleAssignment -ServicePrincipalId <principalId> -PrincipalId <principalId> -ResourceId $graph.Id -AppRoleId $role.Id
    ```

3. In the Azure portal, open the Function App, select `InfraDailySync` and run it once. After that it runs every day at 03:00 UTC; change the schedule in `InfraDailySync/function.json`.
4. Open `meta/infra-lastrun.json` in the `cco` container and check the number of subscriptions and resources. `directory` tells you whether the names were read.

# Connect the dashboard

1. Open `CCOInfradashboard v9.2.pbit` from the [CCODashboard-Infra][InfraFolder] folder in Power BI Desktop and fill in the parameters. `CcoStorageAccount` is the storage account name.
2. When asked for credentials, choose **Account key** and paste a key of that storage account.
3. Publish the report. In the semantic model settings, enter the same key under **Data source credentials**. No gateway is needed.
4. Schedule the refresh after the collector has finished, for example 90 minutes after it starts.

# Good to know

- The run time depends on the number of subscriptions and regions: 19 subscriptions with about 13,000 resources took 20 minutes.
- Without step 2 of the deployment the directory files are missing and the refresh fails, because the RBAC pages need them.
- The collector only sees what its identity can read. If it loses Reader, the dashboard shows less data.
- The collected files describe your Azure resources, role assignments and directory. Keep the container private and limit who can read the storage account key.
- Only the global Azure cloud is supported.

<!-- References -->
[AksGuide]: <./AKS Dashboard - Deployment Guide.md>
[InfraFolder]: <https://github.com/Azure/CCOInsights/tree/main/dashboards/CCODashboard-Infra>
[OnboardToLighthouse]: <https://learn.microsoft.com/en-us/azure/lighthouse/how-to/onboard-customer>
