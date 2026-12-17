# CCO Azure Infrastructure Dashboard with AKS add-on Report Pages (not maintained)

> **WARNING**: this solution is not actively maintained!

The version 5.0 of the CCO Power BI Dashboard AKS add-on includes the following information:

- Azure Kubernetes Clusters information
- Nodes, Pods, Containers status from Azure Log Analytics
- Azure Container Images (and source repositories) running on AKS Clusters 
- Security recommendations to apply from Azure Security Center 
- Service principals (showing assigned RBAC Roles) with cluster permissions 
- Azure Container Instances information 
- Improved API Rest calls

The dashboard reads its data from the CCO Azure collector, so it can refresh in the Power BI service. Deploy the collector first: see the [AKS Dashboard - Deployment Guide](../../docs/wiki/AKS%20Dashboard%20-%20Deployment%20Guide.md).
