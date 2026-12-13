param location string
param environmentId string
param image string
param external bool
param azureRouting bool
param authorizeRestrictedWeb bool
param ownerIPv4 int[]

var validAddress = length(ownerIPv4) == 4 && empty(filter(ownerIPv4, octet => octet < 0 || octet > 255))
var address = join(map(ownerIPv4, octet => string(octet)), '.')

// A single ingress object keeps the HTTPS policy and its only allow rule together.
var restrictedIngress = {
  external: true
  targetPort: 8080
  transport: 'auto'
  allowInsecure: false
  ipSecurityRestrictions: [
    {
      name: 'owner'
      action: 'Allow'
      ipAddressRange: '${address}/32'
    }
  ]
  traffic: [
    {
      latestRevision: true
      weight: 100
    }
  ]
}

resource web 'Microsoft.App/containerApps@2025-07-01' = {
  name: 'opsforge-web'
  location: location
  properties: {
    environmentId: environmentId
    workloadProfileName: 'Consumption'
    configuration: {
      activeRevisionsMode: 'Single'
      ingress: external ? (authorizeRestrictedWeb && validAddress ? restrictedIngress : fail('Explicit approval and exactly four IPv4 octets required.')) : null
    }
    template: {
      scale: {
        minReplicas: 1
        maxReplicas: 1
      }
      containers: [
        {
          name: 'web'
          image: image
          resources: {
            cpu: json('0.25')
            memory: '0.5Gi'
          }
          env: [
            {
              name: 'OPSFORGE_ROUTING_MODE'
              value: azureRouting ? 'azure' : 'compose'
            }
          ]
          probes: [
            {
              type: 'Startup'
              httpGet: {
                path: '/index.html'
                port: 8080
              }
              initialDelaySeconds: 1
              periodSeconds: 5
              timeoutSeconds: 3
              failureThreshold: 12
              successThreshold: 1
            }
            {
              type: 'Liveness'
              httpGet: {
                path: '/index.html'
                port: 8080
              }
              initialDelaySeconds: 5
              periodSeconds: 10
              timeoutSeconds: 3
              failureThreshold: 3
              successThreshold: 1
            }
            {
              type: 'Readiness'
              httpGet: {
                path: '/index.html'
                port: 8080
              }
              initialDelaySeconds: 2
              periodSeconds: 10
              timeoutSeconds: 5
              failureThreshold: 3
              successThreshold: 1
            }
          ]
        }
      ]
    }
  }
}
