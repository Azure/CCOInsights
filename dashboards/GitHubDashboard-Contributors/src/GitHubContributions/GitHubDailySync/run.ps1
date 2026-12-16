param($Timer)

# Only reads what changed since the last successful run of each repository. The first run reads everything.
Import-Module "$PSScriptRoot/../Modules/Common/Common.psm1" -Force
Sync-GitHub
