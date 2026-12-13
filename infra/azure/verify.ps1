#requires -Version 7.5
param([string]$Compiler)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

function Assert-Check([bool]$Condition, [string]$Label) {
    if (!$Condition) { throw "Offline check failed: $Label" }
}

# These are source regression checks. They do not evaluate ARM expressions.
$ownerRule = @'
    {
      name: 'owner'
      action: 'Allow'
      ipAddressRange: '${address}/32'
    }
'@
$ownerRule = $ownerRule.Replace("`r`n", "`n")
$restriction = "  ipSecurityRestrictions: [`n$ownerRule`n  ]"
function Test-WebPolicy([string]$Text) {
    $Text = $Text.Replace("`r`n", "`n")
    $expected = @"
var restrictedIngress = {
  external: true
  targetPort: 8080
  transport: 'auto'
  allowInsecure: false
$restriction
  traffic: [
    {
      latestRevision: true
      weight: 100
    }
  ]
}
"@
    $binding = "ingress: external ? (authorizeRestrictedWeb && validAddress ? restrictedIngress : fail('Explicit approval and exactly four IPv4 octets required.')) : null"
    $lines = ($Text -split "`n").Trim()
    return $Text.Contains($expected.Replace("`r`n", "`n")) -and $lines -ccontains $binding -and
        $lines -ccontains 'var validAddress = length(ownerIPv4) == 4 && empty(filter(ownerIPv4, octet => octet < 0 || octet > 255))' -and
        $lines -ccontains "var address = join(map(ownerIPv4, octet => string(octet)), '.')" -and
        [regex]::Matches($Text, 'ingress:').Count -eq 1
}

# Require a literal array in the compiled object, never a conditional expression.
function Test-ArmIngress($Ingress) {
    if ($Ingress -isnot [System.Collections.IDictionary]) { return $false }
    $rules = $Ingress.ipSecurityRestrictions
    if ($rules -isnot [array] -or $rules.Count -ne 1) { return $false }
    $rule = $rules[0]
    return $Ingress.external -is [bool] -and $Ingress.external -and
        $Ingress.allowInsecure -is [bool] -and !$Ingress.allowInsecure -and
        ($Ingress.targetPort -is [int] -or $Ingress.targetPort -is [long]) -and $Ingress.targetPort -eq 8080 -and
        $rule -is [System.Collections.IDictionary] -and $rule.Count -eq 3 -and
        $rule.name -is [string] -and $rule.name -ceq 'owner' -and
        $rule.action -is [string] -and $rule.action -ceq 'Allow' -and
        $rule.ipAddressRange -is [string] -and $rule.ipAddressRange -ceq "[format('{0}/32', variables('address'))]"
}

function Test-Outputs([string]$Text) {
    $safe = @(
        "output sqlFqdn string = '`${sqlName}`${az.environment().suffixes.sqlServerHostname}'"
        'output targetEnvironment string = environmentName'
        'output environmentId string = aca.id'
        'output serverId string = server.id'
        'output vnetId string = vnet.id'
        "output appsSubnetId string = resourceId('Microsoft.Network/virtualNetworks/subnets', vnet.name, 'apps')"
        "output endpointSubnetId string = resourceId('Microsoft.Network/virtualNetworks/subnets', vnet.name, 'private-link')"
    )
    foreach ($line in $Text -split '\r?\n') {
        if ($line -match '^\s*output\b' -and $line -cnotin $safe) { return $false }
    }
    return $true
}

