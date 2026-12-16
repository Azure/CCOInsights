param($Request, $TriggerMetadata)

# Reads the whole history again. Not needed for the first load: GitHubDailySync does it by itself.
Import-Module "$PSScriptRoot/../Modules/Common/Common.psm1" -Force
Sync-GitHub -Full
