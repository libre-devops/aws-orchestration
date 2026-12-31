# Libre DevOps stack task runner. Run `just` to list recipes.
#
# Install just with either:
#   brew install just
#   uv tool add rust-just     # then call recipes as: uv run just <recipe>
#
# The recipes wrap the LibreDevOpsHelpers engine functions in PowerShell. plan and apply use the
# remote s3 backend, reading the state coordinates from the environment variables published by the
# account bootstrap:
#   export AWS_TFSTATE_BUCKET=...  AWS_TFSTATE_REGION=...
# Sign in first with `aws login` or `aws sso login`: no access keys. There is no destroy recipe: the
# organization stack holds things an account has one of, and the workload stacks are destroyed by
# their workflows.

set shell := ["pwsh", "-NoProfile", "-Command"]

workspace := env_var_or_default("TF_WORKSPACE", "prd")

# List available recipes.
default:
    just --list

# Install or force-update LibreDevOpsHelpers (the engine the recipes wrap) from PSGallery.
update-ldo-pwsh:
    if (Get-Module -ListAvailable LibreDevOpsHelpers) { Update-Module LibreDevOpsHelpers -Force; Write-Host 'Updated LibreDevOpsHelpers to the latest from PSGallery.' } else { Install-Module LibreDevOpsHelpers -Scope CurrentUser -Force -AllowClobber; Write-Host 'Installed LibreDevOpsHelpers from PSGallery.' }

# What is left in the account you are signed in to: billed things first. Regions, or all of them.
leftovers *regions:
    bash ./scripts/leftovers.sh {{ regions }}

# What IAM Access Analyzer makes of the policies in a file (a JSON array), in the account you are signed in to.
validate-policy file:
    bash ./scripts/validate-policy.sh {{ file }}

# Check a deployed linux-web stack, signed in to its account: instances, Systems Manager and the probe.
linux-web-check ws="dev":
    bash ./scripts/linux-web-check.sh {{ ws }}

# Check a deployed linux-ansible stack, signed in to its account: the servers, asked through Run Command. Needs yq.
linux-ansible-check ws="dev":
    bash ./scripts/linux-ansible-check.sh {{ ws }}

# Check a deployed events stack, signed in to its account: an object and a tick, followed to the queues and the function.
events-check ws="dev":
    bash ./scripts/events-check.sh {{ ws }}

# Format every Terraform file in place.
fmt:
    terraform fmt -recursive

# Offline quality gates for every stack: format check, validate, tflint, trivy.
validate:
    #!/usr/bin/env pwsh
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Import-Module LibreDevOpsHelpers -Force
    Set-LdoLogFormat -Format Text
    Clear-LdoFinding
    foreach ($stack in Get-ChildItem -Path stacks -Directory) {
        $path = "stacks/$($stack.Name)"
        Write-Host "== $path =="
        Invoke-LdoTerraformFmtCheck -CodePath $path
        terraform "-chdir=$path" init -backend=false -input=false | Out-Null
        Invoke-LdoTerraformValidate -CodePath $path
        Invoke-LdoTfLint -CodePath $path
        Invoke-LdoTrivy -CodePath $path
    }
    Show-LdoFindingsSummary

# Run each stack's terraform tests (mocked provider, no cloud credentials), those of the events
# function (made-up events) and those of the linux-web probe (a made-up load balancer on this machine). Needs uv and openssl.
test:
    #!/usr/bin/env pwsh
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    foreach ($stack in Get-ChildItem -Path stacks -Directory) {
        $path = "stacks/$($stack.Name)"
        Write-Host "== $path =="
        terraform "-chdir=$path" init -backend=false -input=false | Out-Null
        terraform "-chdir=$path" test
        if ($LASTEXITCODE -ne 0) { throw "terraform test failed in $path." }
    }
    Write-Host "== the probe of stacks/linux-web =="
    uv run --quiet --no-project --python 3.14 python -m unittest discover -s stacks/linux-web/tests -p 'test_*.py'
    if ($LASTEXITCODE -ne 0) { throw "The tests of the probe failed." }
    Write-Host "== the function of stacks/events =="
    uv run --quiet --no-project --python 3.14 python -m unittest discover -s stacks/events/tests -p 'test_*.py'
    if ($LASTEXITCODE -ne 0) { throw "The tests of the events function failed." }