$files = @{}
foreach ($file in Get-ChildItem $PSScriptRoot -Recurse -Filter '*.bicep' -File) {
    $files[$file.BaseName] = Get-Content -Raw -LiteralPath $file.FullName
    Assert-Check (Test-Outputs $files[$file.BaseName]) "outputs in $($file.Name)"
}
Assert-Check (!(Test-Outputs 'output sqlFqdn string = credentials.adminPassword')) 'secret output fixture'
$web = $files.web.Replace("`r`n", "`n")
Assert-Check (Test-WebPolicy $web) 'Web ingress'
$unsafeCases = @{
    missing = $web.Replace($restriction, '')
    empty = $web.Replace($restriction, '  ipSecurityRestrictions: []')
    conditional = $web.Replace('ipSecurityRestrictions: [','ipSecurityRestrictions: authorizeRestrictedWeb ? [] : [')
    broad = $web.Replace('/32','/0')
    unauthorized = $web.Replace('authorizeRestrictedWeb && ', '')
    http = $web.Replace('allowInsecure: false','allowInsecure: true')
    additional = $web.Replace($ownerRule, "$ownerRule`n" + $ownerRule.Replace("'owner'", "'extra'"))
}
foreach ($case in $unsafeCases.Keys) {
    Assert-Check ($unsafeCases[$case] -cne $web -and !(Test-WebPolicy $unsafeCases[$case])) "Web ingress fixture $case"
}
$checks = @{
    main = @("param state 'closed' | 'restricted' | 'migrate' | 'api' | 'active'",
        'param confirmTrial bool = false','param authorizeRestrictedWeb bool = false',
        "sqlHost: '`${sqlName}`${az.environment().suffixes.sqlServerHostname}'",
        'confirmTrial ? verifiedState : fail(', 'length(digests[i]) != 64', 'empty(invalidDigits)',
        'ghcr.io/sivem4/opsforge-${role}@sha256:${digests[i]}', "azureRouting: operation == 'active'", 'external: !provision')
    network = @('Microsoft.App/environments','10.42.0.0/24','10.42.1.0/27')
    environment = @("workloadProfileType: 'Consumption'", "destination: 'none'")
    sql = @("publicNetworkAccess: 'Disabled'", "connectionType: 'Proxy'", "name: 'GP_S_Gen5'",
        'useFreeLimit: true', "freeLimitExhaustionBehavior: 'AutoPause'")
    'private-link' = @("name: 'privatelink`${az.environment().suffixes.sqlServerHostname}'",'registrationEnabled: false','id: vnetId',
        'privateDnsZoneId: zone.id',"groupIds: ['sqlServer']", 'privateLinkServiceId: serverId')
    migrate = @("triggerType: 'Manual'",'replicaTimeout: 240','replicaRetryLimit: 0','parallelism: 1',
        'replicaCompletionCount: 1','/opt/mssql-tools18/bin/sqlcmd','/opt/opsforge/migrations.sql',
        "'-N'", "'-b'", "secretRef: 'migration-password'", "secretRef: 'migration-user'")
    api = @('external: false',"secretRef: 'sql-connection'", "path: '/health/ready'", "path: '/health/live'")
    web = @("path: '/index.html'", "azureRouting ? 'azure' : 'compose'")
}
foreach ($line in 'authorizeRestrictedWeb: authorizeRestrictedWeb','ownerIPv4: ownerIPv4','param authorizeRestrictedWeb bool = false') {
    Assert-Check ((($files.main -split "`n").Trim()) -ccontains $line) 'Web authorization input'
}
foreach ($key in $checks.Keys) {
    foreach ($fragment in $checks[$key]) { Assert-Check ($files[$key].Contains($fragment)) "$key policy" }
}
Assert-Check (!$files.migrate.Contains("'-C'")) 'TLS verification'
foreach ($key in 'api','web') {
    foreach ($probe in 'Startup','Liveness','Readiness') {
        Assert-Check ($files[$key].Contains("type: '$probe'")) "$key $probe"
    }
    Assert-Check ($files[$key].Contains('minReplicas: 1') -and $files[$key].Contains('maxReplicas: 1')) "$key scale"
}
$secure = @{ main=@('credentials'); sql=@('administratorLogin','administratorPassword')
    api=@('apiConnection'); migrate=@('migrationUser','migrationPassword') }
foreach ($key in $secure.Keys) {
    foreach ($name in $secure[$key]) {
        Assert-Check ($files[$key] -cmatch "(?m)@secure\(\)\s+param $name (object|string)\s*$") "$key secure parameter"
    }
}
$fixture = Get-Content -Raw (Join-Path $PSScriptRoot 'example.bicepparam')
Assert-Check ($fixture.Contains('param credentials = {}') -and !$fixture.Contains('confirmTrial')) 'offline fixture'
foreach ($role in 'api','web','migrate') {
    $pattern = "^ghcr\.io/sivem4/opsforge-$role@sha256:[0-9a-f]{64}$"
    $ref = [regex]::Match($fixture, "(?m)^  ${role}: '([^']+)'").Groups[1].Value
    Assert-Check ($ref -cmatch $pattern -and $ref.Replace('@sha256:',':') -cnotmatch $pattern) "$role digest fixture"
}
'Source checks passed (no provider evaluation).'
if (!$Compiler) {
    'PENDING: lint, build, build-params, ARM inspection and negative compilation test.'
    return
}

