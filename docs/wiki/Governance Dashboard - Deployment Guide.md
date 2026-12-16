### _Navigation_

- [How it works](#how-it-works)
- [Pre-requisites](#pre-requisites)
- [Deploy the collector](#deploy-the-collector)
- [Connect the dashboard](#connect-the-dashboard)
- [Good to know](#good-to-know)

---

# How it works

The Governance dashboard reads its data from the CCO Azure collector, the same Function App the [AKS dashboard][AksGuide] uses. Every night the collector saves the answers of the Azure Management APIs and of Azure Resource Graph in a storage account, and the dashboard reads those files. It refreshes in the Power BI service without a gateway, and the `CcoDashboardAzureConnector.mez` custom connector is no longer needed.

# Pre-requisites

- The pre-requisites of the collector, listed in the [AKS deployment guide][AksGuide]. An AKS cluster is not needed.
- The **Microsoft.Security** resource provider registered on every subscription to report on: **Subscriptions** > your subscription > **Resource providers** > **Microsoft.Security** > **Register**. Registering it is free.

# Deploy the collector

1. Follow steps 1 to 3 of **Deploy the collector** in the [AKS deployment guide][AksGuide]. If the collector is already deployed for the AKS dashboard, only repeat step 3 to publish the new code.
2. In the Azure portal, open the Function App, select `GovernanceDailySync` and run it once. After that it runs every day at 02:00 UTC; change the schedule in `GovernanceDailySync/function.json`.
3. Open `meta/governance-lastrun.json` in the `cco` container and check that the number of subscriptions, assessments and policy states is what you expect.

# Connect the dashboard

1. Open `CCO Power BI governance dashboard v2.8.pbit` from the [CCODashboard-Governance][GovernanceFolder] folder in Power BI Desktop and fill in the parameters. `CcoStorageAccount` is the storage account name.
2. When asked for credentials, choose **Account key** and paste a key of that storage account.
3. Publish the report. In the semantic model settings, enter the same key under **Data source credentials**. No gateway is needed.
4. Schedule the refresh after the collector has finished, for example two hours after it starts.

# Good to know

- The run time depends on the number of policy states and assessments: about 600,000 rows over 19 subscriptions took 55 minutes. The function stops after 2 hours; change `functionTimeout` in `host.json` if you need more.
- The collector only sees what its identity can read. Give it Reader on the root management group to fill the Hierarchy page.
- The collected files describe your Azure resources and their security state. Keep the container private and limit who can read the storage account key.
- Only the global Azure cloud is supported.

<!-- References -->
[AksGuide]: <./AKS Dashboard - Deployment Guide.md>
[GovernanceFolder]: <https://github.com/Azure/CCOInsights/tree/main/dashboards/CCODashboard-Governance>
