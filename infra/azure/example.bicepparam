// Offline compilation fixture only. No usable credentials or published image identities.
using './main.bicep'

param state = 'closed'
param credentials = {}
param images = {
  api: 'ghcr.io/sivem4/opsforge-api@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
  web: 'ghcr.io/sivem4/opsforge-web@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
  migrate: 'ghcr.io/sivem4/opsforge-migrate@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc'
}