$Compiler = (Resolve-Path -LiteralPath $Compiler).Path
$version = & $Compiler --version
Assert-Check ($version -match '\b0\.39\.26\b') 'expected standalone Bicep 0.39.26'
$version
$out = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) "opsforge-bicep-$([guid]::NewGuid().ToString('N'))")).FullName
"Offline output directory: $out"
$entry = Join-Path $PSScriptRoot 'main.bicep'
& $Compiler lint $entry --no-restore
& $Compiler build $entry --no-restore --outfile "$out/main.json"
& $Compiler build-params (Join-Path $PSScriptRoot 'example.bicepparam') --no-restore --outfile "$out/example.json"
$arm = Get-Content "$out/main.json" -Raw | ConvertFrom-Json -AsHashtable
$sample = Get-Content "$out/example.json" -Raw | ConvertFrom-Json -AsHashtable
Assert-Check ($sample.parameters.credentials.value.Count -eq 0 -and $sample.parameters.state.value -ceq 'closed') 'compiled example'
Assert-Check ($arm.parameters.credentials.type -eq 'secureObject' -and !$arm.parameters.credentials.Contains('defaultValue')) 'ARM secure object'
foreach ($gate in 'authorizeRestrictedWeb','confirmTrial') {
    $default = $arm.parameters[$gate].defaultValue
    Assert-Check ($default -is [bool] -and !$default) "ARM default $gate"
}
$deployments = if ($arm.resources -is [System.Collections.IDictionary]) { $arm.resources.Values } else { $arm.resources }
Assert-Check (@($deployments).Count -eq 7) 'module count'
Assert-Check (@($deployments | Where-Object name -CEQ 'opsforge-web').Count -eq 1) 'one Web deployment'
foreach ($deployment in $deployments) {
    $template = $deployment.properties.template
    Assert-Check ($deployment.Contains('condition') -and $deployment.properties.mode -eq 'Incremental') 'conditional incremental module'
    $key = $deployment.name -replace '^opsforge-', ''
    if ($key -ceq 'web') {
        $inputs = $deployment.properties.parameters
        $expectedInputs = @{
            authorizeRestrictedWeb = "[parameters('authorizeRestrictedWeb')]"
            ownerIPv4 = "[parameters('ownerIPv4')]"
            external = "[not(variables('provision'))]"
        }
        foreach ($name in $expectedInputs.Keys) {
            $value = $inputs[$name].value
            Assert-Check ($value -is [string] -and $value -ceq $expectedInputs[$name]) "Web parameter wiring $name"
        }
        $resources = $template.resources
        if ($resources -is [System.Collections.IDictionary]) { $resources = $resources.Values }
        $apps = @($resources | Where-Object type -eq 'Microsoft.App/containerApps')
        Assert-Check ($apps.Count -eq 1 -and $apps[0].name -ceq 'opsforge-web') 'Web resource'
        # Match the pinned compiler's binding without evaluating ARM expressions.
        $binding = "[if(parameters('external'), if(and(parameters('authorizeRestrictedWeb'), variables('validAddress')), variables('restrictedIngress'), fail('Explicit approval and exactly four IPv4 octets required.')), null())]"
        $actual = $apps[0].properties.configuration.ingress
        Assert-Check ($actual -is [string] -and $actual -ceq $binding) 'Web ingress authorization'
        Assert-Check (Test-ArmIngress $template.variables.restrictedIngress) 'Web HTTPS and single owner rule'
    }
    foreach ($name in $secure[$key]) {
        $p = $template.parameters[$name]
        Assert-Check ($p.type -eq 'secureString' -and !$p.Contains('defaultValue')) "ARM $key secure input"
    }
    if ($key -in 'api','migrate','web') { Assert-Check ($template.outputs.Count -eq 0) 'workload outputs' }
}
# A disposable copy keeps invalid parameters and all compiler outputs away from the worktree.
Copy-Item $entry $out
Copy-Item (Join-Path $PSScriptRoot 'modules') $out -Recurse
$fixture.Replace("state = 'closed'", "state = 'unsupported-state'") | Set-Content "$out/invalid.bicepparam"
$PSNativeCommandUseErrorActionPreference = $false
$errorText = & $Compiler build-params "$out/invalid.bicepparam" --no-restore --outfile "$out/invalid.json" 2>&1
Assert-Check ($LASTEXITCODE -ne 0 -and ($errorText -join ' ') -match 'unsupported-state') 'invalid state must fail type checking'
'Compiler checks completed. Review warnings and generated ARM before acceptance.'
