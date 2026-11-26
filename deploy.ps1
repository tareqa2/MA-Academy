# deploy.ps1 - publish C:\ma-academy\site to S3 so the bucket mirrors it exactly.
# Usage (from C:\ma-academy):   .\deploy.ps1
# Anything in the bucket that is NOT in site\ gets deleted (--delete).

$ErrorActionPreference = "Stop"
$Bucket  = "ma-academy-static-site"
$SiteDir = Join-Path $PSScriptRoot "site"

$common = @("s3", "sync", $SiteDir, "s3://$Bucket/", "--delete",
            "--exclude", "*.bak", "--exclude", "*.bak-*", "--exclude", "*.tmp",
            "--exclude", "Thumbs.db", "--exclude", "desktop.ini", "--exclude", ".DS_Store")

Write-Host "`n=== DRY RUN: nothing changes yet ===" -ForegroundColor Cyan
aws @common --dryrun

$answer = Read-Host "`nApply these changes to s3://$Bucket ? (y/n)"
if ($answer -ne "y") { Write-Host "Cancelled."; exit }

aws @common

# Refresh CloudFront so visitors get the new files right away
$distId = aws cloudfront list-distributions `
  --query "DistributionList.Items[?Origins.Items[?contains(DomainName,'$Bucket')]].Id | [0]" --output text
if ($distId -and $distId -ne "None") {
    aws cloudfront create-invalidation --distribution-id $distId --paths "/*" | Out-Null
    Write-Host "CloudFront invalidation sent ($distId)." -ForegroundColor Green
} else {
    Write-Host "No CloudFront distribution found for $Bucket - skipped invalidation." -ForegroundColor Yellow
}
Write-Host "Done." -ForegroundColor Green