# Check the YAML files as CI does, for every stack: the config, the people example and the valid
# fixtures fit their schema, and every broken fixture is refused, by ldo and by LibreDevOpsHelpers
# side by side. Your own files in people/ are checked too when there are any. Needs uv and LibreDevOpsHelpers 3.4.1 or
# later (just update-ldo-pwsh). The extension lets Windows PowerShell run the script file just
# writes.
[extension(".ps1")]
yaml:
    #!/usr/bin/env pwsh
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Import-Module LibreDevOpsHelpers -MinimumVersion 3.4.1
    Set-LdoLogFormat -Format Text
    $ldo = 'libre-devops-helpers==0.24.0'
    $stack = 'stacks/organization'
    $people = @("$stack/people.example.yaml", "$stack/tests/fixtures/valid/people", "$stack/tests/fixtures/valid/people-committed-config")
    if (@(Get-ChildItem -Path "$stack/people" -Recurse -File | Where-Object { $_.Extension -in '.yaml', '.yml' }).Count -gt 0) { $people += "$stack/people" }
    $sets = @(
        @{ Schema = "$stack/schema/config.schema.json"; Good = @("$stack/config", "$stack/tests/fixtures/valid/config", "$stack/tests/fixtures/valid/config-user"); Broken = "$stack/tests/fixtures/broken/config" },
        @{ Schema = "$stack/schema/people.schema.json"; Good = $people; Broken = "$stack/tests/fixtures/broken/people" },
        @{ Schema = "stacks/linux-web/schema/config.schema.json"; Good = @("stacks/linux-web/config", "stacks/linux-web/tests/fixtures/valid"); Broken = "stacks/linux-web/tests/fixtures/broken" },
        @{ Schema = "stacks/linux-ansible/schema/config.schema.json"; Good = @("stacks/linux-ansible/config", "stacks/linux-ansible/tests/fixtures/valid"); Broken = "stacks/linux-ansible/tests/fixtures/broken" },
        @{ Schema = "stacks/events/schema/config.schema.json"; Good = @("stacks/events/config", "stacks/events/tests/fixtures/valid"); Broken = "stacks/events/tests/fixtures/broken" }
    )
    $missed = @()
    $refused = 0
    foreach ($set in $sets) {
        $good = $set.Good
        $schema = $set.Schema
        uvx --quiet --from $ldo ldo yaml check @good --schema $schema --strict
        if ($LASTEXITCODE -ne 0) { throw "ldo yaml check found problems against $schema." }
        if (-not (Test-LdoYaml -Path $good -SchemaPath $schema -Quiet -Strict)) {
            Test-LdoYaml -Path $good -SchemaPath $schema | Format-Table -AutoSize | Out-String | Write-Output
            throw "Test-LdoYaml found problems against $schema."
        }
        $broken = @(Get-ChildItem -Path $set.Broken -Filter *.yaml)
        if ($broken.Count -eq 0) { throw "No broken fixtures in $($set.Broken), so nothing shows the schema refuses anything." }
        foreach ($file in $broken) {
            uvx --quiet --from $ldo ldo yaml check $file.FullName --schema $schema --strict | Out-Null
            if ($LASTEXITCODE -ne 3) { $missed += "ldo: $($file.Name) (exit $LASTEXITCODE)" }
            if (Test-LdoYaml -Path $file.FullName -SchemaPath $schema -Quiet -Strict) { $missed += "Test-LdoYaml: $($file.Name)" }
            $refused++
        }
    }
    if ($missed.Count -gt 0) { throw "The schemas let these broken files through: $($missed -join ', ')" }
    Write-Host "YAML files: clean, and all $refused broken fixtures refused."
    exit 0

# Plan a stack against the remote state. Example: just plan organization
plan stack="organization":
    just _run plan {{ stack }} {{ workspace }}

# Plan a stack, show the plan and apply it once you type yes. Example: just apply organization
apply stack="organization":
    just _run apply {{ stack }} {{ workspace }}

# Internal: run one Terraform operation against the remote backend.
_run op stack ws:
    #!/usr/bin/env pwsh
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Import-Module LibreDevOpsHelpers -Force
    Set-LdoLogFormat -Format Text
    Set-LdoTraceContext -Generate
    Clear-LdoFinding

    $bucket = $env:AWS_TFSTATE_BUCKET
    $region = if ($env:AWS_TFSTATE_REGION) { $env:AWS_TFSTATE_REGION } else { $env:AWS_REGION }
    if (-not ($bucket -and $region)) {
        throw 'Set AWS_TFSTATE_BUCKET and AWS_TFSTATE_REGION (the values published by the account bootstrap).'
    }

    $path = 'stacks/{{ stack }}'
    $key = 'aws-orchestration-stacks-{{ stack }}.tfstate'

    Invoke-LdoTerraformFmtCheck -CodePath $path
    Invoke-LdoTerraformInit -CodePath $path -InitArgs @(
        '-reconfigure',
        "-backend-config=bucket=$bucket",
        "-backend-config=region=$region",
        "-backend-config=key=$key"
    )
    Invoke-LdoTerraformWorkspaceSelect -CodePath $path -WorkspaceName '{{ ws }}'
    Invoke-LdoTerraformValidate -CodePath $path
    Invoke-LdoTfLint -CodePath $path
    Invoke-LdoTrivy -CodePath $path

    Invoke-LdoTerraformPlan -CodePath $path
    Show-LdoFindingsSummary
    if ('{{ op }}' -eq 'apply') {
        # These stacks decide who can sign in and what every account may do: a person reads the plan.
        $answer = Read-Host 'Apply this plan? Only yes applies it'
        if ($answer -ne 'yes') { throw 'Not applied.' }
        Invoke-LdoTerraformApply -CodePath $path -SkipApprove
    }
