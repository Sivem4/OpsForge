targetScope = 'resourceGroup'

// Each operation owns only the resources it needs. Never infer the previous state from this input.
param state 'closed' | 'restricted' | 'migrate' | 'api' | 'active'

@sealed()
type releaseImages = {
  api: string
  web: string
  migrate: string
}

param images releaseImages

@description('Supply only the fields for this operation. Use an empty object for Web-only operations.')
@secure()
param credentials object

@description('Operator acknowledgement only. Bicep cannot verify trial eligibility or credit.')
param confirmTrial bool = false
param authorizeRestrictedWeb bool = false

@description('Four decimal octets of one approved IPv4 address. Never accept a CIDR string.')
param ownerIPv4 int[] = []

var location = resourceGroup().location
var sqlName = 'opsforge-${uniqueString(resourceGroup().id)}'
var databaseName = 'OpsForgeDemo'
var environmentName = 'opsforge-env'
var environmentId = resourceId('Microsoft.App/managedEnvironments', environmentName)

// Check all three references even if the operation only consumes one. Trust is checked before deployment.
var roles = ['api', 'web', 'migrate']
var refs = [images.api, images.web, images.migrate]
var digests = map(refs, ref => last(split(ref, '@sha256:')))
var malformed = filter(roles, (role, i) => refs[i] != 'ghcr.io/sivem4/opsforge-${role}@sha256:${digests[i]}' || length(digests[i]) != 64)
var hex = join(digests, '')
var invalidDigits = filter(range(0, length(hex)), i => !contains('0123456789abcdef', substring(hex, i, 1)))
var verifiedState = empty(malformed) && empty(invalidDigits) ? state : fail('Expected three exact OpsForge GHCR digest references.')
var operation = confirmTrial ? verifiedState : fail('Confirm the approved trial and remaining credit first.')
var provision = operation == 'closed'

module network 'modules/network.bicep' = if (provision) {
  name: 'opsforge-network'
  params: {
    location: location
  }
}

module environment 'modules/environment.bicep' = if (provision) {
  name: 'opsforge-environment'
  params: {
    location: location
    environmentName: environmentName
    subnetId: network!.outputs.appsSubnetId
  }
}

module sql 'modules/sql.bicep' = if (provision) {
  name: 'opsforge-sql'
  params: {
    location: location
    serverName: sqlName
    databaseName: databaseName
    administratorLogin: credentials.adminLogin
    administratorPassword: credentials.adminPassword
  }
}

module privateLink 'modules/private-link.bicep' = if (provision) {
  name: 'opsforge-private-link'
  params: {
    location: location
    vnetId: network!.outputs.vnetId
    subnetId: network!.outputs.endpointSubnetId
    serverId: sql!.outputs.serverId
  }
}

module web 'modules/web.bicep' = if (provision || operation == 'restricted' || operation == 'active') {
  name: 'opsforge-web'
  params: {
    location: location
    environmentId: provision ? environment!.outputs.environmentId : environmentId
    image: images.web
    external: !provision
    azureRouting: operation == 'active'
    authorizeRestrictedWeb: authorizeRestrictedWeb
    ownerIPv4: ownerIPv4
  }
}

module migration 'modules/migrate.bicep' = if (operation == 'migrate') {
  name: 'opsforge-migrate'
  params: {
    location: location
    environmentId: environmentId
    image: images.migrate
    sqlHost: '${sqlName}${az.environment().suffixes.sqlServerHostname}'
    databaseName: databaseName
    migrationUser: credentials.migrationUser
    migrationPassword: credentials.migrationPassword
  }
}

module api 'modules/api.bicep' = if (operation == 'api') {
  name: 'opsforge-api'
  params: {
    location: location
    environmentId: environmentId
    image: images.api
    apiConnection: credentials.apiConnection
  }
}

// Desired identifiers only. These values do not attest to deployment or health.
output sqlFqdn string = '${sqlName}${az.environment().suffixes.sqlServerHostname}'
output targetEnvironment string = environmentName
