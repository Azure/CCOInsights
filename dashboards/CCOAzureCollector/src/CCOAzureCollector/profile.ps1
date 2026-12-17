# Runs on every cold start: sign in with the Function App's managed identity.
# The identity needs Reader on the scope to collect (root management group) and
# Storage Blob Data Contributor on the collector's storage account.
Disable-AzContextAutosave -Scope Process | Out-Null
Connect-AzAccount -Identity | Out-Null
