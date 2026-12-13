param location string
param environmentId string
param image string
param sqlHost string
param databaseName string

@secure()
param migrationUser string

@secure()
param migrationPassword string

resource job 'Microsoft.App/jobs@2025-07-01' = {
  name: 'opsforge-migrate'
  location: location
  properties: {
    environmentId: environmentId
    workloadProfileName: 'Consumption'
    configuration: {
      triggerType: 'Manual'
      manualTriggerConfig: {
        parallelism: 1
        replicaCompletionCount: 1
      }
      replicaRetryLimit: 0
      replicaTimeout: 240
      secrets: [
        {
          name: 'migration-user'
          value: migrationUser
        }
        {
          name: 'migration-password'
          value: migrationPassword
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'migrate'
          image: image
          resources: {
            cpu: json('0.5')
            memory: '1Gi'
          }
          command: ['/opt/mssql-tools18/bin/sqlcmd']
          args: [
            '-S'
            'tcp:${sqlHost},1433'
            '-d'
            databaseName
            '-N'
            '-b'
            '-x'
            '-l'
            '30'
            '-t'
            '90'
            '-i'
            '/opt/opsforge/migrations.sql'
          ]
          env: [
            {
              name: 'SQLCMDUSER'
              secretRef: 'migration-user'
            }
            {
              name: 'SQLCMDPASSWORD'
              secretRef: 'migration-password'
            }
          ]
        }
      ]
    }
  }
}
