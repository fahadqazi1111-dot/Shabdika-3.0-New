# ─────────────────────────────────────────────────────────────────────────────
# Schema migration script: prod → dev
# Edit the two PASSWORD lines below, save, then run:  .\migrate.ps1
# ─────────────────────────────────────────────────────────────────────────────

$PROD_PASSWORD = "Kami221034@2022"
$DEV_PASSWORD  = "aR&Wkf-6#!eLMvm"

$bin = "$env:USERPROFILE\scoop\apps\postgresql17\current\bin"

# ─── 1. Dump prod schema ─────────────────────────────────────────────────────
Write-Host "Dumping prod schema..." -ForegroundColor Cyan
$env:PGPASSWORD = $PROD_PASSWORD
& "$bin\pg_dump.exe" `
    --schema-only `
    --no-owner --no-privileges --no-acl `
    --host=aws-1-ap-northeast-1.pooler.supabase.com `
    --port=5432 `
    --username=postgres.bgfkcspiofokvgkriptv `
    --dbname=postgres `
    -f schema.sql

if ($LASTEXITCODE -ne 0) {
    Write-Host "DUMP FAILED (exit code $LASTEXITCODE)" -ForegroundColor Red
    Remove-Item Env:PGPASSWORD
    exit 1
}
Write-Host "DUMP OK -- $((Get-Item schema.sql).Length) bytes written to schema.sql" -ForegroundColor Green

# ─── 2. Restore to dev ───────────────────────────────────────────────────────
Write-Host "Restoring schema to dev..." -ForegroundColor Cyan
$env:PGPASSWORD = $DEV_PASSWORD
& "$bin\psql.exe" `
    --host=aws-1-ap-northeast-1.pooler.supabase.com `
    --port=5432 `
    --username=postgres.aceuhbtrljeonfjsibjl `
    --dbname=postgres `
    -f schema.sql

# ─── 3. Cleanup ──────────────────────────────────────────────────────────────
Remove-Item Env:PGPASSWORD
Write-Host "DONE" -ForegroundColor Green
