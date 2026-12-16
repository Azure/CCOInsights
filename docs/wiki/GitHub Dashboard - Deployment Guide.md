### _Navigation_

- [Requirements](#requirements)
- [Setup](#setup)
  - [Prerequisites](#prerequisites)
  - [Backend Deployment](#backend-deployment)
  - [Refresh in the Power BI service](#refresh-in-the-power-bi-service)
  - [Upgrade from an earlier version](#upgrade-from-an-earlier-version)

---

<br>

# Requirements

This dashboard requires infrastructure being deployed in Azure. The infrastructure consists of a PowerShell Function App, Application Insights for monitoring and a Storage Account where results from the GitHub API calls will be stored in different tables. The dashboard can cover one repository or all the repositories of a user or organization. The following diagram represents the infrastructure to be deployed.

![ADO Dashboard Architecture][GHDashboardArchitecture]

<br>

# Setup

[Here][GitHubDashboardBicepTemplate] is the link to the required [bicep][BicepOverview] template that will deploy and connect the architecture presented previously.

## Prerequisites

In order to successfully user the deploy.bicep and workflow provided, you will need to have:
- This repository forked in your own environment.
- An Azure subscription. If you don't have one you can create one for free using this [link][GetAzure]. If you already have an Azure tenant but you want to create a new subscription you can follow the instructions [here][CreateSubscription].
- A [resource group][ResourceGroup] already created.
- A service principal with Owner permissions in your subscription. You will need owner permissions because as part of the architecture you will be creating a Managed Identity that will require a role assignment to save the retrieve data in the Storage Account. You can create your service principal with Contributor permissions by running the following commands:
    ```sh
    az ad sp create-for-rbac --name "<<service-principal-name>>" --role "Contributor" --output "json"
    ```
- A secret in your GitHub repository with the name `AZURE_CREDENTIALS`. You can use the output from the previous command to generate this secret. The format of the secret should be:
    ```json
    {
    "clientId": "<client_id>",
    "ClientSecret": "<client_secret>",
    "SubscriptionId": "<subscription_id>",
    "TenantId": "<tenant_id>"
    }
    ```
- Another secret in your GitHub repository with the name `PAT`. This will be store the value of a PAT token you will need to generate as a [fine-grained token][FineGrainedToken]. The resource owner is the user or organization to report on, the repository access is `All repositories` (or only the ones you need), and these repository permissions are enough:
    | Permission | Access | Used for |
    |------------| ------ | -------- |
    | Administration | Read-only | Clones and views |
    | Contents | Read-only | Releases |
    | Issues | Read-only | Issues |
    | Pull requests | Read-only | Pull requests and contributors |

    > Note: An organization owner may have to approve the token before it can read the repositories. GitHub only returns clones and views for repositories where the token's owner has push access. The names of the people who starred a private repository may not be available to a fine-grained token; the totals are.
- In the [local.settings.json][local.settings.json] file, update the values for the `owner`, `repository` and `storageAccount` with the names you want to configure in your environment. The workflow passes them to the [deploy.bicep][deploy.bicep] file.

    > Note: The **owner** and **repository** names correspond to the GitHub organization and repository name from where the information needs to be retrieved. Set **repository** to `*` to collect all the repositories of the owner that the token can read.

## Backend Deployment

In the [infrastructure][infrastructure] folder you will find a `deploy.bicep` file which is the template that will be used to deploy the infrastructure. Update the `name` parameter with your unique value: it will be used to compose the name of all resources except for the storage account, which takes its name from `local.settings.json`. To run on an App Service plan you already have in the resource group, set `existingPlanName`.

In the [src][src] folder you can find the source code that will be deployed in the Function App once the infrastructure is ready. Basically you will deploy two endpoints:
- **GitHubDailySync**: this endpoint runs every day at 00:00 UTC. The first run creates the tables and collects all the history available in the GitHub API; the next ones only read what changed. If a run stops halfway, the next one continues with the repositories that are missing. If you don't want a daily cadence you can update the cron expression in the `function.json` file under the [GitHub DailySync folder][GitHubDailySyncfolder].
- **InitializeTables**: run this endpoint manually only if you want to read all the history again.

Finally, navigate to the root folder of the repository where you will find the [workflows folder][WorkflowsFolder] under the `.github` folder. There you can locate the workflow that you will have to run to deploy the backend of the dashboard. The only parameter you will need to setup manually while triggering the workflow is the `resourceGroupName` that you created earlier.

Now you are ready to deploy your backend in your environment:
![deploy-backend][DeployBackend]

After successfully deploying the backend go to the Azure portal and manually run the `GitHubDailySync` endpoint, or wait for the next night. The first run can take more than an hour for an organization with many repositories: the limit is two hours (`functionTimeout` in `host.json`), and a new run continues where the previous one stopped.

On the Azure portal, go to the Storage account and under the Tables section in the Storage browser, verify that the following tables are present:
- Repository
- Forks
- Clones
- OpenPullRequests
- ClosedPullRequests
- Stargazers
- Contributors
- Views
- Issues
- Releases
- SyncState (last successful run of each repository)

## Refresh in the Power BI service

1. Publish the report to a workspace.
2. In the settings of the semantic model, under **Data source credentials**, enter the access key of the storage account. No gateway is needed.
3. Schedule the daily refresh after the nightly run of `GitHubDailySync`.

## Upgrade from an earlier version

Earlier versions stored one repository and used other row keys. Deploy to a new storage account, or delete the existing tables before the first run, so that no row is counted twice.

<br>


<!-- Docs -->
[BicepOverview]: <https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/overview?tabs=bicep>
[GetAzure]: <https://azure.microsoft.com/en-us/free/search/?OCID=AID2200258_SEM_069a8abd963111ebbd21e8d33199249f:G:s&ef_id=069a8abd963111ebbd21e8d33199249f:G:s&msclkid=069a8abd963111ebbd21e8d33199249f>
[CreateSubscription]: <https://docs.microsoft.com/en-us/azure/cost-management-billing/manage/create-subscription#:~:text=On%20the%20Customers%20page%2C%20select%20the%20customer.%20In,page%2C%20select%20%2B%20Add%20to%20create%20a%20subscription>
[FineGrainedToken]: <https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens#creating-a-fine-grained-personal-access-token>
[ResourceGroup]: <https://learn.microsoft.com/en-us/azure/azure-resource-manager/management/manage-resource-groups-portal>

<!-- Images -->
[GHDashboardArchitecture]: <./media/github-dashboard-architecture.png>
[DeployBackend]: <./media/run-workflow.jpg>
[StorageTables]: <./media/storage-tables.jpg>

<!-- References -->
[local.settings.json]: <https://github.com/Azure/CCOInsights/blob/main/dashboards/GitHubDashboard-Contributors/src/local.settings.json>
[deploy.bicep]: <https://github.com/Azure/CCOInsights/blob/main/dashboards/GitHubDashboard-Contributors/infrastructure/deploy.bicep>
[infrastructure]: <https://github.com/Azure/CCOInsights/blob/main/dashboards/GitHubDashboard-Contributors/infrastructure>
[src]: <https://github.com/Azure/CCOInsights/blob/main/dashboards/GitHubDashboard-Contributors/src>
[GitHubDailySyncfolder]: <https://github.com/Azure/CCOInsights/blob/main/dashboards/GitHubDashboard-Contributors/src/GitHubContributions/GitHubDailySync>
[WorkflowsFolder]: <https://github.com/Azure/CCOInsights/tree/main/.github/workflows>
[GitHubDashboardBicepTemplate]: <https://github.com/Azure/CCOInsights/blob/main/dashboards/GitHubDashboard-Contributors/infrastructure/deploy.bicep>